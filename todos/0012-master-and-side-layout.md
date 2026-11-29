---
title: Add a master window with evenly tiled side windows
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

Give one window the full height and keep the other available windows simultaneously visible in an equal-height side column. Unlike Columns, side windows do not overlap.

## Proposed acceptance criteria

- [ ] One available window fills the work area. With peers, default the master to the left; make its initial width configurable (proposal: 60%), with per-Space resize/reset and shared gaps.
- [ ] Mirror moves the master to the opposite side without changing its width. Promotion exchanges the focused side window with the master in its exact slot and keeps focus on the promoted window.
- [ ] Keep h/l physical and j/k within the active group. Cycling away and back restores surviving assignments and preserves actual managed focus (LAY-001–004).

## Affected files

`10bucks.spoon/lib/layouts/` (new reducer/projector); Spoon composition, config, bindings and bar glyph; `tests/test_layout_coordinator.lua` and `tests/test_core.lua` (focus, lifecycle, slots).

## E2E spec

GIVEN master A and side windows B/C with C focused, WHEN promoting C then mirroring, THEN C stays focused, full-height on the right; B/A tile evenly on the left.

## Discussion notes

Decide keys, count semantics and master succession. Proposal: borrow the role during minimize/hide, restore it on return, promote permanently on destruction. Discuss stacked masters with j/k; prefer a single master initially. Check core selection and tab-slot renaming assumptions before choosing state shape.
