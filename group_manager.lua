--[[
  group_manager.lua - combined auto group & change group leader for darktable

  Combines the functionality of AutoGrouper (Kevin Ertel, Bill Ferguson) and
  change_group_leader / set_group_leader (Bill Ferguson, Angel Angelov) into a
  single tabbed lighttable module matching darktable's default module layout
  and styling (modeled after neural restore).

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
group manager
combined tabbed lighttable module for auto-grouping images by capture time gap
and setting group leaders by file type (jpg, raw, non-raw, dng).

designed to support independent execution of each step or a single-click
"combined" workflow (e.g., restoring raw + neural restore raw denoise dng
groups after a database error) using default darktable styling.

installation
* place in $CONFIGDIR/lua/user/group_manager.lua
* enable "group manager" under the "user" category in script_manager

usage
* switch tabs at the top of the "group manager" lighttable module:
  - combined:   auto-group and set group leaders in one click
  - auto group: auto-group images taken within the configured time gap [sec.]
  - leader:     change group leader to jpg, raw, non-raw, or dng
* choose collection (active filmroll) or selected via the scope toggle,
  then click the action button.
]]

local dt = require "darktable"
local du = require "lib/dtutils"

-- - - - - - - - - - - - - - - - - - - - - - - -
-- C O N S T A N T S
-- - - - - - - - - - - - - - - - - - - - - - - -

local MODULE = "group_manager"

local TAB_COMBINED = 1
local TAB_GROUP    = 2
local TAB_LEADER   = 3

local SCOPE_COLLECTION = "collection"
local SCOPE_SELECTED   = "selected"

local DEFAULT_GAP   = 1
local DEFAULT_MODE  = 4 -- "dng"
local DEFAULT_SCOPE = SCOPE_COLLECTION

local LEADER_MODES = { "jpg", "raw", "non-raw", "dng" }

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
  name = _("group manager"),
  purpose = _("combined auto group and change group leader with tabbed UI"),
  author = "User / Antigravity (based on AutoGrouper & change_group_leader)"
}

script_data.destroy = nil
script_data.destroy_method = "hide"
script_data.restart = nil
script_data.show = nil

-- - - - - - - - - - - - - - - - - - - - - - - -
-- N A M E S P A C E  &  S T A T E
-- - - - - - - - - - - - - - - - - - - - - - - -

local gm = {
  widgets = {},
  module_installed = false,
  event_registered = false,
  active_tab = TAB_COMBINED,
  scope = DEFAULT_SCOPE,
  running = false,
}

-- - - - - - - - - - - - - - - - - - - - - - - -
-- P R E F E R E N C E  &  F O R M A T  H E L P E R S
-- - - - - - - - - - - - - - - - - - - - - - - -

local function clamp_int(val, min_v, max_v, fallback)
  local n = tonumber(val)
  if not n then
    return fallback
  end
  n = math.floor(n + 0.5)
  if n < min_v then return min_v end
  if n > max_v then return max_v end
  return n
end

local function plural(n, singular_word, plural_word)
  return string.format("%d %s", n, n == 1 and singular_word or (plural_word or (singular_word .. "s")))
end

local function scope_label(scope)
  return (scope == SCOPE_SELECTED) and _("selected") or _("collection")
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

local function load_initial_gap()
  local initialized = dt.preferences.read(MODULE, "initialized", "bool")
  if initialized then
    local saved = dt.preferences.read(MODULE, "active_gap", "integer")
    return clamp_int(saved, 0, 86400, DEFAULT_GAP)
  end
  -- first run: inherit existing AutoGrouper gap if configured (> 0)
  local legacy_gap = dt.preferences.read("autogrouper", "active_gap", "integer")
  if legacy_gap and legacy_gap > 0 then
    return clamp_int(legacy_gap, 0, 86400, DEFAULT_GAP)
  end
  return DEFAULT_GAP
end

local function load_initial_mode()
  local saved = dt.preferences.read(MODULE, "leader_mode", "integer")
  if saved and saved >= 1 and saved <= #LEADER_MODES then
    return saved
  end
  return DEFAULT_MODE
end

