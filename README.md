# darktable-scripts

Custom Lua scripts for darktable 5.8+ (lighttable workflow & group management).

## Scripts

| Script | Lighttable Module / Feature | Purpose |
| :--- | :--- | :--- |
| `group_history_manager.lua` | **group history manager** | 3-tab lighttable module (`to raw`, `cleanup`, `to dng`) to transfer edit histories between denoised `_raw-denoise` / DNG group leaders and original RAW files (backing up existing `.xmp` sidecars to `.xmp.backup`), safely clean up paired denoised DNG + XMP and `.backup` files, and re-apply original RAW histories onto regenerated `_raw-denoise` DNGs. |
| `group_manager.lua` | **group manager** | 3-tab lighttable module (`combined`, `auto group`, `leader`) combining capture-time-gap auto-grouping and group leader assignment (`jpg`, `raw`, `non-raw`, `dng`) across the active collection or selection. |
| `group_leader_dng.lua` | **DNG group leader** | Automatically promotes DNG files as group leader on import, plus collection/selection shortcuts. |
| `set_group_leader.lua` | **change group leader** | Sets the group leader for selected image groups (`jpg`, `raw`, `non-raw`, `dng`). |

## Installation

### Option 1 — Manual (`user` folder)
Clone or copy this repository into `$CONFIGDIR/lua/user/` (on Windows: `%LOCALAPPDATA%\darktable\lua\user`), then enable desired scripts under the **`user`** category in darktable's **script manager**.

### Option 2 — darktable `script_manager`
In lighttable → **scripts** → **install/update scripts** → **install additional scripts**:
- **URL**: `https://github.com/BrambleWah/darktable-scripts.git`
- **category name**: `user`

## Notes

- Built and tested against **darktable 5.8.0** (Lua API `7.0.0+`, Lua 5.4).
- Tabbed modules (`group_manager.lua`, `group_history_manager.lua`) use default darktable widgets and optionally pair with reusable `#dt_lua_tabs` / `#dt_lua_tab` / `#dt_lua_tab_active` CSS rules in `user.css`.
- Licensed under GPL-3.0-or-later (matching darktable and darktable lua-scripts).
