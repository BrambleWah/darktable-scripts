# `group_history_manager.lua` — group history manager

A 3-tab lighttable module designed to help reclaim disk and cloud storage from AI-denoised DNG files (such as darktable 5.8's `neural restore` `*_raw-denoise.dng` or external denoiser DNGs) while preserving all darkroom edits, ratings, color labels, and tags on the original RAW files — and later re-applying those edits back onto regenerated denoised DNGs.

- **Script file**: [`group_history_manager.lua`](../group_history_manager.lua)
- **Lighttable panel**: Right sidebar (`group history manager`)
- **Minimum API version**: `7.0.0` (tested on darktable `5.8.0`)

---

## Interface Overview

### Shared Controls (all tabs)
- **`match file`**:
  - `_raw-denoise` *(default)* — Matches only darktable `neural restore` output files (`*_raw-denoise.dng` / `*_raw-denoise_01.dng`).
  - `any dng` — Matches any `*.dng` file that is grouped with an original non-DNG RAW (e.g., Lightroom `*-Enhanced-NR.dng`, DxO PureRAW DNGs, or `_raw-denoise.dng`).
- **Scope (`collection` / `selected`)**:
  - `collection` — Processes every image group in the active lighttable collection (filmroll / filter).
  - `selected` — Processes only the currently selected image(s) (works even when groups are collapsed in lighttable).
- **`status`**: Shows the last run outcome, key counts, and space freed. Hover over the status lines for the full multi-line breakdown.
- **Module reset button**: Restores all controls and checkboxes to their safe defaults.

### Tabs

#### 1. `to raw` — Offload / Archive Edits from Denoised Leader to Original RAW
For every group in scope where a matching denoised DNG is the **group leader** and an original non-DNG RAW exists in the group:
1. Renames the original RAW's existing `.xmp` sidecar to `<filename>.xmp.backup` (if a `.backup` already exists from an earlier run, the original `.backup` is preserved and never clobbered).
2. Replaces the original RAW's history stack, masks, module order, rating, color labels, tags, and metadata with those from the denoised leader.
3. Syncs the updated `.xmp` sidecar for the original RAW.

Optional checkboxes on `to raw` (both **OFF** by default so the default action is non-destructive):
- **`delete denoised files`**: After a group's history transfer succeeds, promotes the original RAW to group leader, removes the denoised DNG from the darktable catalog, and deletes the `.dng` + `.dng.xmp` files from disk. If a group's transfer fails, its DNG is **never** deleted.
- **`delete .backup xmps`**: Removes the `.xmp.backup` files for transferred original RAWs.

#### 2. `cleanup` — Standalone File & Backup Cleanup
Run deletion steps independently after inspecting your transferred RAWs:
- **`delete denoised dng & xmp`** *(default ON)*: Removes matching denoised DNGs from the darktable database and deletes both the physical `.dng` files and their `.xmp` sidecars from disk.
- **`delete .backup xmps`** *(default OFF)*: Deletes `<original_raw>.xmp.backup` files for original RAW images in scope.

#### 3. `to dng` — Re-apply Original RAW History to Regenerated Denoised DNGs
Use this after running darktable's **`neural restore` → `raw denoise`** on previously archived RAWs:
- **`group & promote dng`** *(default ON)*: If a matching denoised DNG is ungrouped, pairs it with its matching original RAW in the same folder by base filename stem, and ensures the denoised DNG is set as the group leader.
- **`backup dng xmp`** *(default OFF)*: Optionally renames the denoised DNG's existing `.xmp` to `.xmp.backup` before applying the original RAW's history.

---

## Safety & XMP Sanitization Details

- **Standalone DNGs are never touched**: Native camera/phone DNGs (e.g., `IMG_0032.dng` with no companion non-DNG RAW in the group) are always skipped in every tab, including `any dng` mode.
- **Hardware-specific modules preserved**:
  - `rawprepare` parameters from the target image's existing XMP are preserved when the source has a single `rawprepare` entry, avoiding sensor black/white/crop mismatches between CFA RAWs and LinearRaw DNGs.
  - `colorin` keeps the target's native auto-default input matrix (`embedded matrix` for DNG vs `standard matrix` for camera RAW), while transferring custom user ICC profiles verbatim.
- **No leaked AI/format flags**:
  - Strips `darktable:neural_restore` when transferring DNG → RAW (preventing original RAWs from being marked `DT_IMAGE_AI_DENOISED`), and preserves it when transferring RAW → DNG.
  - Rewrites `darktable|format|<ext>` auto-tags to match the target file extension and strips stale history hashes so darktable recomputes exact hashes on load.
- **Cloud-sync lock resilience**: Includes short retries on `os.rename` / `os.remove` (helpful for Google Drive / OneDrive synced folders) and rolls back the `.backup` rename if `apply_sidecar` fails.

---

## Example Use-Cases

### Use-Case 1: Safely Reclaim Disk Space After Finishing an Event Shoot (Two-Step)
You edited 200 photos on `_raw-denoise.dng` leaders (~65 MB each = ~13 GB) paired with Sony `.ARW` originals (~37 MB each) and want to free ~13 GB without losing any edits:
1. Open the event filmroll in lighttable.
2. In **group history manager → `to raw`**:
   - Set `match file` = `_raw-denoise`.
   - Leave `delete denoised files` and `delete .backup xmps` **unchecked**.
   - Set scope = `collection` and click **`transfer to raw`**.
3. Expand a few groups or open a couple of `.ARW` files in darkroom to verify that all edits, crops, masks, ratings, and tags match the denoised leaders.
4. Switch to the **`cleanup`** tab:
   - Check **`delete denoised dng & xmp`** (and optionally **`delete .backup xmps`** once satisfied).
   - Click **`delete denoised files`** (or **`delete dngs & backups`**).
   - Hover over **status** to confirm total space freed (e.g., `space freed: 12.84 gb`).

### Use-Case 2: One-Click Offload for Selected Groups
You only want to archive 10 selected photo groups in a single click:
1. Select the 10 groups in lighttable (collapsed or expanded).
2. In **`to raw`**, check **`delete denoised files`** (and optionally **`delete .backup xmps`**).
3. Switch scope to **`selected`** and click **`transfer & delete dngs`**.

### Use-Case 3: Offload External AI Denoiser DNGs (Lightroom / DxO PureRAW)
Your filmroll contains both `ABJ09985-Enhanced-NR.dng` (grouped with `ABJ09985.ARW`) and standalone phone DNGs like `IMG_0032.dng`:
1. Set `match file` = **`any dng`**.
2. Run **`to raw`** then **`cleanup`**.
3. `ABJ09985-Enhanced-NR.dng` transfers its edits to `ABJ09985.ARW` and is cleaned up; `IMG_0032.dng` is automatically skipped because it has no companion non-DNG RAW.

### Use-Case 4: Re-Denoise Archived Photos Later & Restore All Edits
Months later, you need high-ISO print exports of 15 archived `.ARW` photos whose `_raw-denoise.dng` files were previously deleted:
1. Select those 15 `.ARW` images in lighttable and run darktable's **`neural restore` → `raw denoise`**.
   - darktable generates new `*_raw-denoise.dng` files, groups them with each `.ARW`, and promotes the DNGs as group leaders — but with fresh default history stacks.
2. Open **group history manager → `to dng`**:
   - Set `match file` = `_raw-denoise`, keep **`group & promote dng`** checked, and choose **`selected`** (or **`collection`**).
   - Click **`apply raw history to dng`**.
3. Every regenerated `_raw-denoise.dng` immediately receives the full edit history, masks, ratings, and tags from its original `.ARW` while keeping its native DNG input profile and leader status.
