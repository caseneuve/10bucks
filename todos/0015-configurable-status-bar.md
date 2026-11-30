---
title: Choose status bar widgets and their placement
status: open
priority: medium
type: feature
labels: []
created: 2026-11-30
parent: null
blocked-by: []
blocks: []
---

## Goal

Let users choose what appears in the status bar and where. Keep the look and behavior of the current bar when no configuration is supplied. Offer plain text from a user command for information 10bucks does not provide itself.

## Delivery

1. [Arrange built-in widgets](0015.1-arrange-built-in-widgets.md). Ship this independently: moving the focused-app icon from the title side to the battery side should require only a config edit.
2. [Show command output](0015.2-command-output-widget.md). Add one text-producing widget to the same lists without making rendering responsible for launching processes.

## V1 boundary

Users control presence and order, not fonts, colors, padding, widths, or built-in format strings. No Lua formatter callbacks, plugin API, center group, streaming commands, or user-configurable scheduler. Keep the formatter pure and the chooser independent of bar placement. These are targets, not current behavior.
