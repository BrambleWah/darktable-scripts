# `set_group_leader.lua` — change group leader

A lightweight lighttable sidebar module that changes the group leader of selected image groups to a chosen file type (`jpg`, `raw`, `non-raw`, or `dng`).

- **Script file**: [`set_group_leader.lua`](../set_group_leader.lua)
- **Lighttable panel**: Right sidebar (`change group leader`)
- **Minimum API version**: `3.0.0`

> **Note:** If you also want auto-grouping, collection-wide scope, progress reporting, and status readouts, use [`group_manager.lua`](group_manager.md) instead.

---

## Interface & Controls

- **`select new group leader`**: Dropdown with four options:
  - `jpg` — Matches filenames ending in `jpg`.
  - `raw` — Matches original RAW images (`img.is_raw` and `duplicate_index == 0`).
  - `non-raw` — Matches LDR non-RAW images (`img.is_ldr`).
  - `dng` — Matches filenames ending in `dng`.
- **`execute`**: Scans each image in `dt.gui.action_images` (selected images, or the hovered image if none are selected) and promotes the first matching member in each group to group leader.

---

## Example Use-Cases

### Use-Case 1: Quickly Switch a Few Hand-Picked RAW + JPG Groups
You have a handful of RAW + JPG groups selected in lighttable and want to make the original RAW the visible leader:
1. Select the target groups in lighttable.
2. In **change group leader**, choose **`raw`** and click **`execute`**.

### Use-Case 2: Promote DNGs on Selected Groups Only
You want a minimal panel that only acts on your current selection without touching the rest of the filmroll:
1. Select the desired RAW + DNG groups.
2. Choose **`dng`** and click **`execute`**.
