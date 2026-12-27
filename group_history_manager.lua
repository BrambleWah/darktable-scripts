--[[
  group_history_manager.lua - transfer & cleanup edit history between
  denoised DNG group leaders and original RAW files in darktable

  Designed to assist with reclaiming storage from AI denoised DNG files
  (e.g. darktable neural restore _raw-denoise.dng or other denoised DNGs)
  while preserving edits on the original RAW files, and later re-applying
  those RAW edits back onto newly regenerated denoised DNG files.

  darktable is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  darktable is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with darktable.  If not, see <http://www.gnu.org/licenses/>.
]]

--[[
group history manager
tabbed lighttable module for transferring edit histories between denoised
DNG files and original RAW files, and cleaning up denoised files and XMP
backups to reclaim storage.

installation
* place in $CONFIGDIR/lua/user/group_history_manager.lua
* enable "group history manager" under the "user" category in script_manager

usage
* switch tabs at the top of the "group history manager" lighttable module:
  - to raw:  for groups where a matching _raw-denoise (or dng) file is the
             group leader, replace the original RAW history with the leader's
             history (renaming existing RAW .xmp to .xmp.backup), with
             optional chained cleanup of denoised files and .backup xmps
  - cleanup: delete matching denoised dng + xmp files (only when paired with
             an original RAW in the group) and/or delete .backup xmp files
  - to dng:  after regenerating _raw-denoise files with neural restore,
             re-apply the original RAW history back to the denoised DNG
             and ensure the DNG is grouped and set as group leader
* choose collection or selected via the scope toggle, then click execute.
]]

local dt = require "darktable"
local du = require "lib/dtutils"

-- - - - - - - - - - - - - - - - - - - - - - - -
-- C O N S T A N T S
-- - - - - - - - - - - - - - - - - - - - - - - -

local MODULE = "group_history_manager"

local TAB_TO_RAW  = 1
local TAB_CLEANUP = 2
local TAB_TO_DNG  = 3

local SCOPE_COLLECTION = "collection"
local SCOPE_SELECTED   = "selected"

local MATCH_RAW_DENOISE = 1 -- *_raw-denoise*.dng
local MATCH_ANY_DNG     = 2 -- *.dng
local MATCH_MODES = { "_raw-denoise", "any dng" }

local DEFAULT_TAB        = TAB_TO_RAW
local DEFAULT_SCOPE      = SCOPE_COLLECTION
local DEFAULT_MATCH_MODE = MATCH_RAW_DENOISE

local PS = (dt.configuration.running_os == "windows") and "\\" or "/"

-- Default auto-applied colorin parameters (modversion 7) in darktable 5.8:
--   DT_COLORSPACE_EMBEDDED_MATRIX (10) vs DT_COLORSPACE_STANDARD_MATRIX (11).
-- When the source uses one of these auto defaults and the target already has
-- its own colorin entry, keep the target's native input profile. Custom user
-- profiles (ICC files, enhanced matrix, etc.) are transferred verbatim.
local DEFAULT_COLORIN_PARAMS = {
  ["gz48eJzjYhgFowABWAbaAaNgwAEANOwADw=="] = true, -- embedded matrix (DNG default)
  ["gz48eJzjZhgFowABWAbaAaNgwAEAOQAAEA=="] = true, -- standard matrix (RAW default)
}

-- - - - - - - - - - - - - - - - - - - - - - - -
-- A P I  C H E C K
-- - - - - - - - - - - - - - - - - - - - - - - -

du.check_min_api_version("7.0.0", MODULE)

-- - - - - - - - - - - - - - - - - - - - - - - -
-- I 1 8 N
-- - - - - - - - - - - - - - - - - - - - - - - -

local gettext = dt.gettext.gettext

local function _(msgid)
  return gettext(msgid)
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- S C R I P T  M A N A G E R  I N T E G R A T I O N
-- - - - - - - - - - - - - - - - - - - - - - - -

local script_data = {}

script_data.metadata = {
  name = _("group history manager"),
  purpose = _("transfer edit history between denoised DNG leaders and original RAWs with cleanup"),
  author = "User / Antigravity"
}

script_data.destroy = nil
script_data.destroy_method = "hide"
script_data.restart = nil
script_data.show = nil

-- - - - - - - - - - - - - - - - - - - - - - - -
-- N A M E S P A C E  &  S T A T E
-- - - - - - - - - - - - - - - - - - - - - - - -

local ghm = {
  widgets = {},
  module_installed = false,
  event_registered = false,
  active_tab = DEFAULT_TAB,
  scope = DEFAULT_SCOPE,
  running = false,
  tmp_seq = 0,
}

-- - - - - - - - - - - - - - - - - - - - - - - -
-- F O R M A T  &  P R E F E R E N C E  H E L P E R S
-- - - - - - - - - - - - - - - - - - - - - - - -

local function plural(n, singular_word, plural_word)
  return string.format("%d %s", n, n == 1 and singular_word or (plural_word or (singular_word .. "s")))
end

local function scope_label(scope)
  return (scope == SCOPE_SELECTED) and _("selected") or _("collection")
end

local function format_bytes(bytes)
  local b = tonumber(bytes) or 0
  if b >= 1073741824 then
    return string.format("%.2f gb", b / 1073741824)
  elseif b >= 1048576 then
    return string.format("%.1f mb", b / 1048576)
  elseif b >= 1024 then
    return string.format("%.1f kb", b / 1024)
  else
    return string.format("%d b", math.floor(b))
  end
end

local function wrap_text(str, max_len)
  local s = tostring(str or "")
  if #s <= max_len then
    return s
  end
  local out = {}
  local line = ""
  for word in string.gmatch(s, "%S+") do
    if line == "" then
      line = word
    elseif #line + 1 + #word <= max_len then
      line = line .. " " .. word
    else
      table.insert(out, line)
      line = word
    end
  end
  if line ~= "" then
    table.insert(out, line)
  end
  return table.concat(out, "\n")
end

local function pref_read_bool(key, default_val)
  local initialized = dt.preferences.read(MODULE, "initialized", "bool")
  if not initialized then
    return default_val
  end
  return dt.preferences.read(MODULE, key, "bool")
end

local function pref_write_bool(key, val)
  dt.preferences.write(MODULE, key, "bool", val and true or false)
  dt.preferences.write(MODULE, "initialized", "bool", true)
end

local function load_initial_tab()
  local saved = dt.preferences.read(MODULE, "active_tab", "integer")
  if saved and saved >= TAB_TO_RAW and saved <= TAB_TO_DNG then
    return saved
  end
  return DEFAULT_TAB
end

local function load_initial_scope()
  local saved = dt.preferences.read(MODULE, "scope", "string")
  if saved == SCOPE_SELECTED or saved == SCOPE_COLLECTION then
    return saved
  end
  return DEFAULT_SCOPE
end

local function load_initial_match_mode()
  local saved = dt.preferences.read(MODULE, "match_mode", "integer")
  if saved and saved >= 1 and saved <= #MATCH_MODES then
    return saved
  end
  return DEFAULT_MATCH_MODE
end

local function save_tab(tab_idx)
  dt.preferences.write(MODULE, "active_tab", "integer", tab_idx)
end

local function save_scope(scope)
  dt.preferences.write(MODULE, "scope", "string", scope)
end

local function save_match_mode(mode_idx)
  dt.preferences.write(MODULE, "match_mode", "integer", mode_idx)
  dt.preferences.write(MODULE, "initialized", "bool", true)
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- F E E D B A C K  H E L P E R S
-- - - - - - - - - - - - - - - - - - - - - - - -

local function current_time_full()
  return os.date("%H:%M:%S")
end

