---
title: Keep the window count visible before long titles
status: done
priority: high
type: bug
labels: []
created: 2026-11-29
parent: null
blocked-by: []
blocks: []
---

## Context

The operator approved the prefix `1 [2] · (2/3) Window title`. Operator live-tested the change; integrated in 75afa61.

Desktop positions already precede the title, but the available window position/count follows it in the same tail-truncated field. On a notched display the camera can hide the count.

## Acceptance criteria

- [x] Format the left text as `1 [2] · (2/3) Window title`; retain actual-title fallback and existing count semantics (BAR-003–005).
- [x] Keep the 32-point height, alignment and separate clock (BAR-008). No notch detection or new screen queries.

## Affected files

`10bucks.spoon/lib/bar.lua` (formatter); `tests/test_bar.lua` (exact ordering).

## E2E spec

GIVEN a notched display and a long focused title, WHEN focus changes to that window, THEN the desktop positions and count are readable before the title reaches the camera.

## Discussion notes

This change only reorders the existing text; it does not detect or measure a camera cutout.
