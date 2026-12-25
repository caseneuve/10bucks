# POC Protocol and Just-in-Time Evidence Index

> **Status: evidence policy for the rewrite.** A POC proves one unresolved macOS/Hammerspoon mechanism when the implementation slice needs it. It is not a broad pre-implementation certification program.

POCs use disposable code or instrumentation and never create a second production path. Pure reducer/layout/transaction work does not need a POC. Scheduled canary acceptance validates a composed implementation; it is not another POC or a broad certification program. During a canary, stable and development runtimes are never active simultaneously. A completed replacement deletes its old production path and obsolete tests in the same slice.

## How to use this index

Look up a record only for a platform assumption your change depends on. This is
not a read-all list or per-bug certification checklist. `../AGENTS.md` is the sole
workflow authority: a proved mechanism needs targeted implementation acceptance,
not another POC. Settle behavior questions before native experiments.

## Execution authority

The test VM is agent-owned under `AGENTS.md`. Bounded guest POCs, topology/fixture
setup, native actions, diagnostics and retries needed for the assigned slice are
already authorized; document the procedure and gates, then execute without
asking for per-probe permission. Host/global actions and contract/threshold
changes remain separate human decisions. Historical host-probe approval records
are evidence provenance, not a new VM permission gate. Evidence requirements
and the >120-second human-approval exception below remain unchanged.

## Evidence rules

- Use **Verified**, **Target**, **Hypothesis**, and **Deferred** precisely.
- Preserve recorded evidence. A missed threshold, interrupted sample, or unmeasured case remains so; do not call it passed after changing scope or threshold.
- Before recording a failure as platform evidence, independently inspect underlying output for harness, stale-state, procedure, and analysis defects.
- A POC command must use a timeout of at most 120 seconds unless the human explicitly approves a longer, explained, indivisible step. Split long work into observable steps.
- A POC may not introduce permanent polling. A targeted safety check requires recorded evidence of a silent gap and must remain non-destructive.
- POC code is removed after its purpose unless a result names a POC-only diagnostic owner, ongoing use, and negligible idle cost.

## Recording a new POC

Record the narrow question/decision, environment/artifact identity, procedure and
fixed outcome gates before effects; then results (including failures/uncertainty),
consequence and cleanup. A concise entry in an existing result or TODO suffices.
Use the following template when a standalone record is useful, not as mandatory
paperwork for ordinary native acceptance:

```markdown
# POC-NNN — Title

## Status
hypothesis | passed | failed | superseded

## Decision enabled
The narrow production choice that requires this result.

## Hypothesis
One falsifiable statement.

## Environment
- macOS build:
- architecture/display:
- Hammerspoon version:
- 10bucks commit/branch:
- relevant System Settings:
- applications/versions:

## Procedure
Exact setup and guided actions.

## Instrumentation
Events, timestamps, query/effect counts, and commands captured.

## Acceptance threshold
Fixed measurable pass/fail criteria.

## Results
Raw/summary measurements, unexpected sequences, and failures.

## Conclusion
The narrow fact proved; distinguish observation from inference.

## Production consequence
Chosen/rejected mechanism and remaining unknowns.

## Cleanup
Removed code or justified retained diagnostic.
```

Screenshots support visual findings only; they do not replace event or latency data. Do not commit private window titles, URLs, paths, messages, account information, raw AX values, or native IDs.

## POC-001 — Window events and liveness

**Status: `superseded`.** Historical **Hypothesis**; no broad pass. The canonical record is [`001-window-events-liveness.md`](001-window-events-liveness.md). It retains all prior fixture, direct-AX, filter, timing, interruption, and failed-threshold evidence without reinterpretation.

**Target adapter policy:** begin with direct application/UI-element AX events. The reducer treats normalized `AXUIElementDestroyed` and application-termination observations as removal facts; missed or ambiguous facts are retained as uncertainty. `hs.window.filter` is rejected as the primary adapter. `_orderedwinids()`, visibility, z-order, and eligible/onscreen snapshots are never liveness proof. No destructive reconciliation or permanent liveness poll is permitted.

