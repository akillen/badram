# keyd — Mac-like Key Mappings

Source config: https://gist.github.com/bernhardfritz/f250ceaec666a974341b422debb6ae1a
Tracked copy: [`default.conf`](default.conf) → live at `/etc/keyd/default.conf`.

## Install / Apply
```bash
sudo apt install keyd
sudo cp keyfix/default.conf /etc/keyd/default.conf
sudo systemctl enable --now keyd
sudo keyd.rvaiya reload        # after any config edit
```

## Gotchas
* **Binary is `keyd.rvaiya`, not `keyd`.** Ubuntu's package (2.5.0-5) renames it to avoid a name conflict, so `sudo keyd reload` gives "command not found". Use `sudo keyd.rvaiya reload|monitor` (or `systemctl restart keyd`). A shell alias does not carry through `sudo`.
* `[ids] *` matches all keyboards (fine for the T2 internal keyboard). Use `sudo keyd.rvaiya monitor` to find a specific device ID if needed.
* The config swaps Ctrl and Meta (Super): the Cmd key (Super) acts as Ctrl, Ctrl acts as Super.
* **`keyd virtual keyboard` breaks touchpad Disable-While-Typing (DWT).** `libinput` treats `keyd`'s uinput device (`keyd virtual keyboard`) as an external USB keyboard, which silently disables DWT unless `AttrKeyboardIntegration=internal` is installed via [`../touchpadfix/local-overrides.quirks`](../touchpadfix/local-overrides.quirks) (`sudo ./fix-t2-touchpad.sh`).

## Mappings (Cmd = physical key next to space)
| Combo | Result |
|---|---|
| Cmd+Left / Right | Home / End |
| Cmd+Up / Down | Start / end of file (Ctrl+Home/End) |
| Cmd+Tab | Switch applications (GNOME) |
| Cmd+` | Cycle windows within app (Alt+F6) |
| Cmd+Tab, then hold Cmd, press ` | Previous application |
| Cmd+Shift+[ / ] | Previous / next tab (Ctrl+Shift+Tab / Ctrl+Tab) |
| Option+Left / Right | Word left / right (Ctrl+Left/Right) |
| Physical Ctrl + K/A/E/U/W/C/D/R/L/B/F/N/P | Real Ctrl+key (macOS-style emacs/readline/TUI keys) via `[meta]` section |

## Ctrl Passthrough (added 2026-12-11)
The Ctrl/Cmd swap moves every Ctrl-based binding to the Cmd key, unlike macOS where Ctrl keeps emacs/terminal bindings (e.g. Ctrl+K in agent UIs). Physical Ctrl maps to the `meta` layer, so a `[meta]` section in `default.conf` re-emits real Ctrl+key for a chosen set of keys. Add more keys there as needed (`x = C-x`). Verified working by user. Tradeoff: those keys can no longer be used as Super+key GNOME shortcuts.

## Test Checklist
1. Cmd+C / V / X / A / Z / S in a text editor and browser.
2. Cmd+T / W / L in a browser; Cmd+Shift+[ / ] switches tabs.
3. Cmd+Left/Right/Up/Down in a text field and a terminal-free editor.
4. Option+Left/Right word jumps.
5. Cmd+Tab (hold Cmd, tap Tab repeatedly) and Cmd+` window cycling.
6. **Terminal:** Cmd+C/V now sends Ctrl+C/V, so copy/paste works in gnome-terminal only via Cmd+Shift+C/V, and Ctrl+C (SIGINT) is now the physical Super key position. Verify Ctrl+C interrupts a process and Cmd+Shift+C/V copy/paste.
7. Super-key GNOME shortcuts (Activities, Super+arrows) now sit on the physical Ctrl key.
8. Reboot and confirm `systemctl is-active keyd` is `active`.

## Rollback
```bash
sudo systemctl disable --now keyd
sudo mv /etc/keyd/default.conf /etc/keyd/default.conf.disabled
# or fully remove: sudo apt remove keyd
```
