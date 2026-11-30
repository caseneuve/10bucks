---
title: Show application icons in the status bar and window chooser
status: done
priority: medium
type: feature
labels: []
created: 2026-11-29
parent: null
blocked-by: []
blocks: []
---

## Context

Operator selected default A: a 16-point full-color icon after desktop/count and before the title, and a native row image in the chooser. Placement belongs to the formatter, not to icon identity or lookup. User-configurable blocks and command output are deferred.

The bar represents actual focus, even for excluded popups; each chooser row represents one managed target. Derive each icon from the app it represents, not from managed selection or display-name matching.

## Acceptance criteria

- [x] Show the actual app icon beside the bar title, after the numbers. Clear it on missing identity/image or no focus; never retain the previous app’s icon.
- [x] Show the owning app icon on each chooser row, including after title edits and filtering. Missing images leave usable text; row eligibility, ranking and exact-window selection stay unchanged.
- [x] Carry primitive bundle IDs through presentation; resolve `hs.image.imageFromAppBundle` at the native boundary. Reuse results across unchanged focus/title events and repeated rows/query edits, not an image lookup per keystroke.

## Affected files

`10bucks.spoon/lib/macos/windows.lua` and `10bucks.spoon/init.lua` (identity propagation); `lib/bar.lua` and `lib/window_chooser.lua` inside the Spoon (presentation); their `lib/macos/bar.lua` and `lib/macos/chooser.lua` adapters (images). Extend bar and chooser tests.

## E2E spec

GIVEN two managed windows of app A and a window of B, WHEN filtering the chooser, THEN both A rows show A’s icon and selecting B focuses that exact window. WHEN an excluded popup of another app takes focus, THEN the bar changes to that app without adding a chooser row.

## Discussion notes

Operator accepted the six-point title gap and live-tested the corrected chooser. Native guest checks covered row images, exact selection and zero icon reads through first open and filtering. Integrated in afcfbbb.