This status does not claim that broad POC-001 criteria passed. In particular, recorded filter readiness failures, callback-budget misses, incomplete cold samples, and unmeasured representative-app cases remain unresolved historical evidence. Chromium is deferred to normal slice acceptance/dogfood, not a certification gate. Do not start another broad POC-001 run for the initial direct-AX implementation.

## POC-002 — Native Space topology and operations

**Status: narrow asynchronous switch-and-return observed; live key-service budget failed.** [`002-desktop-switching.md`](002-desktop-switching.md) records the initial harness-start abort and separately approved corrected retry. Both desktop identities were confirmed and cleanup verified, but one diagnostic key event waited 743ms. A separately approved attribution run recorded all240 key-down/up pairs, measured684ms/413ms delays, and attributed most context work to repeated app-observer registration/window bootstrap. The first run's return samples remain right-censored; the later run does not retroactively repair them. This is not production/performance acceptance or reorder-notification evidence. Further host live work requires approval; bounded owned-VM work follows the standing authority above.

**Decision needed:** choose a SIP-enabled existing-Space switching and topology-confirmation mechanism; validate the smallest needed create/delete and external-topology observations.

**Current attempt scope:** one asynchronous existing-regular-desktop switch and return, acceptance versus watcher-confirmed completion, cleanup, and independent key-service observation. Ordered regular topology extraction reuses prior evidence. Topology-only reorder notification, creation, movement, and deletion/emptiness checks were outside that historical attempt; needed owned-VM evidence steps now follow the standing authority above. Do not use this POC to certify every application or unrelated core behavior.

See [New ordinary windows on the keyboard Desktop](029-new-window-placement.md) for launch-time intent, exact native placement and the limits of event-time inference.

See also [Keyboard scope on two visible Desktops](028-keyboard-desktop-scope.md) for the migrated-Desktop, mixed-application focus case and its native evidence.

## Composed existing-desktop switching acceptance

[`018-existing-desktop-switching.md`](018-existing-desktop-switching.md) records the
single composed reducer/adapter, complete authoritative regular/fullscreen-source
VM scenarios, retained failures, narrow benchmark and independent-service evidence.
It does not retroactively repair POC002's failed budgets or certify host performance.

## Desktop creation

[`019-desktop-creation.md`](019-desktop-creation.md) records the asynchronous
single-runtime creation extension, native regular/fullscreen/external-race scenarios,
review fixes, narrow benchmarks and retained failures. Guest results do not prove
physical-host performance or atomic attribution of an indistinguishable external
single addition after an ambiguous add result.

## POC-003 — Overlay bar and native handoff

**Status: narrow hover/return and Mission Control observation passed; fullscreen transition flash unresolved.** [`003-overlay-bar-handoff.md`](003-overlay-bar-handoff.md) records the approved 90-second probe, human visual feedback, aggregate trace, and verified cleanup. It supports overlay plus temporary hidden-only pointer tracking, not complete bar acceptance.

**Decision needed:** eliminate the observed fullscreen transition flash and verify the remaining exact adapter questions; do not repeat the passed handoff ceremonially or broaden into unrelated platform certification.

**Minimum scope:** pixels at the selected level, regular-Space/Mission Control behavior, fullscreen hiding, pointer handoff, and confirmation that event-driven rendering needs no permanent refresh timer.

## POC-004 — Transactional layout/effect loop

**Status: `superseded`.** The reducer → commit → project → effect design is implemented and tested directly in pure Slice 1, then accepted in the Slice 2 production replacement. No disposable layout runtime, shadow composition, Terminal/Chromium certification trace, or standalone POC-004 gate is authorized.

## POC-005 — Admission readiness and native fullscreen

