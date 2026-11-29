<p align="center">
  <img src="assets/10bucks-logo.png" alt="10bucks logo" width="160">
</p>

# 10bucks

10bucks is a keyboard-first tiling window manager for macOS, built on [Hammerspoon](https://www.hammerspoon.org/). Each regular Desktop can use a stack or two columns. A status bar shows the current context, and a window chooser lets you focus a discovered window without first navigating to its Desktop.

`master` contains the current engine. The previous engine and its configuration guide are on [`legacy-master`](https://github.com/caseneuve/10bucks/tree/legacy-master). If you're switching from that version, keep a copy of your Spoon and config and start from the new example rather than reusing the old config unchanged. The rewrite is available from source; there is no packaged release of this engine yet.

## Keyboard controls

**Hyper** means Command + Option + Control + Shift. These are the defaults:

| Hyper + | Action |
| --- | --- |
| `Space` | Switch between stack and columns |
| `j` / `k` | Focus the next / previous window in the group |
| `h` / `l` | Focus the left / right column |
| `o` / `g` | Move the focused window to the other column / swap columns |
| `[` / `]` / `=` | Move the divider left / right / reset it |
| `r` | Reapply the layout |
| `w` | Open the window chooser, including discovered minimized and native-fullscreen windows |
| `'` | Return to the previous managed **window** |
| `0` | Return to the previous **Space**, including a native-fullscreen Space |
| `1`–`9` | Focus an existing regular Desktop by position, skipping fullscreen Spaces |
| `n` / `p` / `d` | Next regular Desktop / previous regular Desktop by position / create a Desktop |

## Run from source

The supported setup is macOS 26.x on Apple Silicon with the built-in display, SIP enabled, and Hammerspoon 1.1.1 installed in `/Applications` with Accessibility access. Set the menu bar to auto-hide **Always** and disable automatic rearrangement of Spaces; see [macOS settings](docs/macos-settings.md).

1. From the repo root, run `./10bucks.spoon/native/build.sh` with the Xcode Command Line Tools installed. This builds the two native modules inside the Spoon.
2. With any previous manager stopped and backed up, copy the **whole** `10bucks.spoon` directory (including `native/build`) into `~/.hammerspoon/Spoons/`.
3. Copy [config.example.lua](10bucks.spoon/config.example.lua) to `~/.config/10bucks/config.lua` (or `$XDG_CONFIG_HOME/10bucks/config.lua`). Set `builtInDisplayUUID` to your built-in display's UUID. With only that display connected, run `hs.screen.mainScreen():getUUID()` in the Hammerspoon console to read it. You can remap or disable hotkeys, set `columnGap`, and add ordered rules to manage, exclude, or fullscreen newly created windows.
4. Add this to `~/.hammerspoon/init.lua`, then reload Hammerspoon when you're ready for it to manage your windows:

   ```lua
   hs.loadSpoon("10bucks")
   spoon["10bucks"]:configureFile():start()
   ```

## Development

Run `lua tests/run.lua` for the Lua suite. It checks state and command behavior; it does not verify native focus or Space transitions. See [behavioral invariants](docs/invariants.md), [architecture](docs/architecture.md), and [native experiment records](docs/pocs/README.md) for the design and platform evidence.