local function load_initial_tab()
  local saved = dt.preferences.read(MODULE, "active_tab", "integer")
  if saved and saved >= TAB_COMBINED and saved <= TAB_LEADER then
    return saved
  end
  return TAB_COMBINED
end

local function load_initial_scope()
  local saved = dt.preferences.read(MODULE, "scope", "string")
  if saved == SCOPE_SELECTED or saved == SCOPE_COLLECTION then
    return saved
  end
  return DEFAULT_SCOPE
end

local function save_gap(gap)
  dt.preferences.write(MODULE, "active_gap", "integer", gap)
  dt.preferences.write(MODULE, "initialized", "bool", true)
end

local function save_mode(mode_idx)
  dt.preferences.write(MODULE, "leader_mode", "integer", mode_idx)
  dt.preferences.write(MODULE, "initialized", "bool", true)
end

local function save_tab(tab_idx)
  dt.preferences.write(MODULE, "active_tab", "integer", tab_idx)
end

local function save_scope(scope)
  dt.preferences.write(MODULE, "scope", "string", scope)
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- F E E D B A C K  H E L P E R S
-- - - - - - - - - - - - - - - - - - - - - - - -

local function current_time_full()
  return os.date("%H:%M:%S")
end

local function set_status(state_line, groups_line, checked_line, tooltip_text, toast_msg, is_error)
  local tip = tooltip_text or state_line or ""

  if gm.widgets.status_state then
    gm.widgets.status_state.label = state_line or ""
    gm.widgets.status_state.tooltip = tip
  end
  if gm.widgets.status_groups then
    local has_groups = (groups_line ~= nil and groups_line ~= "")
    gm.widgets.status_groups.visible = has_groups
    gm.widgets.status_groups.label = groups_line or ""
    gm.widgets.status_groups.tooltip = tip
  end
  if gm.widgets.status_checked then
    local has_checked = (checked_line ~= nil and checked_line ~= "")
    gm.widgets.status_checked.visible = has_checked
    gm.widgets.status_checked.label = checked_line or ""
    gm.widgets.status_checked.tooltip = tip
  end

  if toast_msg and toast_msg ~= "" then
    dt.print(toast_msg)
  end

  local log_parts = { state_line or "" }
  if groups_line and groups_line ~= "" then
    table.insert(log_parts, groups_line)
  end
  if checked_line and checked_line ~= "" then
    table.insert(log_parts, checked_line)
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
-- C O R E  H E L P E R S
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

local function parse_exif_datetime(exif_datetime)
  if not exif_datetime or exif_datetime == "" then
    return nil
  end
  local y, m, d, h, mi, se = string.match(
    exif_datetime,
    "^(%d%d%d%d):(%d%d):(%d%d)%s+(%d%d):(%d%d):(%d%d)"
  )
  if not y then
    return nil
  end
  local year = tonumber(y)
  local month = tonumber(m)
  local day = tonumber(d)
  if not year or year < 1970 or not month or month < 1 or month > 12 or not day or day < 1 or day > 31 then
    return nil
  end
  local ok, ts = pcall(os.time, {
    year = year,
    month = month,
    day = day,
    hour = tonumber(h) or 0,
    min = tonumber(mi) or 0,
    sec = tonumber(se) or 0,
  })
  if not ok or not ts then
    return nil
  end
  return ts
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- A U T O  G R O U P  L O G I C
-- - - - - - - - - - - - - - - - - - - - - - - -

