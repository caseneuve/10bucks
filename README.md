<p align="center">
  <img src="assets/10bucks-logo.png" alt="10bucks logo" width="160">
</p>

# 10bucks

10bucks is a keyboard-first tiling window manager for macOS, built on [Hammerspoon](https://www.hammerspoon.org/). Each regular Desktop can use a stack, two columns, or three columns. A status bar shows the current context, and a window chooser lets you focus a discovered window without first navigating to its Desktop.

## Requirements

Use macOS 26.x on Apple Silicon with the built-in display, SIP enabled,
and [Hammerspoon 1.1.1](https://github.com/Hammerspoon/hammerspoon/releases/tag/1.1.1)
with Accessibility access. Set the menu bar to auto-hide **Always** and turn off
**Automatically rearrange Spaces based on most recent use**. For extended displays, turn on **Displays have separate Spaces**. See
[macOS settings](docs/macos-settings.md).

10bucks relies on private macOS APIs and Hammerspoon internals. Other versions
are not supported. Startup discovery is best-effort: the chooser lists windows
10bucks has discovered, not every open window.

## Keyboard controls

**Hyper** means Command + Option + Control + Shift. These are the defaults:

| Hyper + | Action |
| --- | --- |
| `Space` | Cycle stack → two columns → three columns |
| `j` / `k` | Focus the next / previous window in the group |
| `h` / `l` | Focus the left / right column |
| `u` | Transfer keyboard focus to the next screen without switching either visible Desktop |
| `o` | Two columns: move to the other column immediately. Three columns: enter **MOVE**, release Hyper, then press plain **H/L** to move left/right without wrapping. Other 10bucks shortcuts, including Hyper+H/L, are ignored. **Esc** exits; changing desktops also exits. |
| `g` | Two columns: swap immediately. Three columns: enter **SWAP**, release Hyper, then press **H/L** to swap whole columns left/right or **G** to swap with the previous column. **Esc** exits. |
| `[` / `]` / `=` | Move a divider left / right / reset widths. In three columns, an outer window moves only its inner divider. For the middle window, `]` widens both sides equally and `[` narrows both. |
| `r` | In columns, enter **RESIZE**, release Hyper, then press **H/L** to resize or **=** to reset. Other 10bucks shortcuts are ignored. **Esc** or switching desktops exits. In stack, reapply the layout. |
| `w` | Open the layout chooser. Type to filter; use **↑/↓** and **Return**, or **Cmd+number** to pick a visible row. **Esc** cancels. |
| `;` | Search discovered windows, including eligible minimized and native-fullscreen windows |
| `'` | Return to the previous managed **window** |
| `0` | Return to the previous **Space**, including a native-fullscreen Space |
| `1`–`9` | Focus an existing regular Desktop by position, skipping fullscreen Spaces |
| `n` / `p` | Next / previous regular Desktop by position |
| `d` | DESKTOP mode: `1`–`9` sends, `d` creates, `n` creates and sends without following, `k` removes only a confirmed empty Desktop (off-screen windows shared with a surviving regular Desktop need not block it), Esc cancels |

The companion Ghostty new-window and Chrome profile launchers call `:prepareWindowLaunch(bundleID)` **before** dispatching creation. A regular new window is placed on the initiating keyboard Desktop, not at the pointer or on a sibling window’s display. The adapter checks native ownership before admitting the moved window and targets it for keyboard focus. Existing windows, exclusions and creation-fullscreen rules are not relocated. Another input cancels the outstanding launch. Without a cooperating launcher, 10bucks can also place an exact new window observed on a different visible display while the keyboard still belongs to the intended Desktop. If another app takes keyboard control *before* creation, a pre-launch capture is necessary; 10bucks cannot infer the former destination after the fact.

To **send without following**, press **Hyper+D**, release, then press the destination digit (`1`–`9`). Plain Hyper+digit still switches Desktops. SEND currently targets another existing regular Desktop on the same display. Mission Control opens briefly; let the gesture finish without moving the mouse. If 10bucks cannot identify a title-bar hit on the exact focused managed window, it refuses the move.

With two displays, `h/j/k/l` navigate windows only on the Desktop that has keyboard focus. Digits count regular Desktops starting on the built-in screen; `0` returns to the last confirmed keyboard Space. Desktop creation (`Hyper+D`, then `d`) uses the screen with keyboard focus, including in closed-lid mode. `n` and `p` still operate on the configured built-in display and are unavailable when it is disconnected. In closed-lid mode the external bar numbers the regular Desktops macOS actually exposes, starting at 1. The chooser and previous-window shortcut are global.

## Install from a release ZIP

From [GitHub Releases](https://github.com/caseneuve/10bucks/releases), download
**`10bucks.spoon.zip`** from the release assets, not GitHub's **Source
code** ZIP. The release ZIP already contains the native modules. If the asset
isn't available, [build from source](#build-and-install-from-source).

Replacing an existing installation? Follow [Upgrade](#upgrade) instead. For a first install:

1. With external displays disconnected, open the Hammerspoon Console and run
   `hs.screen.mainScreen():getUUID()`. Save the returned string for setup.
2. **Quit Hammerspoon completely.** Unzip the archive and move the extracted
   `10bucks.spoon` into `~/.hammerspoon/Spoons/` (create that folder if needed).
3. [Configure 10bucks](#configure), then reopen Hammerspoon.

### Configure

Copy `config.example.lua` from inside the installed `10bucks.spoon` to
`~/.config/10bucks/config.lua`, creating the directory if needed. If Hammerspoon
has a nonempty `XDG_CONFIG_HOME` in its environment, use
`$XDG_CONFIG_HOME/10bucks/config.lua` instead. Set `builtInDisplayUUID` to the
UUID from the Console, keeping the Lua quotes.

Add this to `~/.hammerspoon/init.lua` (replace any old 10bucks setup):

```lua
hs.loadSpoon("10bucks")
spoon["10bucks"]:configureFile():start()
```

The [example config](10bucks.spoon/config.example.lua) shows how to remap hotkeys
(or disable them with `false`), set `columnGap`, and write ordered window rules.
If startup fails, check the Hammerspoon Console for the error. Layout and focus
history are not saved across restarts.

### Upgrade

Unzip the downloaded release asset. If upgrading from the old engine
(the date-versioned alphas), get the built-in display UUID as in step 1 before
quitting Hammerspoon.

**Quit Hammerspoon completely.** Back up your config and move the old
`~/.hammerspoon/Spoons/10bucks.spoon` out of the `Spoons` folder. Put the newly
extracted Spoon in its place; don't merge the folders. Keep your config if it
already uses the rewritten engine. Otherwise follow [Configure](#configure)
with the new example: migrate settings rather than copying the old table. The
old configuration guide is on [`legacy-master`](https://github.com/caseneuve/10bucks/tree/legacy-master).

Reopen Hammerspoon after replacement and any migration. Reload Config alone
will not unload the old native modules.

## Build and install from source

Install Xcode Command Line Tools and put Hammerspoon 1.1.1 in `/Applications`
for its build headers. For a fresh setup or migration from the old engine, get
the built-in display UUID as above. Back up any previous Spoon and config
before upgrading.

With Hammerspoon fully quit, run `./scripts/install-local.sh` (or `just install`
if you have `just`) from the repository root. This builds the native modules
and replaces the installed Spoon without touching your config or launching
Hammerspoon. Follow [Configure](#configure) for a fresh setup or legacy
migration, then reopen Hammerspoon. See [release packaging](docs/RELEASING.md)
if you only want to build the ZIP.

## Development

Run `lua tests/run.lua` for the Lua suite. It checks state and command behavior; it does not verify native focus or Space transitions. See [behavioral invariants](docs/invariants.md), [architecture](docs/architecture.md), and [native experiment records](docs/pocs/README.md) for the design and platform evidence.