local function set_status(state_line, line2, line3, tooltip_text, toast_msg, is_error)
  local tip = tooltip_text or state_line or ""

  if ghm.widgets.status_state then
    ghm.widgets.status_state.label = state_line or ""
    ghm.widgets.status_state.tooltip = tip
  end
  if ghm.widgets.status_line2 then
    local has_l2 = (line2 ~= nil and line2 ~= "")
    ghm.widgets.status_line2.visible = has_l2
    ghm.widgets.status_line2.label = line2 or ""
    ghm.widgets.status_line2.tooltip = tip
  end
  if ghm.widgets.status_line3 then
    local has_l3 = (line3 ~= nil and line3 ~= "")
    ghm.widgets.status_line3.visible = has_l3
    ghm.widgets.status_line3.label = line3 or ""
    ghm.widgets.status_line3.tooltip = tip
  end

  if toast_msg and toast_msg ~= "" then
    dt.print(toast_msg)
  end

  local log_parts = { state_line or "" }
  if line2 and line2 ~= "" then
    table.insert(log_parts, line2)
  end
  if line3 and line3 ~= "" then
    table.insert(log_parts, line3)
  end
  local log_line = MODULE .. ": " .. table.concat(log_parts, " | ")
  if is_error then
    dt.print_error(log_line)
  elseif state_line and state_line ~= "" then
    dt.print_log(log_line)
  end
end

local function reset_status()
  set_status(
    _("ready"),
    "",
    "",
    _("last operation status.\nhover after running for details."),
    nil,
    false
  )
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- F I L E  &  P A T H  H E L P E R S
-- - - - - - - - - - - - - - - - - - - - - - - -

local function join_path(dir, name)
  if not dir or dir == "" then
    return name or ""
  end
  local last = string.sub(dir, -1)
  if last == "\\" or last == "/" then
    return dir .. (name or "")
  end
  return dir .. PS .. (name or "")
end

local function file_exists(path)
  if not path or path == "" then
    return false
  end
  local f = io.open(path, "rb")
  if f then
    f:close()
    return true
  end
  return false
end

local function file_size(path)
  if not path or path == "" then
    return 0
  end
  local f = io.open(path, "rb")
  if not f then
    return 0
  end
  local size = f:seek("end") or 0
  f:close()
  return size
end

local function read_file_bytes(path)
  if not path or path == "" then
    return nil, "empty path"
  end
  local f, err = io.open(path, "rb")
  if not f then
    return nil, err
  end
  local data = f:read("*a")
  f:close()
  return data
end

local function write_file_bytes(path, data)
  if not path or path == "" then
    return false, "empty path"
  end
  local f, err = io.open(path, "wb")
  if not f then
    return false, err
  end
  local ok, werr = f:write(data)
  f:close()
  if not ok then
    return false, werr
  end
  return true
end

local function safe_rename(src_path, dst_path)
  local last_err = nil
  for attempt = 1, 3 do
    local ok, err = os.rename(src_path, dst_path)
    if ok then
      return true
    end
    last_err = err
    if attempt < 3 then
      dt.control.sleep(100)
    end
  end
  return false, last_err
end

local function safe_remove(path)
  if not file_exists(path) then
    return true, false -- ok, did_delete
  end
  local last_err = nil
  for attempt = 1, 3 do
    local ok, err = os.remove(path)
    if ok then
      return true, true
    end
    last_err = err
    if not file_exists(path) then
      return true, true
    end
    if attempt < 3 then
      dt.control.sleep(100)
    end
  end
  return false, false, last_err
end

local function get_extension_lower(filename)
  return string.match(string.lower(filename or ""), "%.([^%.]+)$") or ""
end

local function get_stem_lower(filename)
  local lower = string.lower(filename or "")
  return string.match(lower, "^(.+)%.[^%.]+$") or lower
end

-- Normalize a denoised DNG stem back to its source RAW stem so ungrouped
-- pairs can still be matched in the same folder.
local function normalize_denoised_stem(filename)
  local stem = get_stem_lower(filename)
  -- strip darktable neural restore suffix (+ optional duplicate numbering like _01)
  stem = string.gsub(stem, "_raw%-denoise_%d+$", "")
  stem = string.gsub(stem, "_raw%-denoise$", "")
  -- strip common external AI denoiser suffixes as fallback in "any dng" mode
  stem = string.gsub(stem, "%-enhanced%-nr$", "")
  stem = string.gsub(stem, "_rawdenoised$", "")
  return stem
end

local function is_dng_filename(filename)
  return get_extension_lower(filename) == "dng"
end

local function has_raw_denoise_suffix(filename)
  local stem = get_stem_lower(filename)
  return string.match(stem, "_raw%-denoise$") ~= nil
      or string.match(stem, "_raw%-denoise_%d+$") ~= nil
end

local function is_denoised_candidate(img, match_mode)
  if not img then
    return false
  end
  if not is_dng_filename(img.filename) then
    return false
  end
  if match_mode == MATCH_RAW_DENOISE then
    return has_raw_denoise_suffix(img.filename)
  end
  return true
end

local function is_original_raw(img)
  if not img then
    return false
  end
  return img.is_raw and (not is_dng_filename(img.filename))
end

-- Pick the primary original non-DNG RAW inside a group (prefer duplicate_index == 0).
local function find_original_raw(members)
  local best = nil
  for _, m in ipairs(members) do
    if is_original_raw(m) then
      if not best then
        best = m
      elseif m.duplicate_index < best.duplicate_index
          or (m.duplicate_index == best.duplicate_index and m.id < best.id) then
        best = m
      end
    end
  end
  return best
end

-- Pick the primary matching denoised DNG inside a group (prefer current leader,
-- then _raw-denoise suffix, then duplicate_index == 0, then lowest id).
local function find_denoised_dng(members, match_mode, leader_id)
  local best = nil
  local best_rank = 999
  for _, m in ipairs(members) do
    if is_denoised_candidate(m, match_mode) then
      local rank = 10
      if leader_id and m.id == leader_id then
        rank = 1
      elseif has_raw_denoise_suffix(m.filename) and m.duplicate_index == 0 then
        rank = 2
      elseif has_raw_denoise_suffix(m.filename) then
        rank = 3
      elseif m.duplicate_index == 0 then
        rank = 4
      else
        rank = 5
      end
      if rank < best_rank
          or (rank == best_rank and best and (
            m.duplicate_index < best.duplicate_index
            or (m.duplicate_index == best.duplicate_index and m.id < best.id)
          )) then
        best = m
        best_rank = rank
      end
    end
  end
  return best
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- X M P  S A N I T I Z A T I O N  &  T R A N S F E R
-- - - - - - - - - - - - - - - - - - - - - - - -

local function xml_escape_attr(str)
  local s = tostring(str or "")
  s = string.gsub(s, "&", "&amp;")
  s = string.gsub(s, "\"", "&quot;")
  s = string.gsub(s, "<", "&lt;")
  s = string.gsub(s, ">", "&gt;")
  return s
end

-- Extract the first matching history <rdf:li .../> attributes for a given
-- darktable:operation inside <darktable:history>...</darktable:history>.
local function extract_history_op_info(xmp_text, op_name)
  if not xmp_text then
    return nil
  end
  local hist_block = string.match(xmp_text, "<darktable:history>(.-)</darktable:history>")
  if not hist_block then
    return nil
  end
  local pattern = 'darktable:operation="' .. op_name .. '"'
  for item in string.gmatch(hist_block, "<rdf:li.-/>") do
    if string.find(item, pattern, 1, true) then
      local params = string.match(item, 'darktable:params="([^"]*)"')
      local modver = string.match(item, 'darktable:modversion="([^"]*)"')
      if params then
        return { params = params, modversion = modver }
      end
    end
  end
  return nil
end

local function count_history_op(xmp_text, op_name)
  if not xmp_text then
    return 0
  end
  local hist_block = string.match(xmp_text, "<darktable:history>(.-)</darktable:history>")
  if not hist_block then
    return 0
  end
  local pattern = 'darktable:operation="' .. op_name .. '"'
  local count = 0
  for item in string.gmatch(hist_block, "<rdf:li.-/>") do
    if string.find(item, pattern, 1, true) then
      count = count + 1
    end
  end
  return count
end