local function run_auto_group(images, gap_sec, job, progress_start, progress_span)
  local stats = {
    scanned = #images,
    missing_exif = 0,
    clusters = 0,
    groups_updated = 0,
    groups_already_intact = 0,
    images_grouped = 0,
    singletons = 0,
  }

  local buckets = {}
  local timestamps = {}

  for _, img in ipairs(images) do
    local ts = parse_exif_datetime(img.exif_datetime_taken)
    if not ts then
      stats.missing_exif = stats.missing_exif + 1
    else
      if not buckets[ts] then
        buckets[ts] = {}
        table.insert(timestamps, ts)
      end
      table.insert(buckets[ts], img)
    end
  end

  if #timestamps == 0 then
    return stats
  end

  table.sort(timestamps)

  local clusters = {}
  local current_cluster = nil
  local prev_t = nil

  for _, t in ipairs(timestamps) do
    local imgs = buckets[t]
    table.sort(imgs, function(a, b) return a.id < b.id end)

    if not prev_t or (t - prev_t) > gap_sec then
      current_cluster = {}
      table.insert(clusters, current_cluster)
    end

    for _, img in ipairs(imgs) do
      table.insert(current_cluster, img)
    end
    prev_t = t
  end

  local total_clusters = #clusters
  for idx, cluster in ipairs(clusters) do
    if #cluster < 2 then
      stats.singletons = stats.singletons + 1
    else
      stats.clusters = stats.clusters + 1

      -- prefer an anchor belonging to the largest existing group (tie-break by lowest id)
      local anchor = cluster[1]
      local anchor_size = #anchor:get_group_members()
      for i = 2, #cluster do
        local candidate = cluster[i]
        local cand_size = #candidate:get_group_members()
        if cand_size > anchor_size or (cand_size == anchor_size and candidate.id < anchor.id) then
          anchor = candidate
          anchor_size = cand_size
        end
      end

      local target_group_id = anchor.group_leader.id
      local moved_in_cluster = 0
      local moved_ids = {}

      for _, img in ipairs(cluster) do
        if img.group_leader.id ~= target_group_id and not moved_ids[img.id] then
          local members = img:get_group_members()
          for _, m in ipairs(members) do
            if m.group_leader.id ~= target_group_id and not moved_ids[m.id] then
              m:group_with(anchor)
              moved_ids[m.id] = true
              moved_in_cluster = moved_in_cluster + 1
            end
          end
        end
      end

      if moved_in_cluster > 0 then
        stats.groups_updated = stats.groups_updated + 1
        stats.images_grouped = stats.images_grouped + moved_in_cluster
      else
        stats.groups_already_intact = stats.groups_already_intact + 1
      end
    end

    if job and job.valid and total_clusters > 0 and (idx % 25 == 0 or idx == total_clusters) then
      job.percent = progress_start + progress_span * (idx / total_clusters)
    end
  end

  return stats
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- C H A N G E  G R O U P  L E A D E R  L O G I C
-- - - - - - - - - - - - - - - - - - - - - - - -

local function is_dng_filename(filename)
  return string.match(string.lower(filename or ""), "%.dng$") ~= nil
end

local function is_jpg_filename(filename)
  return string.match(string.lower(filename or ""), "%.jpe?g$") ~= nil
end

local function pick_leader_for_group(members, mode)
  local best = nil
  local best_rank = 999

  for _, img in ipairs(members) do
    local rank = nil
    local is_orig = (img.duplicate_index == 0)

    if mode == "jpg" then
      if is_jpg_filename(img.filename) then
        rank = is_orig and 1 or 2
      end
    elseif mode == "dng" then
      if is_dng_filename(img.filename) then
        rank = is_orig and 1 or 2
      end
    elseif mode == "raw" then
      if img.is_raw then
        local dng = is_dng_filename(img.filename)
        if not dng and is_orig then
          rank = 1
        elseif not dng then
          rank = 2
        elseif is_orig then
          rank = 3
        else
          rank = 4
        end
      end
    elseif mode == "non-raw" then
      if img.is_ldr then
        rank = is_orig and 1 or 2
      end
    end

    if rank and (rank < best_rank or (rank == best_rank and best and img.id < best.id)) then
      best = img
      best_rank = rank
    end
  end

  return best
end

local function run_set_leader(images, mode, job, progress_start, progress_span)
  local stats = {
    scanned = #images,
    groups_checked = 0,
    leaders_changed = 0,
    already_leader = 0,
    no_match = 0,
    singletons = 0,
  }

  local seen_images = {}
  local total = #images

  for idx, img in ipairs(images) do
    if not seen_images[img.id] then
      local leader_id = img.group_leader.id
      local members = img:get_group_members()
      for _, m in ipairs(members) do
        seen_images[m.id] = true
      end
      if #members <= 1 then
        stats.singletons = stats.singletons + 1
      else
        stats.groups_checked = stats.groups_checked + 1
        local target = pick_leader_for_group(members, mode)
        if not target then
          stats.no_match = stats.no_match + 1
        elseif target.id == leader_id then
          stats.already_leader = stats.already_leader + 1
        else
          target:make_group_leader()
          stats.leaders_changed = stats.leaders_changed + 1
        end
      end
    end

    if job and job.valid and total > 0 and (idx % 25 == 0 or idx == total) then
      job.percent = progress_start + progress_span * (idx / total)
    end
  end

  return stats
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- U I  S T A T E  &  T A B / S C O P E  L O G I C
-- - - - - - - - - - - - - - - - - - - - - - - -