**Status: deferred.** Slice 2 implements normalized metadata and the generic `RULE-002` manage/exclude decision with the direct-AX adapter. If a private/undocumented readiness mechanism blocks that slice, run only a minimal focused POC for that mechanism. Configured ordered rules arrive later.

Before relying on an unresolved fullscreen mechanism, run only its narrow POC:
transition confirmation, failure/timeout, slot retention or removed-source behavior
needed by the change. Reuse recorded proof rather than repeating it. Changed
fullscreen behavior still requires targeted native acceptance, not a broad app matrix.

## POC-006 — Cached chooser and cross-Space focus

**Status: cached chooser scoped delivery verified; restoration deferred to roadmap step 5.** [`021-cached-managed-window-chooser.md`](021-cached-managed-window-chooser.md) records pure behavior/query checks, settled-state native UI/focus acceptance, separate 30-warm/5-cold measurements and independent-sender stress. [`022-chooser-relevance-ranking.md`](022-chooser-relevance-ranking.md) records the later ranked-search correction and native visible-row regression. [`023-bounded-regular-desktop-bootstrap.md`](023-bounded-regular-desktop-bootstrap.md) records the user-approved bounded regular-desktop startup correction, including its passing cold-start functional result and retained inclusive initialization-service failure. Fullscreen/minimized discovery remains TODO0003. Earlier failed sampling/setup artifacts and inactive-unhide geometry qualifications remain explicit. No pixel/physical-host/full-release certificate or host-manual readiness is implied; no standalone broad platform certification was needed.

## POC-007 — macOS settings and read-only doctor

**Status: acceptance/hardening, not a core blocker.** Run when settings documentation or a read-only doctor is being finalized. Classify only settings whose detectability and support consequences are needed. Documentation is sufficient if cheap reliable detection is not proved.

## POC-008 — Native boundary fallback

**Status: conditional.** Run only if a completed slice exposes an intrinsic direct-AX/Hammerspoon boundary that cannot meet the required generic behavior or budget. Build the smallest native experiment for that boundary; a tangled legacy runtime or Lua line count is not evidence for a wholesale native rewrite.

## POC-010 — Pre-existing fullscreen focus history

**Status: narrow observation passed; candidate acceptance pending.** [`010-fullscreen-focus-history.md`](010-fullscreen-focus-history.md) records confirmed native-fullscreen ownership with locked AX position, managed-history omission, and the resulting wrong previous target. It enables independent unplaced fullscreen readiness, not focus-driven admission, invented regular placement, or an app-specific exception. No broad fullscreen-effects or latency pass is claimed.

## POC-009 — Unchanged native focus confirmation

**Status: narrow mechanism observations passed.** [`009-focus-confirmation.md`](009-focus-confirmation.md) records a same-target command that remained pending without a callback, then a separate matching focus/read probe. These support one targeted post-effect confirmation read, not polling or confirmation from a stale Core. End-to-end acceptance and callback reliability are not established by those probes. The record also attributes Space-bootstrap blocking; no broad focus or performance pass is claimed.

## Known native-fullscreen chooser selection

**Verified: scoped fixture-VM acceptance.**
[`024-known-fullscreen-chooser-focus.md`](024-known-fullscreen-chooser-focus.md)
records TODO0004 placed/unplaced real chooser selection, exact native focus/Space,
preserved placement/no invented slots, hidden/minimized rejection controls,
scoped timing and independent review. No discovery completeness, host/release or
statistical latency claim; the pre-selection harness failure remains preserved.

## Slice cleanup gate

For a new POC, record its narrow result/decision and affected cleanup. Remove
disposable code unless a concrete ongoing diagnostic/test owner needs it; do not
add permanent infrastructure just to document evidence. Update behavior/platform
docs only when the result actually changes them. A POC never authorizes
compatibility paths, app-specific policy or a second runtime. Historical results
and failed thresholds remain evidence, not recurring execution instructions.