-- Replace darktable:params (and modversion) of an operation inside <darktable:history>.
local function replace_history_op_params(xmp_text, op_name, new_params, new_modver)
  local hist_start, hist_end = string.find(xmp_text, "<darktable:history>.-</darktable:history>")
  if not hist_start then
    return xmp_text
  end
  local prefix = string.sub(xmp_text, 1, hist_start - 1)
  local hist_block = string.sub(xmp_text, hist_start, hist_end)
  local suffix = string.sub(xmp_text, hist_end + 1)

  local op_needle = 'darktable:operation="' .. op_name .. '"'
  local replaced = false

  local updated_hist = string.gsub(hist_block, "<rdf:li.-/>", function(item)
    if (not replaced) and string.find(item, op_needle, 1, true) then
      replaced = true
      local out = string.gsub(item, 'darktable:params="[^"]*"', function()
        return 'darktable:params="' .. new_params .. '"'
      end, 1)
      if new_modver then
        out = string.gsub(out, 'darktable:modversion="[^"]*"', function()
          return 'darktable:modversion="' .. new_modver .. '"'
        end, 1)
      end
      return out
    end
    return item
  end)

  return prefix .. updated_hist .. suffix
end

-- Prepare a clean temporary XMP from source XMP tailored for target image:
--   1. Update xmpMM:DerivedFrom to target filename.
--   2. Strip darktable:neural_restore on DNG -> RAW (preserve target's stamp on RAW -> DNG).
--   3. Strip stale history hashes so darktable recomputes exact hashes on load.
--   4. Preserve target's rawprepare params when source only has a single default rawprepare.
--   5. Preserve target's colorin params when source uses an auto-default matrix
--      (embedded vs standard matrix), while preserving user-customized colorin profiles.
--   6. Update darktable|format|<src_ext> -> darktable|format|<dst_ext> tags.
local function prepare_transfer_xmp(src_xmp, dst_xmp, src_filename, dst_filename, direction)
  local out = src_xmp

  -- 1. Update DerivedFrom
  local escaped_dst = xml_escape_attr(dst_filename)
  out = string.gsub(out, 'xmpMM:DerivedFrom="[^"]*"', function()
    return 'xmpMM:DerivedFrom="' .. escaped_dst .. '"'
  end, 1)

  -- 2. Handle darktable:neural_restore flag
  if direction == "dng_to_raw" then
    out = string.gsub(out, '%s*darktable:neural_restore="[^"]*"', "")
  elseif direction == "raw_to_dng" and dst_xmp then
    local dst_nr = string.match(dst_xmp, 'darktable:neural_restore="([^"]*)"')
    if dst_nr and not string.find(out, 'darktable:neural_restore="', 1, true) then
      out = string.gsub(out, '(darktable:xmp_version="[^"]*")', function(ver_attr)
        return ver_attr .. '\n   darktable:neural_restore="' .. xml_escape_attr(dst_nr) .. '"'
      end, 1)
    end
  end

  -- 3. Strip stale history hashes so darktable computes exact current/basic hashes
  out = string.gsub(out, '%s*darktable:history_basic_hash="[^"]*"', "")
  out = string.gsub(out, '%s*darktable:history_auto_hash="[^"]*"', "")
  out = string.gsub(out, '%s*darktable:history_current_hash="[^"]*"', "")

  -- 4 & 5. Preserve target-specific rawprepare & default colorin if available
  if dst_xmp then
    if count_history_op(out, "rawprepare") == 1 then
      local dst_rp = extract_history_op_info(dst_xmp, "rawprepare")
      if dst_rp then
        out = replace_history_op_params(out, "rawprepare", dst_rp.params, dst_rp.modversion)
      end
    end

    if count_history_op(out, "colorin") == 1 then
      local src_ci = extract_history_op_info(out, "colorin")
      local dst_ci = extract_history_op_info(dst_xmp, "colorin")
      if src_ci and dst_ci and DEFAULT_COLORIN_PARAMS[src_ci.params] then
        out = replace_history_op_params(out, "colorin", dst_ci.params, dst_ci.modversion)
      end
    end
  end

  -- 6. Fix format auto-tags (darktable|format|<ext>)
  local src_ext = get_extension_lower(src_filename)
  local dst_ext = get_extension_lower(dst_filename)
  if src_ext ~= "" and dst_ext ~= "" and src_ext ~= dst_ext then
    local hier_src = "<rdf:li>darktable|format|" .. src_ext .. "</rdf:li>"
    local hier_dst = "<rdf:li>darktable|format|" .. dst_ext .. "</rdf:li>"
    if string.find(out, hier_src, 1, true) then
      local escaped_hier_src = string.gsub(hier_src, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
      out = string.gsub(out, escaped_hier_src, function() return hier_dst end)

      -- also update matching <dc:subject> leaf tag inside <dc:subject>...</dc:subject>
      local subj_start, subj_end = string.find(out, "<dc:subject>.-</dc:subject>")
      if subj_start then
        local sprefix = string.sub(out, 1, subj_start - 1)
        local sblock  = string.sub(out, subj_start, subj_end)
        local ssuffix = string.sub(out, subj_end + 1)
        local li_src = "<rdf:li>" .. src_ext .. "</rdf:li>"
        local li_dst = "<rdf:li>" .. dst_ext .. "</rdf:li>"
        local escaped_li_src = string.gsub(li_src, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
        sblock = string.gsub(sblock, escaped_li_src, function() return li_dst end, 1)
        out = sprefix .. sblock .. ssuffix
      end
    end
  end

  return out
end

-- Ensure source XMP exists on disk (triggers a sync write if missing and waits briefly).
local function ensure_source_xmp(img)
  local sidecar = img.sidecar
  if file_exists(sidecar) then
    return sidecar, nil
  end
  -- trigger DT_IMAGE_CACHE_SAFE write release -> dt_image_synch_xmp
  pcall(function()
    img.has_txt = img.has_txt
  end)
  for _ = 1, 6 do
    dt.control.sleep(250)
    if file_exists(sidecar) then
      return sidecar, nil
    end
  end
  return nil, "source xmp not found: " .. tostring(img.filename)
end

-- Transfer history + metadata from src_img to dst_img using a sanitized temp XMP.
-- Returns: ok (bool), info_table_or_err
local function transfer_image_history(src_img, dst_img, opts)
  opts = opts or {}
  local direction = opts.direction or "dng_to_raw"
  local backup_dst = (opts.backup_dst == true)

  local src_sidecar, src_err = ensure_source_xmp(src_img)
  if not src_sidecar then
    return false, src_err
  end

  local src_xmp, read_err = read_file_bytes(src_sidecar)
  if not src_xmp or #src_xmp == 0 then
    return false, "could not read source xmp: " .. tostring(read_err)
  end

  local dst_sidecar = dst_img.sidecar
  local dst_xmp = nil
  local dst_had_xmp = file_exists(dst_sidecar)
  if dst_had_xmp then
    dst_xmp = read_file_bytes(dst_sidecar)
  end

  local backup_created = false
  local backup_preserved = false

  if backup_dst and dst_had_xmp then
    local backup_path = dst_sidecar .. ".backup"
    if file_exists(backup_path) then
      -- Preserve existing pre-transfer .backup so re-runs never clobber it
      backup_preserved = true
    else
      local ren_ok, ren_err = safe_rename(dst_sidecar, backup_path)
      if not ren_ok then
        return false, "failed to rename xmp to .backup: " .. tostring(ren_err)
      end
      backup_created = true
    end
  end

  local sanitized_xmp = prepare_transfer_xmp(
    src_xmp, dst_xmp, src_img.filename, dst_img.filename, direction
  )

  ghm.tmp_seq = ghm.tmp_seq + 1
  local tmp_dir = dt.configuration.tmp_dir or dst_img.path
  local tmp_path = join_path(
    tmp_dir,
    string.format("dt_ghm_%d_%d_%d.xmp", os.time(), dst_img.id, ghm.tmp_seq)
  )

  local w_ok, w_err = write_file_bytes(tmp_path, sanitized_xmp)
  if not w_ok then
    return false, "failed to write temp xmp: " .. tostring(w_err)
  end

  local apply_ok, apply_res = pcall(function()
    return dst_img:apply_sidecar(tmp_path)
  end)

  safe_remove(tmp_path)

  if not apply_ok or not apply_res then
    -- If we just created the backup and apply_sidecar failed, restore original XMP
    if backup_created and not file_exists(dst_sidecar) then
      safe_rename(dst_sidecar .. ".backup", dst_sidecar)
    end
    return false, "apply_sidecar failed for " .. tostring(dst_img.filename)
  end

  -- Trigger DT_IMAGE_CACHE_SAFE write release so darktable writes dst_img.sidecar
  -- with the newly applied history stack.
  pcall(function()
    dst_img.has_txt = dst_img.has_txt
  end)

  return true, {
    backup_created = backup_created,
    backup_preserved = backup_preserved,
  }
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- C O R E  G R O U P  &  W O R K F L O W  L O G I C
-- - - - - - - - - - - - - - - - - - - - - - - -

local function snapshot_images(source)
  local list = {}
  if not source then
    return list
  end
  for _, img in ipairs(source) do
    table.insert(list, img)
  end
  return list
end

local function refresh_lighttable_grouping()
  local ok, grouping_on = pcall(function()
    return dt.gui.libs.global_toolbox.grouping
  end)
  if ok and grouping_on then
    pcall(function()
      dt.gui.libs.global_toolbox.grouping = false
      dt.control.sleep(50)
      dt.gui.libs.global_toolbox.grouping = true
    end)
  end
end

-- Collect unique groups from a snapshot of images.
local function collect_groups(images)
  local groups = {}
  local seen_leaders = {}

  for _, img in ipairs(images) do
    local ok_ldr, leader = pcall(function() return img.group_leader end)
    if ok_ldr and leader and not seen_leaders[leader.id] then
      seen_leaders[leader.id] = true
      local members = img:get_group_members()
      table.insert(groups, {
        leader = leader,
        members = members,
      })
    end
  end
  return groups
end

-- Delete all matching denoised DNG entries (and their physical files + XMPs)
-- from a group that has a verified companion original RAW.
local function cleanup_group_denoised(group, match_mode)
  local res = {
    dngs_removed = 0,
    files_deleted = 0,
    xmps_deleted = 0,
    bytes_freed = 0,
    errors = 0,
    last_error = nil,
  }

  local raw_img = find_original_raw(group.members)
  if not raw_img then
    return res
  end

  local targets = {}
  for _, m in ipairs(group.members) do
    if is_denoised_candidate(m, match_mode) then
      table.insert(targets, m)
    end
  end

  if #targets == 0 then
    return res
  end

  -- Promote original RAW as group leader before deleting the DNG(s)
  if group.leader and group.leader.id ~= raw_img.id then
    pcall(function()
      raw_img:make_group_leader()
    end)
  end

  -- Snapshot all file paths BEFORE calling :delete() (image userdata invalidates after delete)
  local physical_files = {}
  local sidecar_files = {}
  local physical_seen = {}

  for _, dng in ipairs(targets) do
    local fpath = join_path(dng.path, dng.filename)
    local spath = dng.sidecar
    if not physical_seen[fpath] then
      physical_seen[fpath] = true
      table.insert(physical_files, fpath)
    end
    table.insert(sidecar_files, spath)
    table.insert(sidecar_files, spath .. ".backup")
  end

  -- Check whether any non-deleted member still references the same physical file
  local still_referenced = {}
  for _, m in ipairs(group.members) do
    if not is_denoised_candidate(m, match_mode) then
      still_referenced[join_path(m.path, m.filename)] = true
    end
  end

  -- 1. Remove from darktable database
  for _, dng in ipairs(targets) do
    local del_ok, del_err = pcall(function()
      dng:delete()
    end)
    if del_ok then
      res.dngs_removed = res.dngs_removed + 1
    else
      res.errors = res.errors + 1
      res.last_error = tostring(del_err)
      dt.print_error(MODULE .. ": db delete failed: " .. tostring(del_err))
    end
  end

  -- 2. Delete sidecar XMPs (and any stale DNG .xmp.backup)
  for _, spath in ipairs(sidecar_files) do
    if file_exists(spath) then
      local sz = file_size(spath)
      local rm_ok, did_del, rm_err = safe_remove(spath)
      if rm_ok and did_del then
        res.xmps_deleted = res.xmps_deleted + 1
        res.bytes_freed = res.bytes_freed + sz
      elseif not rm_ok then
        res.errors = res.errors + 1
        res.last_error = tostring(rm_err)
        dt.print_error(MODULE .. ": failed to delete xmp " .. spath .. ": " .. tostring(rm_err))
      end
    end
  end

  -- 3. Delete physical DNG files from disk
  for _, fpath in ipairs(physical_files) do
    if not still_referenced[fpath] and file_exists(fpath) then
      local sz = file_size(fpath)
      local rm_ok, did_del, rm_err = safe_remove(fpath)
      if rm_ok and did_del then
        res.files_deleted = res.files_deleted + 1
        res.bytes_freed = res.bytes_freed + sz
      elseif not rm_ok then
        res.errors = res.errors + 1
        res.last_error = tostring(rm_err)
        dt.print_error(MODULE .. ": failed to delete file " .. fpath .. ": " .. tostring(rm_err))
      end
    end
  end

  return res
end

-- Delete .backup XMP files for original RAWs in the given group list.
local function cleanup_backup_xmps(groups, job, progress_start, progress_span)
  local stats = {
    checked = 0,
    backups_deleted = 0,
    bytes_freed = 0,
    errors = 0,
    last_error = nil,
  }

  local seen_paths = {}
  local total = #groups

  for idx, group in ipairs(groups) do
    if job and not job.valid then
      break
    end
    for _, m in ipairs(group.members) do
      local ok_raw, orig = pcall(is_original_raw, m)
      if ok_raw and orig then
        local ok_sc, sidecar = pcall(function() return m.sidecar end)
        if ok_sc and sidecar and sidecar ~= "" then
          local bpath = sidecar .. ".backup"
          if not seen_paths[bpath] then
            seen_paths[bpath] = true
            stats.checked = stats.checked + 1
            if file_exists(bpath) then
              local sz = file_size(bpath)
              local rm_ok, did_del, rm_err = safe_remove(bpath)
              if rm_ok and did_del then
                stats.backups_deleted = stats.backups_deleted + 1
                stats.bytes_freed = stats.bytes_freed + sz
              elseif not rm_ok then
                stats.errors = stats.errors + 1
                stats.last_error = tostring(rm_err)
                dt.print_error(MODULE .. ": failed to delete backup " .. bpath .. ": " .. tostring(rm_err))
              end
            end
          end
        end
      end
    end

    if job and job.valid and total > 0 and (idx % 20 == 0 or idx == total) then
      job.percent = progress_start + progress_span * (idx / total)
    end
  end

  return stats
end

-- WORKFLOW 1: Transfer denoised DNG leader history -> original RAW
-- (with optional chained Step 2 & Step 3)
local function run_to_raw(images, match_mode, do_delete_dng, do_delete_backups, job)
  local stats = {
    scanned = #images,
    groups_checked = 0,
    groups_matched = 0,
    transferred = 0,
    backups_created = 0,
    backups_preserved = 0,
    dngs_removed = 0,
    files_deleted = 0,
    xmps_deleted = 0,
    backups_deleted = 0,
    bytes_freed = 0,
    skipped_not_leader = 0,
    skipped_no_raw = 0,
    errors = 0,
    last_error = nil,
    cancelled = false,
  }

  local groups = collect_groups(images)
  local total = #groups
  local transfer_span = do_delete_backups and 0.85 or 1.0
  local backup_targets = {}

  for idx, group in ipairs(groups) do
    if job and not job.valid then
      stats.cancelled = true
      break
    end

    stats.groups_checked = stats.groups_checked + 1
    local leader = group.leader

    if not is_denoised_candidate(leader, match_mode) then
      stats.skipped_not_leader = stats.skipped_not_leader + 1
    else
      local raw_img = find_original_raw(group.members)
      if not raw_img then
        stats.skipped_no_raw = stats.skipped_no_raw + 1
      else
        stats.groups_matched = stats.groups_matched + 1

        local ok, info = transfer_image_history(leader, raw_img, {
          direction = "dng_to_raw",
          backup_dst = true,
        })

        if ok then
          stats.transferred = stats.transferred + 1
          if info.backup_created then
            stats.backups_created = stats.backups_created + 1
          elseif info.backup_preserved then
            stats.backups_preserved = stats.backups_preserved + 1
          end

          table.insert(backup_targets, { members = { raw_img } })

          if do_delete_dng then
            local c_res = cleanup_group_denoised(group, match_mode)
            stats.dngs_removed = stats.dngs_removed + c_res.dngs_removed
            stats.files_deleted = stats.files_deleted + c_res.files_deleted
            stats.xmps_deleted = stats.xmps_deleted + c_res.xmps_deleted
            stats.bytes_freed = stats.bytes_freed + c_res.bytes_freed
            stats.errors = stats.errors + c_res.errors
            if c_res.last_error then
              stats.last_error = c_res.last_error
            end
          end
        else
          stats.errors = stats.errors + 1
          stats.last_error = tostring(info)
          dt.print_error(MODULE .. ": transfer failed (" .. leader.filename .. " -> " .. raw_img.filename .. "): " .. tostring(info))
        end
      end
    end

    if job and job.valid and total > 0 and (idx % 10 == 0 or idx == total) then
      job.percent = transfer_span * (idx / total)
    end
  end

  if do_delete_backups and not stats.cancelled and #backup_targets > 0 then
    local b_stats = cleanup_backup_xmps(backup_targets, job, transfer_span, 1.0 - transfer_span)
    stats.backups_deleted = stats.backups_deleted + b_stats.backups_deleted
    stats.bytes_freed = stats.bytes_freed + b_stats.bytes_freed
    stats.errors = stats.errors + b_stats.errors
    if b_stats.last_error then
      stats.last_error = b_stats.last_error
    end
  end

  if stats.dngs_removed > 0 then
    refresh_lighttable_grouping()
  end

  return stats
end

-- WORKFLOW 2: Standalone cleanup of denoised DNG + XMP files and/or .backup XMPs
local function run_cleanup(images, match_mode, do_delete_dng, do_delete_backups, job)
  local stats = {
    scanned = #images,
    groups_checked = 0,
    dngs_removed = 0,
    files_deleted = 0,
    xmps_deleted = 0,
    backups_deleted = 0,
    bytes_freed = 0,
    skipped_no_raw = 0,
    errors = 0,
    last_error = nil,
    cancelled = false,
  }

  local groups = collect_groups(images)
  local total = #groups

  local dng_span = (do_delete_dng and do_delete_backups) and 0.65
    or (do_delete_dng and 1.0 or 0.0)

  -- Snapshot original RAWs for backup cleanup BEFORE deleting any DNGs
  local raw_groups_for_backup = {}
  if do_delete_backups then
    for _, group in ipairs(groups) do
      local raws = {}
      for _, m in ipairs(group.members) do
        if is_original_raw(m) then
          table.insert(raws, m)
        end
      end
      if #raws > 0 then
        table.insert(raw_groups_for_backup, { members = raws })
      end
    end
  end

  if do_delete_dng then
    for idx, group in ipairs(groups) do
      if job and not job.valid then
        stats.cancelled = true
        break
      end

      stats.groups_checked = stats.groups_checked + 1
      local has_candidate = false
      for _, m in ipairs(group.members) do
        if is_denoised_candidate(m, match_mode) then
          has_candidate = true
          break
        end
      end

      if has_candidate then
        local raw_img = find_original_raw(group.members)
        if not raw_img then
          stats.skipped_no_raw = stats.skipped_no_raw + 1
        else
          local c_res = cleanup_group_denoised(group, match_mode)
          stats.dngs_removed = stats.dngs_removed + c_res.dngs_removed
          stats.files_deleted = stats.files_deleted + c_res.files_deleted
          stats.xmps_deleted = stats.xmps_deleted + c_res.xmps_deleted
          stats.bytes_freed = stats.bytes_freed + c_res.bytes_freed
          stats.errors = stats.errors + c_res.errors
          if c_res.last_error then
            stats.last_error = c_res.last_error
          end
        end
      end

      if job and job.valid and total > 0 and (idx % 10 == 0 or idx == total) then
        job.percent = dng_span * (idx / total)
      end
    end
  else
    stats.groups_checked = total
  end

  if do_delete_backups and not stats.cancelled then
    local b_stats = cleanup_backup_xmps(raw_groups_for_backup, job, dng_span, 1.0 - dng_span)
    stats.backups_deleted = b_stats.backups_deleted
    stats.bytes_freed = stats.bytes_freed + b_stats.bytes_freed
    stats.errors = stats.errors + b_stats.errors
    if b_stats.last_error then
      stats.last_error = b_stats.last_error
    end
  end

  if stats.dngs_removed > 0 then
    refresh_lighttable_grouping()
  end

  return stats
end

-- WORKFLOW 3: Re-apply original RAW history -> regenerated denoised DNG
-- (ensuring denoised DNG is grouped with original RAW and set as group leader)
local function run_to_dng(images, match_mode, ensure_group_leader, backup_dng_xmp, job)
  local stats = {
    scanned = #images,
    groups_checked = 0,
    pairs_matched = 0,
    grouped_pairs = 0,
    leaders_set = 0,
    transferred = 0,
    backups_created = 0,
    skipped_no_pair = 0,
    errors = 0,
    last_error = nil,
    cancelled = false,
  }

  local groups_changed = false

  -- Optional pre-pass: if any matching denoised DNG is ungrouped (singleton),
  -- pair it with its original RAW in the same folder by normalized base stem.
  if ensure_group_leader then
    local raw_by_key = {}
    for _, img in ipairs(images) do
      if is_original_raw(img) then
        local key = string.lower(img.path or "") .. "\0" .. get_stem_lower(img.filename)
        local existing = raw_by_key[key]
        if not existing or img.duplicate_index < existing.duplicate_index then
          raw_by_key[key] = img
        end
      end
    end

    for _, img in ipairs(images) do
      if job and not job.valid then
        stats.cancelled = true
        break
      end
      if is_denoised_candidate(img, match_mode) then
        local members = img:get_group_members()
        if not find_original_raw(members) then
          local key = string.lower(img.path or "") .. "\0" .. normalize_denoised_stem(img.filename)
          local raw_match = raw_by_key[key]
          if raw_match and raw_match.id ~= img.id then
            img:group_with(raw_match)
            stats.grouped_pairs = stats.grouped_pairs + 1
            groups_changed = true
          end
        end
      end
    end
  end

  if stats.cancelled then
    return stats
  end

  local groups = collect_groups(images)
  local total = #groups

  for idx, group in ipairs(groups) do
    if job and not job.valid then
      stats.cancelled = true
      break
    end

    stats.groups_checked = stats.groups_checked + 1
    local raw_img = find_original_raw(group.members)
    local dng_img = find_denoised_dng(group.members, match_mode, group.leader and group.leader.id)

    if not raw_img or not dng_img then
      stats.skipped_no_pair = stats.skipped_no_pair + 1
    else
      -- If ensure_group_leader is off, only process groups where DNG is already leader
      if (not ensure_group_leader) and (not group.leader or group.leader.id ~= dng_img.id) then
        stats.skipped_no_pair = stats.skipped_no_pair + 1
      else
        stats.pairs_matched = stats.pairs_matched + 1

        if ensure_group_leader and (not group.leader or group.leader.id ~= dng_img.id) then
          dng_img:make_group_leader()
          stats.leaders_set = stats.leaders_set + 1
          groups_changed = true
        end

        local ok, info = transfer_image_history(raw_img, dng_img, {
          direction = "raw_to_dng",
          backup_dst = backup_dng_xmp,
        })

        if ok then
          stats.transferred = stats.transferred + 1
          if info.backup_created then
            stats.backups_created = stats.backups_created + 1
          end
        else
          stats.errors = stats.errors + 1
          stats.last_error = tostring(info)
          dt.print_error(MODULE .. ": re-apply failed (" .. raw_img.filename .. " -> " .. dng_img.filename .. "): " .. tostring(info))
        end
      end
    end

    if job and job.valid and total > 0 and (idx % 10 == 0 or idx == total) then
      job.percent = idx / total
    end
  end

  if groups_changed then
    refresh_lighttable_grouping()
  end

  return stats
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- U I  S T A T E  &  T A B / S C O P E  L O G I C
-- - - - - - - - - - - - - - - - - - - - - - - -

local function get_match_mode()
  local idx = ghm.widgets.match_mode and ghm.widgets.match_mode.selected or DEFAULT_MATCH_MODE
  if not idx or idx < 1 or idx > #MATCH_MODES then
    idx = DEFAULT_MATCH_MODE
  end
  return idx, MATCH_MODES[idx]
end

local function update_execute_button()
  if not ghm.widgets.execute_btn then
    return
  end
  local s_lbl = scope_label(ghm.scope)

  if ghm.active_tab == TAB_TO_RAW then
    local del_dng = ghm.widgets.to_raw_del_dng and ghm.widgets.to_raw_del_dng.value
    local del_bak = ghm.widgets.to_raw_del_bak and ghm.widgets.to_raw_del_bak.value
    if del_dng and del_bak then
      ghm.widgets.execute_btn.label = _("transfer & full cleanup")
      ghm.widgets.execute_btn.tooltip = string.format(
        _("transfer denoised leader history\nto original raw in %s, delete\ndenoised files and .backup xmps"), s_lbl
      )
    elseif del_dng then
      ghm.widgets.execute_btn.label = _("transfer & delete dngs")
      ghm.widgets.execute_btn.tooltip = string.format(
        _("transfer denoised leader history\nto original raw in %s, backup\nraw xmp, and delete denoised files"), s_lbl
      )
    elseif del_bak then
      ghm.widgets.execute_btn.label = _("transfer & clear backups")
      ghm.widgets.execute_btn.tooltip = string.format(
        _("transfer denoised leader history\nto original raw in %s and remove\n.backup xmp files"), s_lbl
      )
    else
      ghm.widgets.execute_btn.label = _("transfer to raw")
      ghm.widgets.execute_btn.tooltip = string.format(
        _("replace original raw history with\ndenoised leader history in %s\n(existing raw xmp -> .backup)"), s_lbl
      )
    end
  elseif ghm.active_tab == TAB_CLEANUP then
    local del_dng = ghm.widgets.cleanup_del_dng and ghm.widgets.cleanup_del_dng.value
    local del_bak = ghm.widgets.cleanup_del_bak and ghm.widgets.cleanup_del_bak.value
    if del_dng and del_bak then
      ghm.widgets.execute_btn.label = _("delete dngs & backups")
      ghm.widgets.execute_btn.tooltip = string.format(
        _("delete paired denoised dng + xmp\nfiles and raw .backup xmps\nfor %s"), s_lbl
      )
    elseif del_dng then
      ghm.widgets.execute_btn.label = _("delete denoised files")
      ghm.widgets.execute_btn.tooltip = string.format(
        _("remove paired denoised dng + xmp\nfiles from catalog and disk\nfor %s"), s_lbl
      )
    elseif del_bak then
      ghm.widgets.execute_btn.label = _("delete .backup xmps")
      ghm.widgets.execute_btn.tooltip = string.format(
        _("delete .backup xmp files for\noriginal raw images in %s"), s_lbl
      )
    else
      ghm.widgets.execute_btn.label = _("run cleanup")
      ghm.widgets.execute_btn.tooltip = _("select at least one cleanup\noption above first")
    end
  else
    ghm.widgets.execute_btn.label = _("apply raw history to dng")
    ghm.widgets.execute_btn.tooltip = string.format(
      _("re-apply original raw history to\nregenerated denoised dng files\nin %s"), s_lbl
    )
  end
end

local function apply_tab_state()
  local tabs = {
    ghm.widgets.tab_to_raw,
    ghm.widgets.tab_cleanup,
    ghm.widgets.tab_to_dng,
  }
  for idx, btn in ipairs(tabs) do
    if btn then
      btn.name = (idx == ghm.active_tab) and "dt_lua_tab_active" or "dt_lua_tab"
    end
  end

  local is_to_raw  = (ghm.active_tab == TAB_TO_RAW)
  local is_cleanup = (ghm.active_tab == TAB_CLEANUP)
  local is_to_dng  = (ghm.active_tab == TAB_TO_DNG)

  if ghm.widgets.to_raw_del_dng then ghm.widgets.to_raw_del_dng.visible = is_to_raw end
  if ghm.widgets.to_raw_del_bak then ghm.widgets.to_raw_del_bak.visible = is_to_raw end

  if ghm.widgets.cleanup_del_dng then ghm.widgets.cleanup_del_dng.visible = is_cleanup end
  if ghm.widgets.cleanup_del_bak then ghm.widgets.cleanup_del_bak.visible = is_cleanup end

  if ghm.widgets.to_dng_ensure_leader then ghm.widgets.to_dng_ensure_leader.visible = is_to_dng end
  if ghm.widgets.to_dng_backup_xmp then ghm.widgets.to_dng_backup_xmp.visible = is_to_dng end

  update_execute_button()
end

local function switch_tab(new_tab)
  if new_tab < TAB_TO_RAW or new_tab > TAB_TO_DNG then
    return
  end
  ghm.active_tab = new_tab
  apply_tab_state()
  save_tab(new_tab)
end

local function set_scope(new_scope)
  if new_scope ~= SCOPE_COLLECTION and new_scope ~= SCOPE_SELECTED then
    new_scope = DEFAULT_SCOPE
  end
  ghm.scope = new_scope
  save_scope(new_scope)

  local is_col = (new_scope == SCOPE_COLLECTION)
  if ghm.widgets.radio_collection and ghm.widgets.radio_collection.value ~= is_col then
    ghm.widgets.radio_collection.value = is_col
  end
  if ghm.widgets.radio_selected and ghm.widgets.radio_selected.value ~= (not is_col) then
    ghm.widgets.radio_selected.value = not is_col
  end
  update_execute_button()
end

local function on_radio_clicked(button_scope, widget)
  if widget.value then
    if ghm.scope ~= button_scope then
      set_scope(button_scope)
    end
  else
    if ghm.scope == button_scope then
      widget.value = true
    end
  end
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- A C T I O N  E X E C U T O R
-- - - - - - - - - - - - - - - - - - - - - - - -

local function execute_active_tab()
  if ghm.running then
    dt.print(_("group history manager is already running"))
    return
  end

  local tab = ghm.active_tab
  local scope = ghm.scope
  local scope_lbl = scope_label(scope)
  local match_idx, match_lbl = get_match_mode()

  save_match_mode(match_idx)
  save_scope(scope)

  local source = (scope == SCOPE_SELECTED) and dt.gui.selection() or dt.collection
  local images = snapshot_images(source)
  local t_now = current_time_full()

  if #images < 1 then
    local reason = (scope == SCOPE_SELECTED)
      and _("no images selected")
      or _("collection is empty")
    set_status(
      string.format(_("failed · %s"), t_now),
      _("processed: 0"),
      _("checked: 0"),
      string.format("failed · %s\n%s", t_now, wrap_text(reason, 36)),
      _("failed: ") .. reason,
      false
    )
    return
  end

  if tab == TAB_CLEANUP then
    local del_dng = ghm.widgets.cleanup_del_dng.value
    local del_bak = ghm.widgets.cleanup_del_bak.value
    if not del_dng and not del_bak then
      local reason = _("select at least one cleanup option")
      set_status(
        string.format(_("failed · %s"), t_now),
        "",
        string.format(_("checked: %d"), #images),
        string.format("failed · %s\n%s", t_now, wrap_text(reason, 36)),
        _("failed: ") .. reason,
        false
      )
      return
    end
  end

  ghm.running = true
  set_status(
    _("running..."),
    "",
    string.format(_("checked: %d"), #images),
    string.format(_("processing %s\n(%s)"), scope_lbl, plural(#images, "image")),
    nil,
    false
  )

  local job_title = (tab == TAB_TO_RAW) and _("transferring leader history to raw")
    or (tab == TAB_CLEANUP) and _("cleaning up denoised & backup files")
    or _("applying raw history to denoised dng")

  local job = nil
  local job_ok, created_job = pcall(
    dt.gui.create_job,
    job_title,
    true,
    function(j) j.valid = false end
  )
  if job_ok then
    job = created_job
  end

  local ok, result_or_err = pcall(function()
    if tab == TAB_TO_RAW then
      return run_to_raw(
        images,
        match_idx,
        ghm.widgets.to_raw_del_dng.value,
        ghm.widgets.to_raw_del_bak.value,
        job
      )
    elseif tab == TAB_CLEANUP then
      return run_cleanup(
        images,
        match_idx,
        ghm.widgets.cleanup_del_dng.value,
        ghm.widgets.cleanup_del_bak.value,
        job
      )
    else
      return run_to_dng(
        images,
        match_idx,
        ghm.widgets.to_dng_ensure_leader.value,
        ghm.widgets.to_dng_backup_xmp.value,
        job
      )
    end
  end)

  if job then
    pcall(function()
      if job.valid then
        job.valid = false
      end
    end)
  end
  ghm.running = false

  local t_full = current_time_full()

  if not ok then
    local err_str = tostring(result_or_err)
    set_status(
      string.format(_("failed · %s"), t_full),
      _("errors: 1"),
      string.format(_("checked: %d"), #images),
      string.format("failed · %s\nscope: %s\n%s", t_full, scope_lbl, wrap_text(err_str, 38)),
      _("failed — hover status for details"),
      true
    )
    return
  end

  local r = result_or_err
  local state_word = r.cancelled and _("cancelled")
    or (r.errors > 0 and _("done (with errors)") or _("success"))

  if tab == TAB_TO_RAW then
    local line2 = string.format(_("transferred: %d"), r.transferred)
    if r.files_deleted > 0 then
      line2 = string.format(_("transferred: %d · freed: %s"), r.transferred, format_bytes(r.bytes_freed))
    end
    local line3 = string.format(_("groups: %d · errors: %d"), r.groups_checked, r.errors)

    local toast = string.format(
      _("%s: %s to raw"),
      state_word, plural(r.transferred, "history", "histories")
    )
    if r.files_deleted > 0 then
      toast = toast .. string.format(_(", %s deleted (%s)"), plural(r.files_deleted, "dng"), format_bytes(r.bytes_freed))
    end
    if r.backups_deleted > 0 then
      toast = toast .. string.format(_(", %s removed"), plural(r.backups_deleted, "backup"))
    end

    local tip_lines = {
      string.format("to raw · %s (%s)", t_full, state_word),
      string.format("scope: %s (%d imgs / %d groups)", scope_lbl, r.scanned, r.groups_checked),
      string.format("match: %s", match_lbl),
      string.format("transferred: %d / %d matched", r.transferred, r.groups_matched),
      string.format("backups created: %d (kept existing: %d)", r.backups_created, r.backups_preserved),
      string.format("dngs removed: %d (%d files, %d xmps)", r.dngs_removed, r.files_deleted, r.xmps_deleted),
      string.format("backups deleted: %d", r.backups_deleted),
      string.format("space freed: %s", format_bytes(r.bytes_freed)),
      string.format("skipped (not leader: %d, no raw: %d)", r.skipped_not_leader, r.skipped_no_raw),
      string.format("errors: %d", r.errors),
    }
    if r.last_error then
      table.insert(tip_lines, "last error:\n" .. wrap_text(r.last_error, 38))
    end

    set_status(
      string.format("%s · %s", state_word, t_full),
      line2,
      line3,
      table.concat(tip_lines, "\n"),
      toast,
      r.errors > 0
    )

  elseif tab == TAB_CLEANUP then
    local line2 = string.format(
      _("dngs: %d · backups: %d"),
      r.files_deleted, r.backups_deleted
    )
    local line3 = string.format(
      _("freed: %s · errors: %d"),
      format_bytes(r.bytes_freed), r.errors
    )

    local toast = string.format(
      _("%s: %s, %s (%s freed)"),
      state_word,
      plural(r.files_deleted, "dng"),
      plural(r.backups_deleted, "backup"),
      format_bytes(r.bytes_freed)
    )

    local tip_lines = {
      string.format("cleanup · %s (%s)", t_full, state_word),
      string.format("scope: %s (%d imgs / %d groups)", scope_lbl, r.scanned, r.groups_checked),
      string.format("match: %s", match_lbl),
      string.format("dngs removed from db: %d", r.dngs_removed),
      string.format("dng files deleted: %d", r.files_deleted),
      string.format("dng xmps deleted: %d", r.xmps_deleted),
      string.format("raw .backup xmps deleted: %d", r.backups_deleted),
      string.format("space freed: %s", format_bytes(r.bytes_freed)),
      string.format("skipped (no companion raw): %d", r.skipped_no_raw),
      string.format("errors: %d", r.errors),
    }
    if r.last_error then
      table.insert(tip_lines, "last error:\n" .. wrap_text(r.last_error, 38))
    end

    set_status(
      string.format("%s · %s", state_word, t_full),
      line2,
      line3,
      table.concat(tip_lines, "\n"),
      toast,
      r.errors > 0
    )

  else
    local line2 = string.format(_("applied: %d · leaders: %d"), r.transferred, r.leaders_set)
    local line3 = string.format(_("groups: %d · errors: %d"), r.groups_checked, r.errors)

    local toast = string.format(
      _("%s: %s applied to dng"),
      state_word, plural(r.transferred, "history", "histories")
    )
    if r.grouped_pairs > 0 or r.leaders_set > 0 then
      toast = toast .. string.format(_(" (%d grouped, %d leaders)"), r.grouped_pairs, r.leaders_set)
    end

    local tip_lines = {
      string.format("to dng · %s (%s)", t_full, state_word),
      string.format("scope: %s (%d imgs / %d groups)", scope_lbl, r.scanned, r.groups_checked),
      string.format("match: %s", match_lbl),
      string.format("applied: %d / %d pairs", r.transferred, r.pairs_matched),
      string.format("newly grouped: %d", r.grouped_pairs),
      string.format("leaders promoted: %d", r.leaders_set),
      string.format("dng backups created: %d", r.backups_created),
      string.format("skipped (no pair): %d", r.skipped_no_pair),
      string.format("errors: %d", r.errors),
    }
    if r.last_error then
      table.insert(tip_lines, "last error:\n" .. wrap_text(r.last_error, 38))
    end

    set_status(
      string.format("%s · %s", state_word, t_full),
      line2,
      line3,
      table.concat(tip_lines, "\n"),
      toast,
      r.errors > 0
    )
  end
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- W I D G E T  C O N S T R U C T I O N
-- - - - - - - - - - - - - - - - - - - - - - - -

ghm.active_tab = load_initial_tab()
ghm.scope      = load_initial_scope()

local initial_match_mode       = load_initial_match_mode()
local initial_to_raw_del_dng   = pref_read_bool("to_raw_del_dng", false)
local initial_to_raw_del_bak   = pref_read_bool("to_raw_del_bak", false)
local initial_cleanup_del_dng  = pref_read_bool("cleanup_del_dng", true)
local initial_cleanup_del_bak  = pref_read_bool("cleanup_del_bak", false)
local initial_to_dng_leader    = pref_read_bool("to_dng_ensure_leader", true)
local initial_to_dng_backup    = pref_read_bool("to_dng_backup_xmp", false)

-- tab switcher row (reuses #dt_lua_tabs / #dt_lua_tab / #dt_lua_tab_active in user.css)
ghm.widgets.tab_to_raw = dt.new_widget("button"){
  label = _("to raw"),
  tooltip = _("transfer denoised leader history\nback to original raw file\n(backs up raw xmp to .backup)"),
  clicked_callback = function()
    switch_tab(TAB_TO_RAW)
  end
}

ghm.widgets.tab_cleanup = dt.new_widget("button"){
  label = _("cleanup"),
  tooltip = _("delete paired denoised dng + xmp\nfiles and/or raw .backup xmps"),
  clicked_callback = function()
    switch_tab(TAB_CLEANUP)
  end
}

ghm.widgets.tab_to_dng = dt.new_widget("button"){
  label = _("to dng"),
  tooltip = _("re-apply original raw history to\nregenerated denoised dng files\nafter neural restore"),
  clicked_callback = function()
    switch_tab(TAB_TO_DNG)
  end
}

ghm.widgets.tab_bar = dt.new_widget("box"){
  ghm.widgets.tab_to_raw,
  ghm.widgets.tab_cleanup,
  ghm.widgets.tab_to_dng,
}
ghm.widgets.tab_bar.name = "dt_lua_tabs"
ghm.widgets.tab_bar.orientation = "horizontal"
ghm.widgets.tab_bar.expand = true
ghm.widgets.tab_bar.fill = true
ghm.widgets.tab_bar.padding = 0

-- shared match filter combobox
ghm.widgets.match_mode = dt.new_widget("combobox"){
  label = _("match file"),
  tooltip = _("_raw-denoise: match only neural\nrestore *_raw-denoise.dng files.\nany dng: match any *.dng paired\nwith an original raw."),
  reset_callback = function(self)
    self.selected = DEFAULT_MATCH_MODE
    save_match_mode(DEFAULT_MATCH_MODE)
  end,
  "_raw-denoise", "any dng",
}
ghm.widgets.match_mode.selected = initial_match_mode
ghm.widgets.match_mode.changed_callback = function(self)
  if self.selected and self.selected >= 1 and self.selected <= #MATCH_MODES then
    save_match_mode(self.selected)
  end
end

-- tab 1 (to raw) options
ghm.widgets.to_raw_del_dng = dt.new_widget("check_button"){
  label = _("delete denoised files"),
  tooltip = _("after successful transfer, remove\ndenoised dng from catalog and\ndelete dng + xmp from disk"),
  value = initial_to_raw_del_dng,
  clicked_callback = function(self)
    pref_write_bool("to_raw_del_dng", self.value)
    update_execute_button()
  end,
  reset_callback = function(self)
    self.value = false
    pref_write_bool("to_raw_del_dng", false)
    update_execute_button()
  end
}

ghm.widgets.to_raw_del_bak = dt.new_widget("check_button"){
  label = _("delete .backup xmps"),
  tooltip = _("also delete original raw\n.xmp.backup files after transfer"),
  value = initial_to_raw_del_bak,
  clicked_callback = function(self)
    pref_write_bool("to_raw_del_bak", self.value)
    update_execute_button()
  end,
  reset_callback = function(self)
    self.value = false
    pref_write_bool("to_raw_del_bak", false)
    update_execute_button()
  end
}

-- tab 2 (cleanup) options
ghm.widgets.cleanup_del_dng = dt.new_widget("check_button"){
  label = _("delete denoised dng & xmp"),
  tooltip = _("remove matching denoised dngs\nfrom catalog and delete dng +\nxmp from disk (only when paired\nwith an original raw in group)"),
  value = initial_cleanup_del_dng,
  clicked_callback = function(self)
    pref_write_bool("cleanup_del_dng", self.value)
    update_execute_button()
  end,
  reset_callback = function(self)
    self.value = true
    pref_write_bool("cleanup_del_dng", true)
    update_execute_button()
  end
}

ghm.widgets.cleanup_del_bak = dt.new_widget("check_button"){
  label = _("delete .backup xmps"),
  tooltip = _("delete .xmp.backup files for\noriginal raw images in scope"),
  value = initial_cleanup_del_bak,
  clicked_callback = function(self)
    pref_write_bool("cleanup_del_bak", self.value)
    update_execute_button()
  end,
  reset_callback = function(self)
    self.value = false
    pref_write_bool("cleanup_del_bak", false)
    update_execute_button()
  end
}

-- tab 3 (to dng) options
ghm.widgets.to_dng_ensure_leader = dt.new_widget("check_button"){
  label = _("group & promote dng"),
  tooltip = _("group ungrouped denoised dng\nwith matching raw in same folder\nand ensure dng is group leader"),
  value = initial_to_dng_leader,
  clicked_callback = function(self)
    pref_write_bool("to_dng_ensure_leader", self.value)
  end,
  reset_callback = function(self)
    self.value = true
    pref_write_bool("to_dng_ensure_leader", true)
  end
}

ghm.widgets.to_dng_backup_xmp = dt.new_widget("check_button"){
  label = _("backup dng xmp"),
  tooltip = _("rename existing denoised dng\n.xmp to .xmp.backup before\napplying original raw history"),
  value = initial_to_dng_backup,
  clicked_callback = function(self)
    pref_write_bool("to_dng_backup_xmp", self.value)
  end,
  reset_callback = function(self)
    self.value = false
    pref_write_bool("to_dng_backup_xmp", false)
  end
}

-- scope radio toggle (collection vs selected)
ghm.widgets.radio_collection = dt.new_widget("check_button"){
  label = _("collection"),
  tooltip = _("apply to all images in the\nactive collection (filmroll)"),
  value = (ghm.scope == SCOPE_COLLECTION),
  clicked_callback = function(self)
    on_radio_clicked(SCOPE_COLLECTION, self)
  end,
  reset_callback = function()
    set_scope(DEFAULT_SCOPE)
  end
}

ghm.widgets.radio_selected = dt.new_widget("check_button"){
  label = _("selected"),
  tooltip = _("apply only to currently\nselected images"),
  value = (ghm.scope == SCOPE_SELECTED),
  clicked_callback = function(self)
    on_radio_clicked(SCOPE_SELECTED, self)
  end
}

ghm.widgets.scope_row = dt.new_widget("box"){
  ghm.widgets.radio_collection,
  ghm.widgets.radio_selected,
}
ghm.widgets.scope_row.orientation = "horizontal"
ghm.widgets.scope_row.expand = true
ghm.widgets.scope_row.fill = true
ghm.widgets.scope_row.padding = 0

-- primary execute button
ghm.widgets.execute_btn = dt.new_widget("button"){
  label = _("transfer to raw"),
  clicked_callback = function()
    execute_active_tab()
  end
}

-- succinct status section using native darktable section_label + labels
ghm.widgets.status_header = dt.new_widget("section_label"){
  label = _("status"),
}

ghm.widgets.status_state = dt.new_widget("label"){
  label = _("ready"),
  halign = "start",
  tooltip = _("last operation status.\nhover after running for details."),
  reset_callback = function()
    reset_status()
  end
}

ghm.widgets.status_line2 = dt.new_widget("label"){
  label = "",
  halign = "start",
  visible = false,
}

ghm.widgets.status_line3 = dt.new_widget("label"){
  label = "",
  halign = "start",
  visible = false,
}

-- root module widget (flat layout matching neural restore & group manager)
ghm.widgets.main_box = dt.new_widget("box"){
  orientation = "vertical",
  ghm.widgets.tab_bar,
  ghm.widgets.match_mode,
  ghm.widgets.to_raw_del_dng,
  ghm.widgets.to_raw_del_bak,
  ghm.widgets.cleanup_del_dng,
  ghm.widgets.cleanup_del_bak,
  ghm.widgets.to_dng_ensure_leader,
  ghm.widgets.to_dng_backup_xmp,
  ghm.widgets.scope_row,
  ghm.widgets.execute_btn,
  ghm.widgets.status_header,
  ghm.widgets.status_state,
  ghm.widgets.status_line2,
  ghm.widgets.status_line3,
}

apply_tab_state()

-- - - - - - - - - - - - - - - - - - - - - - - -
-- D A R K T A B L E  I N T E G R A T I O N
-- - - - - - - - - - - - - - - - - - - - - - - -

local function install_module()
  if not ghm.module_installed then
    dt.register_lib(
      MODULE,
      _("group history manager"),
      true,  -- expandable
      true,  -- resetable
      { [dt.gui.views.lighttable] = { "DT_UI_CONTAINER_PANEL_RIGHT_CENTER", 101 } },
      ghm.widgets.main_box,
      nil,
      nil
    )
    ghm.module_installed = true
    dt.print_log(MODULE .. ": module installed")
  end
end

local function destroy()
  if ghm.module_installed and dt.gui.libs[MODULE] then
    dt.gui.libs[MODULE].visible = false
  end
end

local function restart()
  if not ghm.module_installed and dt.gui.current_view().id == "lighttable" then
    install_module()
  end
  if ghm.module_installed and dt.gui.libs[MODULE] then
    dt.gui.libs[MODULE].visible = true
  end
end

if dt.gui.current_view().id == "lighttable" then
  install_module()
else
  if not ghm.event_registered then
    dt.register_event(
      MODULE, "view-changed",
      function(event, old_view, new_view)
        if new_view.id == "lighttable" then
          install_module()
        end
      end
    )
    ghm.event_registered = true
  end
end

script_data.destroy = destroy
script_data.restart = restart
script_data.show = restart

return script_data