local function get_gap()
  local val = gm.widgets.gap and gm.widgets.gap.value or DEFAULT_GAP
  return clamp_int(val, 0, 86400, DEFAULT_GAP)
end

local function get_mode()
  local idx = gm.widgets.leader_mode and gm.widgets.leader_mode.selected or DEFAULT_MODE
  if not idx or idx < 1 or idx > #LEADER_MODES then
    idx = DEFAULT_MODE
  end
  return LEADER_MODES[idx], idx
end

local function update_execute_button()
  if not gm.widgets.execute_btn then
    return
  end
  local s_lbl = scope_label(gm.scope)
  if gm.active_tab == TAB_COMBINED then
    gm.widgets.execute_btn.label = _("group & set leader")
    gm.widgets.execute_btn.tooltip = string.format(
      _("auto-group %s images and\nset group leaders in one click"), s_lbl
    )
  elseif gm.active_tab == TAB_GROUP then
    gm.widgets.execute_btn.label = _("auto group")
    gm.widgets.execute_btn.tooltip = string.format(
      _("auto-group %s images\nby capture time gap"), s_lbl
    )
  else
    gm.widgets.execute_btn.label = _("set group leader")
    gm.widgets.execute_btn.tooltip = string.format(
      _("change group leader for\n%s image groups"), s_lbl
    )
  end
end

