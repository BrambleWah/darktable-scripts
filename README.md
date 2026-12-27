# darktable-scripts

Custom Lua scripts for **darktable 5.8+** focused on lighttable group management and AI-denoised RAW + DNG workflows.

## Included Scripts

| Script | Lighttable Module / Feature | Summary | Documentation |
| :--- | :--- | :--- | :--- |
| [`group_history_manager.lua`](group_history_manager.lua) | **group history manager** | 3-tab module (`to raw`, `cleanup`, `to dng`) to transfer edits from `_raw-denoise`/DNG group leaders back to original RAWs (backing up `.xmp` → `.xmp.backup`), safely delete paired denoised DNG + XMP and `.backup` files to reclaim storage, and re-apply RAW histories onto regenerated `_raw-denoise` DNGs. | [Usage & Examples](docs/group_history_manager.md) |
| [`group_manager.lua`](group_manager.lua) | **group manager** | 3-tab module (`combined`, `auto group`, `leader`) combining capture-time-gap auto-grouping with group leader assignment (`jpg`, `raw`, `non-raw`, `dng`) for either the active collection or selected images. | [Usage & Examples](docs/group_manager.md) |
| [`group_leader_dng.lua`](group_leader_dng.lua) | **DNG group leader** | Automatically promotes DNG files as group leaders on import, with optional shortcuts for collections and selections. | [Usage & Examples](docs/group_leader_dng.md) |
| [`set_group_leader.lua`](set_group_leader.lua) | **change group leader** | Lightweight single-purpose panel to set the group leader (`jpg`, `raw`, `non-raw`, `dng`) on selected image groups. | [Usage & Examples](docs/set_group_leader.md) |

> **Tip:** `group_manager.lua` supersedes `set_group_leader.lua` and `contrib/AutoGrouper` for interactive use, while `group_leader_dng.lua` remains useful if you want automatic DNG leader promotion on import.

---

## Requirements

- **darktable 5.8.0+** (Lua API `7.0.0+`, bundled Lua 5.4)
- darktable's built-in **script manager** (`tools/script_manager`) and `lib/dtutils` (shipped with darktable's official `lua-scripts`)
- For `group_history_manager.lua`: darktable sidecar writing enabled (`write_sidecar_files = on import` or `after edit`) so `.xmp` sidecars stay synchronized

---

## Installation

### Option 1 — Install via darktable `script_manager` (Recommended)

1. Open darktable and switch to **lighttable** view.
2. In the bottom-left **scripts** (`script_manager`) module, open **install/update scripts** → **install additional scripts**.
3. Enter:
   - **URL**: `https://github.com/BrambleWah/darktable-scripts.git`
   - **category name**: `user`
4. Click **install**, then switch the category dropdown to **`user`** and toggle on the scripts you want.

### Option 2 — Manual Git Clone

Clone this repository directly into your darktable configuration directory's `lua/user` folder:

- **Windows (PowerShell)**:
  ```powershell
  git clone https://github.com/BrambleWah/darktable-scripts.git "$env:LOCALAPPDATA\darktable\lua\user"
  ```
- **Linux**:
  ```bash
  git clone https://github.com/BrambleWah/darktable-scripts.git ~/.config/darktable/lua/user
  ```
- **macOS**:
  ```bash
  git clone https://github.com/BrambleWah/darktable-scripts.git ~/.config/darktable/lua/user
  ```

Restart darktable, open **lighttable → scripts**, select the **`user`** category, and enable any scripts you want.

### Optional — Notebook-Style Tab Styling (`user.css`)

Because darktable's Lua API does not expose `GtkNotebook`, the tabbed scripts (`group_manager.lua` and `group_history_manager.lua`) use native horizontal `button` rows tagged with `#dt_lua_tabs`, `#dt_lua_tab`, and `#dt_lua_tab_active`. They work out of the box with default darktable styling; to make the tab strip look like darktable's native underline tabs across any theme, add the following snippet to your `user.css` (in **preferences → general → CSS**):

```css
/* Reusable Lua notebook-style tab strip */
#dt_lua_tabs {
    margin-bottom: 0.42em;
}

button#dt_lua_tab,
button#dt_lua_tab:hover,
button#dt_lua_tab:active,
button#dt_lua_tab_active,
button#dt_lua_tab_active:hover,
button#dt_lua_tab_active:active {
    background-color: transparent;
    background-image: none;
    border: none;
    border-radius: 0;
    box-shadow: none;
    padding: 0;
    margin: 0 0.25em;
    min-height: 0;
    min-width: 0;
}

button#dt_lua_tab label,
button#dt_lua_tab_active label {
    border-bottom: 0.1em solid transparent;
    color: shade(@field_selected_fg, 0.75);
    padding: 0.28em 0.07em;
}

button#dt_lua_tab:hover label {
    border-bottom-color: shade(@field_selected_fg, 0.7);
    color: shade(@field_selected_fg, 0.9);
}

button#dt_lua_tab_active label,
button#dt_lua_tab_active:hover label {
    border-bottom-color: @field_selected_fg;
    color: @field_selected_fg;
}
```

---

## Updating & Troubleshooting

- **Updating**: In `script_manager`, choose **install/update scripts → update scripts** and select `user`, or run `git pull` inside `lua/user/`.
- **Debugging**: Launch darktable with Lua debug logging enabled to see detailed operation logs:
  ```powershell
  # Windows
  & "C:\Program Files\darktable\bin\darktable.exe" -d lua
  ```
  ```bash
  # Linux / macOS
  darktable -d lua
  ```
- **Hover status tooltips**: Both `group_history_manager.lua` and `group_manager.lua` keep the in-panel status readout compact; hover your mouse over the **status** labels after any run to see the full breakdown of groups checked, skipped items, space freed, and any errors.

---

## License & Credits

All scripts in this repository are licensed under **GPL-3.0-or-later** (matching darktable and `darktable-org/lua-scripts`).

- `group_leader_dng.lua`: Copyright (C) Bill Ferguson (`wpferguson`)
- `set_group_leader.lua`: Copyright (C) Bill Ferguson & Angel Angelov (extended with `dng` mode)
- `group_manager.lua`: Inspired by `contrib/AutoGrouper` (Kevin Ertel, Bill Ferguson) and `change_group_leader` / `set_group_leader`
- `group_history_manager.lua`: Built for darktable 5.8+ `neural restore` RAW denoise workflows
