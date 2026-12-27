# `group_manager.lua` — group manager

A 3-tab lighttable module combining capture-time-gap **auto-grouping** and **group leader assignment** into a single flat UI modeled after darktable's built-in modules.

- **Script file**: [`group_manager.lua`](../group_manager.lua)
- **Lighttable panel**: Right sidebar (`group manager`)
- **Minimum API version**: `7.0.0` (tested on darktable `5.8.0`)

---

## Interface Overview

### Tabs
1. **`combined`**: Runs **auto group** first, then **set group leader** in one click.
2. **`auto group`**: Groups consecutive images whose EXIF `DateTimeOriginal` timestamps fall within the configured time gap.
3. **`leader`**: Sets the group leader across existing multi-image groups by file type.

### Controls
- **`group gap [sec.]`** *(visible on `combined` and `auto group`)*: Maximum capture time gap in seconds between consecutive images to place them in the same group (`0`–`86400`, soft slider `0`–`60`, default `1`). Use `0` to group only files sharing the exact same capture second (ideal for RAW + JPG or RAW + denoised DNG pairs).
- **`group leader`** *(visible on `combined` and `leader`)*: Target file type to promote as group leader:
  - `jpg` — Prefers `*.jpg` / `*.jpeg` (`duplicate_index == 0` first).
  - `raw` — Prefers non-DNG RAW files (`duplicate_index == 0` first), falling back to DNG only if no non-DNG RAW is present.
  - `non-raw` — Prefers LDR non-RAW files (`img.is_ldr`, `duplicate_index == 0` first).
  - `dng` *(default)* — Prefers `*.dng` (`duplicate_index == 0` first).
- **Scope (`collection` / `selected`)**: Run against the entire active collection (filmroll) or only the current selection.
- **`status`**: Compact summary showing last run time, new groups created, and image count checked. Hover over the status lines for full per-run metrics (`already intact`, `leaders set`, `no match`, `missing exif`).
- **Module reset button**: Resets gap, leader mode, scope, and status to defaults.

---

## Grouping & Tie-Breaking Behavior

- **Non-destructive group merging**: When merging images into a time cluster, `group manager` anchors to the largest existing group in that cluster (tie-breaking by lowest image ID) so existing group memberships stay intact.
- **Original before virtual copies**: When selecting a leader, original files (`duplicate_index == 0`) always outrank virtual copies (`duplicate_index > 0`).
- **Automatic lighttable refresh**: If grouping view is active in lighttable and any groups or leaders changed, the module toggles lighttable grouping briefly so updated leaders render immediately.

---

## Example Use-Cases

### Use-Case 1: Rebuild RAW + Denoised DNG Groups After a Database Reset or Re-Import
After re-importing a folder containing both `*.ARW` and `*_raw-denoise.dng` files (where grouping metadata was lost):
1. Open the filmroll in lighttable.
2. In **group manager → `combined`**:
   - Set `group gap [sec.]` = **`0`** (paired RAW and denoised DNG share identical EXIF timestamps).
   - Set `group leader` = **`dng`**.
   - Set scope = **`collection`**.
3. Click **`group & set leader`**. All RAW + DNG pairs are grouped and every denoised DNG is promoted to group leader in one click.

### Use-Case 2: Group Exposure Brackets or Rapid Bursts
You shot 3-frame HDR exposure brackets ~1–2 seconds apart:
1. Select the bracketed sequence (or open its collection).
2. Switch to the **`auto group`** tab, set `group gap [sec.]` = **`2`**, choose **`selected`**, and click **`auto group`**.

### Use-Case 3: Switch All Group Leaders to Original RAW or JPG for Review
You want to inspect or cull using the camera JPGs (or original RAWs) across an event folder without ungrouping:
1. Switch to the **`leader`** tab.
2. Set `group leader` = **`jpg`** (or **`raw`**) and scope = **`collection`**.
3. Click **`set group leader`**. Switch back to **`dng`** whenever you're ready to resume editing denoised leaders.
