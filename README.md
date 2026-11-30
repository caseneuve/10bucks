<p align="center">
  <img src="assets/10bucks-logo.png" alt="10bucks logo" width="160">
</p>

# 10bucks

10bucks is a keyboard-first tiling window manager for macOS, built on [Hammerspoon](https://www.hammerspoon.org/). Each regular Desktop can use a stack or two columns. A status bar shows the current context, and a window chooser lets you focus a discovered window without first navigating to its Desktop.

## Requirements

Use macOS 26.x on Apple Silicon with only the built-in display, SIP enabled,
and [Hammerspoon 1.1.1](https://github.com/Hammerspoon/hammerspoon/releases/tag/1.1.1)
with Accessibility access. Set the menu bar to auto-hide **Always** and turn off
**Automatically rearrange Spaces based on most recent use**. See
[macOS settings](docs/macos-settings.md).

10bucks relies on private macOS APIs and Hammerspoon internals. Other versions
are not supported. Startup discovery is best-effort: the chooser lists windows
10bucks has discovered, not every open window.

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
| `w` | Search discovered windows, including eligible minimized and native-fullscreen windows |
| `'` | Return to the previous managed **window** |
| `0` | Return to the previous **Space**, including a native-fullscreen Space |
| `1`–`9` | Focus an existing regular Desktop by position, skipping fullscreen Spaces |
| `n` / `p` / `d` | Next regular Desktop / previous regular Desktop by position / create a Desktop |

## Install from a release ZIP

From [GitHub Releases](https://github.com/caseneuve/10bucks/releases), download
**`10bucks.spoon.zip`** from the `v0.1.0` release assets, not GitHub's **Source
code** ZIP. The release ZIP already contains both native modules. If the asset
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
if you have `just`) from the repository root. This builds both native modules
and replaces the installed Spoon without touching your config or launching
Hammerspoon. Follow [Configure](#configure) for a fresh setup or legacy
migration, then reopen Hammerspoon. See [release packaging](docs/RELEASING.md)
if you only want to build the ZIP.

## Development

Run `lua tests/run.lua` for the Lua suite. It checks state and command behavior; it does not verify native focus or Space transitions. See [behavioral invariants](docs/invariants.md), [architecture](docs/architecture.md), and [native experiment records](docs/pocs/README.md) for the design and platform evidence.
