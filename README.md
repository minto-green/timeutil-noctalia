# Timeutil (`sphyr/timeutil` for Noctalia)

Wayland `/dev/uinput` autoclicker and multi-mode time utility plugin for **Noctalia** (`plugin_api = 60`), featuring Countdown, Remind Every, Alarms, and Stopwatch modes.

## Features

- **Native `/dev/uinput` + `timerfd` Autoclicker (`src/clicker.c`):** Sub-millisecond timing via `autoclicker-helper --serve <sock>` / `--send <sock>` over `$XDG_RUNTIME_DIR/sphyr-timeutil.sock`, auto-compiled into `pluginDataDir()` on first run when `gcc` is installed.
- **Session-Lock Guard:** Connects to Noctalia `[hooks]` (`session_locked` / `session_unlocked`) to automatically stop clicking and block synthetic input while locked.
- **Multi-Mode Utilities:** Countdown, Remind Every, daily/once Alarms, and Stopwatch, plus in-panel `◀` / `▶` bar reorder buttons via `move-bar-widget.py`.

## Dependencies

- `gcc` (auto-compiles `src/clicker.c` on first run via `src/build.sh`)
- `/dev/uinput` write access (for example via the `input` group / udev rule)
- `python3` (only needed for the optional `◀` / `▶` bar reorder buttons via `scripts/move-bar-widget.py`)

## Installation

1. Copy (or symlink) the plugin into Noctalia's local plugins directory:
   ```bash
   mkdir -p ~/.config/noctalia/local-plugins ~/.config/noctalia/scripts
   cp -r . ~/.config/noctalia/local-plugins/timeutil
   cp scripts/move-bar-widget.py ~/.config/noctalia/scripts/
   ```
2. Add the local plugin source, bar widget, and lock hooks to `~/.config/noctalia/config.toml`:
   ```toml
   [bar.default]
   center = [ "sphyr/timeutil:widget", "clock", "cpu", "ram" ]

   [plugins]
   enabled = [ "sphyr/timeutil" ]

       [[plugins.source]]
       enabled = true
       kind = "path"
       location = "/home/<user>/.config/noctalia/local-plugins"
       name = "local"

   [hooks]
   session_locked = "noctalia msg plugin sphyr/timeutil:service all session_locked"
   session_unlocked = "noctalia msg plugin sphyr/timeutil:service all session_unlocked"
   ```
3. Optional compositor toggle keybind (Niri example):
   ```kdl
   Mod+F8 { spawn "noctalia" "msg" "plugin" "sphyr/timeutil:service" "all" "toggle_clicker"; }
   ```
4. Enable the plugin via `noctalia msg plugins enable sphyr/timeutil`.

## Bar Interactions

- **Left-click:** Open/close panel
- **Right-click:** Toggle autoclicker
- **Middle-click:** Stop all active clicker/chime actions

## License

MIT — see [LICENSE](LICENSE).
