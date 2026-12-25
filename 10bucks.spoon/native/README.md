# Native modules

Both arm64 modules are required at startup. They run inside Hammerspoon, not
as separate helpers:

- `ax_validity.so` checks the original Accessibility (AX) resource of the focused
  managed window on a regular Desktop for a missed close. A serial worker reads
  `AXRole` and posts results to a bounded mailbox. An invalid result must be
  reconfirmed on the same resource in a usable session before removal; other
  failures are not proof of destruction. The module also issues explicit
  unminimize requests off the Lua thread.
- `space_empty.so` checks whether Space members are known system surfaces before deletion. It is separate from the discovery worker, whose native image stays loaded across Hammerspoon reloads.
- `regular_discovery.so` supplies WindowServer inventory at startup and runs one
  bounded worker to resolve candidates missed by ordinary startup enumeration.
  It uses private macOS AX remote-token and window-ID APIs. These modules rely
  on Hammerspoon's internal AX userdata format. These interfaces can change
  with macOS or Hammerspoon updates.

If either module cannot load or initialize, 10bucks does not start. If startup
inventory is unavailable or candidate resolution fails (including missing
private symbols), discovery can be partial: confirmed windows remain usable and
normal Desktop visits and lifecycle events continue discovery. An unresolved or
missing inventory row is not evidence that a window closed. There is no
synchronous fallback for the native worker scan.

## Build and restart

The release ZIP includes both binaries. To build them from the repository root
on Apple Silicon macOS 26.x, install Xcode Command Line Tools and Hammerspoon
1.1.1 in `/Applications` (the build uses its LuaSkin headers), then run:

```sh
./10bucks.spoon/native/build.sh
```

This writes `10bucks.spoon/native/build/{ax_validity,regular_discovery,exact_focus,space_empty}.so`.
`exact_focus.so` makes a synchronous focus request for one validated AX window, PID and WindowServer window ID. It uses private SkyLight calls (sequence adapted from yabai, see `LICENSE.yabai.txt`); it does not install or require yabai. An unavailable symbol or failed call is not a reason to fall back to application-wide activation.

`./scripts/package-spoon.sh` instead builds the modules in a clean staging copy and
includes them in `dist/10bucks.spoon.zip`. See [release packaging](https://github.com/caseneuve/10bucks/blob/master/docs/RELEASING.md).

The two worker images are pinned for the Hammerspoon process lifetime with
`RTLD_NODELETE`. Stop cancels work and discards stale results, but an in-flight
call can finish after stop. Quit Hammerspoon completely before rebuilding or
replacing a loaded Spoon, then reopen it. Reload Config does not unload the
native images.