local function apply_tab_state()
  local tabs = {
    gm.widgets.tab_combined,
    gm.widgets.tab_group,
    gm.widgets.tab_leader,
  }
  -- use reusable theme-variable notebook-tab styling (#dt_lua_tab / #dt_lua_tab_active)
  for idx, btn in ipairs(tabs) do
    if btn then
      btn.name = (idx == gm.active_tab) and "dt_lua_tab_active" or "dt_lua_tab"
    end
  end

  if gm.widgets.gap then
    gm.widgets.gap.visible = (gm.active_tab == TAB_COMBINED or gm.active_tab == TAB_GROUP)
  end
  if gm.widgets.leader_mode then
    gm.widgets.leader_mode.visible = (gm.active_tab == TAB_COMBINED or gm.active_tab == TAB_LEADER)
  end

  update_execute_button()
end

local function switch_tab(new_tab)
  if new_tab < TAB_COMBINED or new_tab > TAB_LEADER then
    return
  end
  if gm.active_tab == TAB_COMBINED or gm.active_tab == TAB_GROUP then
    save_gap(get_gap())
  end
  gm.active_tab = new_tab
  apply_tab_state()
  save_tab(new_tab)
end

-- async-safe mutually exclusive radio toggle built on darktable check_button
local function set_scope(new_scope)
  if new_scope ~= SCOPE_COLLECTION and new_scope ~= SCOPE_SELECTED then
    new_scope = DEFAULT_SCOPE
  end
  gm.scope = new_scope
  save_scope(new_scope)

  local is_col = (new_scope == SCOPE_COLLECTION)
  if gm.widgets.radio_collection and gm.widgets.radio_collection.value ~= is_col then
    gm.widgets.radio_collection.value = is_col
  end
  if gm.widgets.radio_selected and gm.widgets.radio_selected.value ~= (not is_col) then
    gm.widgets.radio_selected.value = not is_col
  end
  update_execute_button()
end

local function on_radio_clicked(button_scope, widget)
  if widget.value then
    if gm.scope ~= button_scope then
      set_scope(button_scope)
    end
  else
    -- keep one scope option always active; ignore async uncheck from switching
    if gm.scope == button_scope then
      widget.value = true
    end
  end
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- A C T I O N  E X E C U T O R
-- - - - - - - - - - - - - - - - - - - - - - - -

local function execute_active_tab()
  if gm.running then
    dt.print(_("group manager is already running"))
    return
  end

  local op_type = (gm.active_tab == TAB_COMBINED) and "combined"
    or (gm.active_tab == TAB_GROUP) and "group"
    or "leader"

  local scope = gm.scope
  local scope_lbl = scope_label(scope)
  local gap = get_gap()
  local mode, mode_idx = get_mode()

  save_gap(gap)
  save_mode(mode_idx)
  save_scope(scope)

  local source = (scope == SCOPE_SELECTED) and dt.gui.selection() or dt.collection
  local images = snapshot_images(source)

  -- input validation
  local t_now = current_time_full()
  if op_type == "group" or op_type == "combined" then
    if #images < 2 then
      local reason = (scope == SCOPE_SELECTED)
        and _("select at least 2 images")
        or _("collection has fewer than 2 images")
      set_status(
        string.format(_("failed · %s"), t_now),
        _("new groups: 0"),
        string.format(_("checked: %d"), #images),
        string.format("failed · %s\n%s", t_now, wrap_text(reason, 36)),
        _("failed: ") .. reason,
        false
      )
      return
    end
  else
    if #images < 1 then
      local reason = (scope == SCOPE_SELECTED)
        and _("no images selected")
        or _("collection is empty")
      set_status(
        string.format(_("failed · %s"), t_now),
        _("new groups: 0"),
        _("checked: 0"),
        string.format("failed · %s\n%s", t_now, wrap_text(reason, 36)),
        _("failed: ") .. reason,
        false
      )
      return
    end
  end

  gm.running = true
  set_status(
    _("running..."),
    "",
    string.format(_("checked: %d"), #images),
    string.format(_("processing %s\n(%s)"), scope_lbl, plural(#images, "image")),
    nil,
    false
  )

  local job_title = (op_type == "combined") and _("grouping & setting leaders")
    or (op_type == "group") and _("auto grouping")
    or _("changing group leaders")

  local job = nil
  local job_ok, created_job = pcall(dt.gui.create_job, job_title, true)
  if job_ok then
    job = created_job
  end

  local ok, result_or_err = pcall(function()
    local g_stats = nil
    local l_stats = nil

    if op_type == "group" then
      g_stats = run_auto_group(images, gap, job, 0.0, 1.0)
      if g_stats.images_grouped > 0 then
        refresh_lighttable_grouping()
      end
    elseif op_type == "leader" then
      l_stats = run_set_leader(images, mode, job, 0.0, 1.0)
      if l_stats.leaders_changed > 0 then
        refresh_lighttable_grouping()
      end
    elseif op_type == "combined" then
      g_stats = run_auto_group(images, gap, job, 0.0, 0.5)
      l_stats = run_set_leader(images, mode, job, 0.5, 0.5)
      if g_stats.images_grouped > 0 or l_stats.leaders_changed > 0 then
        refresh_lighttable_grouping()
      end
    end

    return { group = g_stats, leader = l_stats }
  end)

  if job then
    pcall(function()
      if job.valid then
        job.valid = false
      end
    end)
  end
  gm.running = false

  local t_full = current_time_full()

  if not ok then
    local err_str = tostring(result_or_err)
    set_status(
      string.format(_("failed · %s"), t_full),
      _("new groups: 0"),
      string.format(_("checked: %d"), #images),
      string.format("failed · %s\nscope: %s\n%s", t_full, scope_lbl, wrap_text(err_str, 38)),
      _("failed — hover status for details"),
      true
    )
    return
  end

  local g = result_or_err.group
  local l = result_or_err.leader

  if op_type == "group" then
    local new_groups = g.groups_updated
    local checked = g.scanned
    local toast = string.format(
      _("success: %s (%d checked)"),
      plural(new_groups, "new group"), checked
    )
    local tooltip = string.format(
      "auto group · %s\nscope: %s (%d checked)\ngap: %ds\n"
      .. "new groups: %d (%d imgs)\nalready intact: %d\n"
      .. "singletons: %d\nmissing exif: %d",
      t_full, scope_lbl, checked, gap,
      new_groups, g.images_grouped, g.groups_already_intact,
      g.singletons, g.missing_exif
    )
    set_status(
      string.format(_("success · %s"), t_full),
      string.format(_("new groups: %d"), new_groups),
      string.format(_("checked: %d"), checked),
      tooltip,
      toast,
      false
    )

  elseif op_type == "leader" then
    local checked = l.scanned
    local toast = string.format(
      _("success: %s -> %s (%d checked)"),
      plural(l.leaders_changed, "leader"), mode, checked
    )
    local tooltip = string.format(
      "set group leader · %s\nscope: %s (%d checked)\ntarget: %s\n"
      .. "groups checked: %d\nleaders set: %d\n"
      .. "already %s: %d\nno match: %d",
      t_full, scope_lbl, checked, mode,
      l.groups_checked, l.leaders_changed,
      mode, l.already_leader, l.no_match
    )
    set_status(
      string.format(_("success · %s"), t_full),
      _("new groups: 0"),
      string.format(_("checked: %d"), checked),
      tooltip,
      toast,
      false
    )

  elseif op_type == "combined" then
    local new_groups = g.groups_updated
    local checked = g.scanned
    local toast = string.format(
      _("success: %s, %s -> %s"),
      plural(new_groups, "new group"),
      plural(l.leaders_changed, "leader"),
      mode
    )
    local tooltip = string.format(
      "combined · %s\nscope: %s (%d checked)\ngap: %ds · leader: %s\n"
      .. "new groups: %d (%d imgs)\nalready intact: %d\n"
      .. "leaders set: %d\nalready %s: %d\nno match: %d\nmissing exif: %d",
      t_full, scope_lbl, checked, gap, mode,
      new_groups, g.images_grouped, g.groups_already_intact,
      l.leaders_changed, mode, l.already_leader,
      l.no_match, g.missing_exif
    )
    set_status(
      string.format(_("success · %s"), t_full),
      string.format(_("new groups: %d"), new_groups),
      string.format(_("checked: %d"), checked),
      tooltip,
      toast,
      false
    )
  end
end

-- - - - - - - - - - - - - - - - - - - - - - - -
-- W I D G E T  C O N S T R U C T I O N
-- - - - - - - - - - - - - - - - - - - - - - - -

local initial_gap  = load_initial_gap()
local initial_mode = load_initial_mode()
gm.active_tab      = load_initial_tab()
gm.scope           = load_initial_scope()

-- tab switcher row (flat darktable layout matching neural restore)
gm.widgets.tab_combined = dt.new_widget("button"){
  label = _("combined"),
  tooltip = _("run auto group and set group leader\nin one click"),
  clicked_callback = function()
    switch_tab(TAB_COMBINED)
  end
}

gm.widgets.tab_group = dt.new_widget("button"){
  label = _("auto group"),
  tooltip = _("auto-group images by\ncapture time gap"),
  clicked_callback = function()
    switch_tab(TAB_GROUP)
  end
}

gm.widgets.tab_leader = dt.new_widget("button"){
  label = _("leader"),
  tooltip = _("change group leader\nby file type"),
  clicked_callback = function()
    switch_tab(TAB_LEADER)
  end
}

gm.widgets.tab_bar = dt.new_widget("box"){
  gm.widgets.tab_combined,
  gm.widgets.tab_group,
  gm.widgets.tab_leader,
}
gm.widgets.tab_bar.name = "dt_lua_tabs"
gm.widgets.tab_bar.orientation = "horizontal"
gm.widgets.tab_bar.expand = true
gm.widgets.tab_bar.fill = true
gm.widgets.tab_bar.padding = 0

-- tab-specific bauhaus controls (shown/hidden per active tab)
gm.widgets.gap = dt.new_widget("slider"){
  label = _("group gap [sec.]"),
  tooltip = _("maximum capture time gap (sec.)\nto group consecutive images"),
  soft_min = 0,
  soft_max = 60,
  hard_min = 0,
  hard_max = 86400,
  step = 1,
  digits = 0,
  value = initial_gap,
  reset_callback = function(self)
    self.value = DEFAULT_GAP
    save_gap(DEFAULT_GAP)
  end
}

gm.widgets.leader_mode = dt.new_widget("combobox"){
  label = _("group leader"),
  tooltip = _("file type to promote\nas group leader"),
  reset_callback = function(self)
    self.selected = DEFAULT_MODE
    save_mode(DEFAULT_MODE)
  end,
  "jpg", "raw", "non-raw", "dng",
}
gm.widgets.leader_mode.selected = initial_mode
gm.widgets.leader_mode.changed_callback = function(self)
  if self.selected and self.selected >= 1 and self.selected <= #LEADER_MODES then
    save_mode(self.selected)
  end
end

-- scope radio toggle (collection vs selected) using default darktable check_button styling
gm.widgets.radio_collection = dt.new_widget("check_button"){
  label = _("collection"),
  tooltip = _("apply to all images in the\nactive collection (filmroll)"),
  value = (gm.scope == SCOPE_COLLECTION),
  clicked_callback = function(self)
    on_radio_clicked(SCOPE_COLLECTION, self)
  end,
  reset_callback = function()
    set_scope(DEFAULT_SCOPE)
  end
}

gm.widgets.radio_selected = dt.new_widget("check_button"){
  label = _("selected"),
  tooltip = _("apply only to currently\nselected images"),
  value = (gm.scope == SCOPE_SELECTED),
  clicked_callback = function(self)
    on_radio_clicked(SCOPE_SELECTED, self)
  end
}

gm.widgets.scope_row = dt.new_widget("box"){
  gm.widgets.radio_collection,
  gm.widgets.radio_selected,
}
gm.widgets.scope_row.orientation = "horizontal"
gm.widgets.scope_row.expand = true
gm.widgets.scope_row.fill = true
gm.widgets.scope_row.padding = 0

-- primary execute button (default darktable button styling)
gm.widgets.execute_btn = dt.new_widget("button"){
  label = _("group & set leader"),
  clicked_callback = function()
    execute_active_tab()
  end
}

-- succinct status section using native darktable section_label + labels
gm.widgets.status_header = dt.new_widget("section_label"){
  label = _("status"),
}

gm.widgets.status_state = dt.new_widget("label"){
  label = _("ready"),
  halign = "start",
  tooltip = _("last operation status.\nhover after running for details."),
  reset_callback = function()
    reset_status()
  end
}

gm.widgets.status_groups = dt.new_widget("label"){
  label = "",
  halign = "start",
  visible = false,
}

gm.widgets.status_checked = dt.new_widget("label"){
  label = "",
  halign = "start",
  visible = false,
}

-- root module widget (flat layout matching neural restore)
gm.widgets.main_box = dt.new_widget("box"){
  orientation = "vertical",
  gm.widgets.tab_bar,
  gm.widgets.gap,
  gm.widgets.leader_mode,
  gm.widgets.scope_row,
  gm.widgets.execute_btn,
  gm.widgets.status_header,
  gm.widgets.status_state,
  gm.widgets.status_groups,
  gm.widgets.status_checked,
}

apply_tab_state()

-- - - - - - - - - - - - - - - - - - - - - - - -
-- D A R K T A B L E  I N T E G R A T I O N
-- - - - - - - - - - - - - - - - - - - - - - - -

local function install_module()
  if not gm.module_installed then
    dt.register_lib(
      MODULE,
      _("group manager"),
      true,  -- expandable
      true,  -- resetable
      { [dt.gui.views.lighttable] = { "DT_UI_CONTAINER_PANEL_RIGHT_CENTER", 100 } },
      gm.widgets.main_box,
      nil,
      nil
    )
    gm.module_installed = true
    dt.print_log(MODULE .. ": module installed")
  end
end

local function destroy()
  if gm.module_installed and dt.gui.libs[MODULE] then
    dt.gui.libs[MODULE].visible = false
  end
end

local function restart()
  if not gm.module_installed and dt.gui.current_view().id == "lighttable" then
    install_module()
  end
  if gm.module_installed and dt.gui.libs[MODULE] then
    dt.gui.libs[MODULE].visible = true
  end
end

if dt.gui.current_view().id == "lighttable" then
  install_module()
else
  if not gm.event_registered then
    dt.register_event(
      MODULE, "view-changed",
      function(event, old_view, new_view)
        if new_view.id == "lighttable" then
          install_module()
        end
      end
    )
    gm.event_registered = true
  end
end

script_data.destroy = destroy
script_data.restart = restart
script_data.show = restart

return script_data
