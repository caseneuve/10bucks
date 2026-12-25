# Remaining feature delivery order

Approved by the user on 2026-10-11. This is the current scheduling decision,
not a claim that the running rewrite implements every target contract.
`invariants.md` defines behavior; `architecture.md` defines boundaries;
`rewrite-plan.md` retains the replacement and evidence discipline.

## Order

| Step | Deliverable | Native acceptance focus |
|---|---|---|
| 1 | **Desktop switching**: existing numbered regular desktops, cyclic previous/next, previous-confirmed-desktop toggle | Real shortcut receipts; native destination confirmation; pending-command coalescing; retained layouts/order on return; key-service budgets |
| 2 | **Desktop creation**: one next contiguous native regular desktop, then focus it | Actual topology change/confirmation; no gaps or duplicate mutations; keyboard responsiveness during the operation |
| 3 | **Configured rules, including exemptions**: ordered first-match `manage`/`exclude` | Excluded windows receive no manager frame/focus effects or membership; managed history/chooser scope; commands remain usable with excluded actual focus |
| 4 | **Cached managed-window chooser** | No enumeration on invocation; stable rows; correct titles and selected native target; chooser latency |
| 5 | **Restoration behavior** through chooser/previous-window | Unminimize/unhide or enter target native-fullscreen Space, then confirm focus; independent lifecycle flags; preserved slots/order |
| 6 | **Native fullscreen commands and creation effects** | Toggle serialization/confirmation; `nativeFullscreenOnCreate`; retained manual-fullscreen placement; no temporary tiled frame on spawn-fullscreen |
| 7 | **Hardening and release performance acceptance** | Combined lifecycle/layout/Space sequences, rapid input, real-app dogfood, bar transitions, supported-host latency/query/resource budgets |

**Reactivated:** DESKTOP mode sends one window without following (digit or N) and removes only a confirmed empty Desktop (K). Desktop merge (M) remains deferred.

The next functional slice is desktop scope with extended displays (ENV-004). Verify the first local navigation key after a move, including a target app with another window on the other screen. New-window placement is a separate slice; preserve fullscreen/exclusion rules. Neither changes the semantics of layout navigation.

Other established deferrals remain: managed floating windows,
CLI/skhd control, reload/cross-reboot layout persistence, dedicated regular desktop
after spawn-fullscreen exit, arbitrary plugins and version-compatibility shims.

## Meaning of rules and restoration

An exemption uses `exclude`: outside tiling/layout membership, managed navigation,
managed chooser and managed focus history. Native focus and actual-title bar
presentation remain allowed. Match app identity/title/normalized window metadata
in user config, not external-app branches in production. Evaluate once at confirmed
admission; later title changes do not automatically reclassify the member. Verify
actual Thunderbird sending-dialog metadata before choosing a stable user rule.
The action name `nativeFullscreenOnCreate` remains specified, but its native effect
is delivered in step 6, not implied by step 3's manage/exclude delivery.

Restoration means bringing an existing managed window into use: unminimize a
window, unhide its app, or focus its native-fullscreen Space. Preserve regular
layout membership/slot/order when the native destination remains the original
Space. Unhiding must not clear minimize/fullscreen. It does **not** mean restoring
layouts after Hammerspoon restart or reboot. Step 5 can reuse independently proved
fullscreen focus mechanisms; step 6 adds explicit toggle/spawn effects.

## Delivery checks

Use the proportional workflow in `../AGENTS.md` and `rewrite-plan.md`: focused
regressions, one direct path, targeted native outcomes for behavior changes, and
measurements for concrete performance risks/claims. Reuse platform evidence;
POC only an unproved dependency. Do not impose a fresh full benchmark/stress/review
population on every local fix. Preserve failures and verify affected cleanup.

Step7 closes broader release coverage; it does not replace focused live testing of
earlier behavior changes. Performance budgets remain unchanged. Native animation
is separate from command service; sender completion is not hotkey receipt.

## Delivered checkpoint and next action

**Desktop switching accepted by the user on 2026-10-12**, runtime `66cdc06`:
numbered existing regular desktops, cyclic positional N/P, and previous-history0
including the regular desktop departed into fullscreen. Native VM scenarios and
manual host feedback are recorded in
[`pocs/018-existing-desktop-switching.md`](pocs/018-existing-desktop-switching.md).
Its explicit evidence/performance qualifications remain; user acceptance does not
retroactively repair POC002 failures or certify full release performance.

**Desktop creation accepted by the user on 2026-10-13**, runtime `f384ec7`:
a separate configurable HyperD default appends one regular desktop at the end of
current native regular-Space order and focuses it; digits remain focus-only.
The user explicitly retained this design rather than choosing a creation number. Regular/fullscreen-source/external-race
scenarios, pending focus/layout service, 30 warm/5 cold measurements and independent
sender evidence are recorded in [`pocs/019-desktop-creation.md`](pocs/019-desktop-creation.md).
User host acceptance does not certify full release performance or erase recorded
failures/qualifications. The active manual candidate is tracked in WORK_STATE,
not inferred from this historical checkpoint. HyperC belongs to the user's skhd
Chrome mode, which was left unchanged.

