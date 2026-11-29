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

1. For first-time setup, disconnect external displays, open the Hammerspoon Console, and run `hs.screen.mainScreen():getUUID()`. Save the returned UUID for your config.
2. **Quit Hammerspoon completely** before installing or updating. Closing the Console or reloading the config does not unload the native modules.
3. With the Xcode Command Line Tools installed, run `./scripts/install-local.sh` (or `just install`) from the repo root. It builds the release archive and replaces `~/.hammerspoon/Spoons/10bucks.spoon` only after successful extraction. It refuses symlinks at `.hammerspoon`, `Spoons`, or `10bucks.spoon`, leaves your config and other Spoons alone, and does not launch Hammerspoon.
4. For first-time setup, copy [config.example.lua](10bucks.spoon/config.example.lua) to `~/.config/10bucks/config.lua` (or `$XDG_CONFIG_HOME/10bucks/config.lua` if set in Hammerspoon's environment). Set `builtInDisplayUUID` to the UUID from step 1. You can remap or disable hotkeys, set `columnGap`, and add ordered rules to manage, exclude, or fullscreen newly created windows.
5. For first-time setup, add this to `~/.hammerspoon/init.lua`:

   ```lua
   hs.loadSpoon("10bucks")
   spoon["10bucks"]:configureFile():start()
   ```

6. Open Hammerspoon when you're ready for 10bucks to manage your windows. For later updates, quit Hammerspoon, run `just install`, and reopen it after the install succeeds.

## Development

Run `lua tests/run.lua` for the Lua suite. It checks state and command behavior; it does not verify native focus or Space transitions. See [behavioral invariants](docs/invariants.md), [architecture](docs/architecture.md), and [native experiment records](docs/pocs/README.md) for the design and platform evidence.
