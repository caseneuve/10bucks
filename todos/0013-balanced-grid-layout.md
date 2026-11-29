---
title: Add a balanced grid layout
status: open
priority: low
type: feature
labels: []
created: 2026-11-29
parent: null
blocked-by: []
blocks: []
---

## Context

**Preliminary — discuss with the operator before implementation.**

Prefer useful tile sizes over filling a fixed column before starting another row. Choose the flow and what configurable rows/columns mean before building it.

## Proposed acceptance criteria

- [ ] Proposed landscape row populations for 1–6 available windows: `1`, `2`, `2+1`, `2+2`, `3+2`, `3+3`. Rows share height; tiles share the width of their own row.
- [ ] Choose defaults from usable work-area dimensions in points rather than nominal resolution. Define and verify row/column overrides, including what happens beyond their capacity.
- [ ] Preserve row-major member order across focus changes. Unavailable windows keep membership; cycling layouts preserves surviving order and actual focus (LAY-001–004).

## Affected files

`10bucks.spoon/lib/layouts/` (grid projection/navigation); Spoon composition, config and bar glyph; layout and core tests for geometry, focus and native tab slots.

## E2E spec

GIVEN four windows in a 2-by-2 grid, WHEN admitting a fifth and then removing it, THEN the approved rule produces the agreed five-window arrangement and restores the four-window geometry without reordering survivors.

## Discussion notes

Decide balance versus minimal movement at 4→5, narrow-screen defaults, preferred versus hard row/column limits, and keyboard traversal/count semantics. Use the existing coordinator; avoid adding grid branches to core.