**Configured manage/exclude rules delivered on 2026-10-13**, product checkpoint
`be228e9`: ordered exact bundle/title and literal title-prefix matching, stable
reducer-owned lifetime decisions, observation-only exclusions, commands available
under excluded actual focus, and user policy outside production code. Generic pure
checks, fresh native acceptance, user manual exclusion and separated-owner
30-warm/5-cold rule measurements are recorded in
[`pocs/020-configured-rules.md`](pocs/020-configured-rules.md). Native image loading
now occurs during explicit startup rather than first admission. Startup cost,
preserved failures and guest/host performance qualifications remain explicit.

Functional acceptance, benchmarking and stress/service responsibilities are
separate; no benchmark orchestration remains in behavioral scenarios.
`nativeFullscreenOnCreate` remains step 6, chooser UI step 4; movement/deletion
remain deferred.

**Cached managed-window chooser delivered on 2026-10-13** within the scoped
fixture-VM acceptance: managed-only stable cached rows, fuzzy title/application
search, native visible-row shortcuts, exact-resource regular target selection,
and explicit rejection of restoration-requiring targets. Functional acceptance,
30-warm/5-cold measurements, independent-sender stress and retained failures are
recorded in [`pocs/021-cached-managed-window-chooser.md`](pocs/021-cached-managed-window-chooser.md).
This does not establish host-manual readiness or deliver roadmap step 5 restoration.

**Chooser relevance correction, 2026-10-14:** nonempty queries rank title/application
name by match quality, with application-name priority on equal quality; empty
queries retain admission order. Generic pure/native ranked-row acceptance and
separate measurements are recorded in [`pocs/022-chooser-relevance-ranking.md`](pocs/022-chooser-relevance-ranking.md).
The user deferred fullscreen/minimized cold-start discovery to investigation
[`0003`](../todos/0003-chooser-global-unavailable-window-discovery.md). The ranking
checkpoint did not implement regular-desktop cold-start discovery; its complete
chooser-delivery claim was rejected by the user. The subsequent user-approved MVP
is one bounded best-effort regular-desktop startup attempt, with confirmed rows usable
and no discovery warnings or blocking in the chooser. Unresolved candidates remain
unknown; ordinary desktop visits/lifecycle events continue discovery. This correction
is recorded with passing cold-start acceptance in
[`pocs/023-bounded-regular-desktop-bootstrap.md`](pocs/023-bounded-regular-desktop-bootstrap.md).
Its inclusive initialization-service failure remains explicit; no complete discovery
or fully responsive cold-initialization guarantee is claimed. Restoration is separate.

**Immediate next: bug0001 close recovery.** On 2026-10-14 the user explicitly
requested fixing reported bugs **one at a time**, before pending roadmap features.
The bug queue is:

1. [`0001 close recovery`](../todos/0001-close-recovery-returns-underlying-member.md).
2. [`0002 sole-column movement rebalance`](../todos/0002-move-sole-column-member-rebalances-peer.md).
3. [`0005 divider resizing pushes a peer offscreen`](../todos/0005-divider-resize-pushes-peer-offscreen.md).
4. [`0006 disappearing status bar`](../todos/0006-status-bar-disappears-without-recovery.md).
5. [`0007 chooser focuses the wrong column member`](../todos/0007-chooser-focuses-wrong-column-member.md).

Finish each bug's relevant checks and coherent commit before starting the next;
do not combine fixes based on an unproved shared cause. For0001, the user selected
prior-confirmed focused source-member recovery (option2) on2026-10-14; revise
COL-005/FOCUS-004 explicitly rather than asking A-vs-B again. For0002, settle
COL-006's replacement rule before implementation.

**Step5 known-fullscreen chooser focus delivered on2026-10-14 (TODO0004):**
already-confirmed placed and unplaced non-hidden/non-minimized fullscreen targets
reach their existing native fullscreen Space through the shared exact-resource
focus/confirmation path. Scoped fixture-VM acceptance, failure cleanup and timing
qualifications: [`pocs/024-known-fullscreen-chooser-focus.md`](pocs/024-known-fullscreen-chooser-focus.md).
This is not cold discovery, unhide/unminimize, fullscreen toggle or host acceptance.

After the remaining bug queue, resume step5 unminimize and unhide, then step6
fullscreen commands/creation effects and step7 hardening/release acceptance.
TODO0004 alone is not all of restoration. TODO0003
cold fullscreen/minimized discovery remains deferred investigation; movement,
deletion and other explicit deferrals are not automatically reactivated.

Operational entry is `.pi/WORK_STATE.md`. Consult relevant evidence only when
needed; historical handoffs are records, not mandatory procedure or authority.

The manual host runtime uses a separate frozen source copy; see WORK_STATE for
exact ownership and rollback. Editing or building the development checkout does not
update that running candidate. A new host load still requires its own authority. Do not use unchanged synchronous `hs.spaces.gotoSpace()` in hotkeys.

WORK_STATE records current ownership/safety/next action; this roadmap records the
user-approved order. Neither reading it nor changing the checkout authorizes host
window/Space mutations. No recursive historical-handoff read is required.
