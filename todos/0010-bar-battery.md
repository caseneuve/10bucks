---
title: Show battery percentage beside the clock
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

A glanceable percentage should not add a timer or put power-source reads on the focus path.

## Acceptance criteria

- [x] Sample at startup and on the existing minute clock update; unrelated bar publications use the cached value (BAR-006).
- [x] Show a proportionally filled battery icon just before the percentage; use red for both when the raw charge is below 10%, otherwise the theme text color, with a modest gap at `0%`, `9%`, and `100%`. Keep the clock in place and separate the battery block from the date with ` · `, and omit the icon, percentage and separator when the reading is unusable.

## Affected files

`10bucks.spoon/init.lua` (clock callback and cached value); `10bucks.spoon/lib/bar.lua` (format); `tests/test_bar.lua` and `tests/test_composition.lua` (format and read frequency).

## E2E spec

GIVEN a battery-equipped Mac, WHEN the clock ticks after a percentage change, THEN the bar shows the updated percentage beside a readable clock.

## Scope and status

Numeric percentage and proportional fill; no charging indicator, battery watcher, or extra timer. Bar ordering is outside this item.

Implemented in the feature worktree. Pure and composition checks cover cached reads, formatting, and fallback; guest pixels with controlled readings confirm red at 9%, normal color at 10%, full fill at 100%, and an unchanged neutral dot/date. Operator live-tested the cumulative candidate; integrated in 4e2dc72.
