# Changelog

All notable changes to 10bucks are documented in this file.

The rewritten engine uses `MAJOR.MINOR.PATCH`. Earlier alpha releases
retain their original date-based versions.

## [0.2.1] - 2026-11-30

- A small lightning bolt beside the battery icon indicates active charging, not
  just AC power. It updates on the same minute tick as the battery percentage.

## [0.2.0] - 2026-11-30

- The status bar shows the window position and count before the focused title,
  keeping the numbers readable even when the title is long.
- A battery icon and percentage appear beside the clock when a charge reading
  is available. They update on the minute and turn red below 10%.
- The bar shows the focused app’s icon next to the title, and the window chooser
  shows the owning app’s icon on each row. No configuration change is required.

## [0.1.0] - 2026-11-29

- Rewrote the window manager with per-Desktop stack and two-column layouts,
  separate previous-window and previous-Space commands, and dedicated Desktop
  creation. Layout state is not saved across restarts.
- The window chooser searches discovered windows across Spaces, including
  eligible minimized and native-fullscreen windows. Startup discovery is
  best-effort, not a complete inventory.
- The release ZIP bundles both native modules for Apple Silicon. Quit
  Hammerspoon completely before replacing an installed Spoon.
- **Breaking config change:** Start from the new example and set your built-in
  display UUID. Use ordered `rules` for management, exclusions, and
  `nativeFullscreenOnCreate` instead of the old `fullscreenRules` setting.
  See the [upgrade instructions](README.md#upgrade).

## [2026.08.26-alpha.1] - 2026-08-26

### Added

- The status bar now adapts its background, text, and layout-icon colours to the active macOS Light or Dark appearance.

### Changed

- Cross-Space focus now drives Mission Control asynchronously, preventing its Space lookup from blocking Hammerspoon while retaining a short destination-settle period before focus.

### Fixed

- Deleting an empty desktop restores the destination desktop's remembered focus after its reflow completes.

## [2026.08.23-alpha.3] - 2026-08-23

### Added

- Added `bar.menuBarHideDelay` and `bar.menuBarFadeDuration` options for the custom-bar/native-menu-bar handoff.
- Added event-driven per-screen workspace-label caching, with a one-second TTL as a resilience fallback.

### Changed

- The custom bar now hands off at the native menu-bar window level, hides and fades during menu-bar reveal, and returns without continuously reordering visible canvases.
- Workspace-label cache entries are invalidated by workspace mutations and Spaces watcher events while preserving optimistic pending-workspace feedback.
- Chromium/Electron missed-close reconciliation now uses cheap onscreen window-ID snapshots instead of repeated Accessibility lookups, reducing reconciliation overhead.

### Fixed

- Focus recovery after window close or minimize now uses actual focused-window state, is limited to the active workspace, and retries only a bounded number of times.
- Cross-Space chooser and previous-window focus now switch to the destination Space before focusing, avoiding focus-manager races that briefly select the target and then return to a transient Contexts window.

## [2026.08.23-alpha.2] - 2026-08-23

### Added

- Local development install workflow via `just install` or `scripts/install-local.sh`.
- Security policy for private vulnerability reports.

### Changed

- Include the MIT license in the distributed Spoon archive.
- Identify the Spoon author as `caseneuve`.
- Document the tested Hammerspoon version.

## [2026.08.23-alpha.1] - 2026-08-23

### Changed

- Reordered the status bar to show workspaces and the focused window title before the stack position.
- Modal and fixed-size standard windows now float instead of being managed.

## [2026.08.22-alpha.1] - 2026-08-22

### Added

- First alpha release of the 10bucks Hammerspoon Spoon.
