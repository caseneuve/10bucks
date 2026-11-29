---
title: Show battery percentage beside the clock
status: open
priority: medium
type: feature
labels: []
created: 2026-11-29
parent: null
blocked-by: []
blocks: []
---

## Context

**Preliminary — discuss with the operator before implementation.**

A glanceable percentage should not add a timer or put power-source reads on the focus path.

## Proposed acceptance criteria

- [ ] Sample at startup and on the existing minute clock update; unrelated bar publications use the cached value (BAR-006).
- [ ] Reserve enough space for `100%` without overlapping the clock. With no usable battery reading, omit the field.

## Affected files

`10bucks.spoon/init.lua` (clock callback and cached value); `10bucks.spoon/lib/bar.lua` (format); `tests/test_bar.lua` and `tests/test_composition.lua` (format and read frequency).

## E2E spec

GIVEN a battery-equipped Mac, WHEN the clock ticks after a percentage change, THEN the bar shows the updated percentage beside a readable clock.

## Discussion notes

Confirm whether to show charging state and whether minute freshness is sufficient. If immediate plug/unplug feedback matters, consider `hs.battery.watcher` rather than a faster timer.
