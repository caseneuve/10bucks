---
title: Confirm Previous Window returns from Chromium to fullscreen Signal
status: blocked
priority: medium
type: bug
labels: []
created: 2026-11-29
parent: null
blocked-by: []
blocks: []
---

## Context

An intermittent host report remains unconfirmed on the current candidate. Generic guest checks of fullscreen focus history do not settle this specific case. On hold until the maintainer next checks it; no host reload or reproduction is requested now.

## Confirmation

- [ ] Note which build is actually loaded. Start with Signal focused in native fullscreen, then focus a Chromium window on a regular desktop. Press Hyper+`'` (Previous Window) once.
- [ ] Check the actual focused window and Space: the expected destination is the original fullscreen Signal window. Record the observed outcome without private window content. If the failure recurs, use that observation to scope a fix; a single successful attempt is not proof of resolution.
