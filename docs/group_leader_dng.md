# `group_leader_dng.lua` — DNG group leader

Automatically makes DNG files the group leader when paired RAW + DNG images are imported into darktable, and registers two lighttable shortcuts to promote DNG leaders on existing collections or selections.

- **Script file**: [`group_leader_dng.lua`](../group_leader_dng.lua)
- **UI**: Preferences option + keyboard shortcuts (no sidebar panel)
- **Minimum API version**: `7.0.0`

---

## Configuration & Shortcuts

### Preference
Found in **preferences → lua options**:
- **`make dng group leader on import`** *(default: enabled)*: When enabled, listens to `post-import-image` and `post-import-film` events. Any `.dng` imported into a multi-image group is automatically promoted to group leader, and lighttable grouping is refreshed.

### Keyboard Shortcuts
Assign keys under **preferences → shortcuts → lua → `group_leader_dng`**:
- **`make dng group leader for collection`**: Promotes `.dng` images to group leader across all multi-image groups in the current collection.
- **`make dng group leader for selection`**: Promotes `.dng` images to group leader across the currently selected image groups.

---

## Example Use-Cases

### Use-Case 1: Automatic DNG Promotion When Importing Externally Denoised Folders
You pre-process a folder with an external denoiser (such as DxO PureRAW or Lightroom Enhance NR) that writes `*.dng` alongside `*.ARW` before importing into darktable:
1. Enable **`DNG group leader`** in `script_manager` and keep **`make dng group leader on import`** checked in preferences.
2. Import the folder into darktable (with darktable's automatic grouping enabled).
3. Every RAW + DNG group automatically shows the denoised `.dng` as its group leader as soon as import completes.

### Use-Case 2: Keyboard-Driven Leader Fix Without Opening a Sidebar Panel
If you prefer a minimal sidebar without `group_manager.lua` open:
1. Bind a shortcut (e.g., `Ctrl+Alt+D`) to **`make dng group leader for collection`**.
2. Press the shortcut in any filmroll to immediately promote all grouped `.dng` files to leader.
