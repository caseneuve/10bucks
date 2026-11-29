local Core = require("lib.core")
local Stack = require("lib.layouts.stack")
local Columns = require("lib.layouts.columns")

local DISPLAY, SPACE = "built-in", "space-1"

local function equal(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  for k, v in pairs(a) do if not equal(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

local function ready(id, pid)
  return { type = "WindowReady", id = id, displayId = DISPLAY, spaceId = SPACE,
    application = { pid = pid, bundleID = "example." .. pid, name = "Example" }, title = id }
end

local function available(window)
  local facts = window and window.lifecycle
  return facts and not (facts.minimized or facts.appHidden or facts.nativeFullscreen)
end

local function orders(layout)
  local result = {}
  for i, stack in ipairs(layout.stacks or { layout }) do result[i] = stack.members end
  return result
end

local function desired(state)
  return state.manager.focus.desiredBySpace[SPACE]
end

local function sequence(seed)
  local core, observation
  core = Core.new({
    displayId = DISPLAY, regularSpaceId = SPACE, workArea = { x = 10, y = 20, w = 1200, h = 800 },
    layoutDependencies = {
      layoutIds = { "stack", "columns" }, registry = { stack = Stack, columns = Columns },
      layoutConfigs = { columns = { minRatio = 0.30, maxRatio = 0.70, defaultRatio = 0.50 } },
    },
    observeIntents = function(intents, version)
      assert(not observation, "multiple intent batches for one submission")
      observation = { intents = intents, version = version, state = core:state() }
    end,
  })

  -- Only admissions and authoritative removals change the oracle. PIDs come
  -- from submitted readiness, not Core's windows or layout membership.
  local ids, pids, step = {}, {}, 0
  local function send(event, rejection)
    step = step + 1
    local label = ("seed=%s step=%d %s(%s)"):format(seed, step, event.type,
      tostring(event.id or event.memberId or event.pid or ""))
    local function check(ok, message) assert(ok, label .. ": " .. message) end
    if event.type == "WindowReady" and not pids[event.id] then
      ids[#ids + 1], pids[event.id] = event.id, event.application.pid
    elseif event.type == "WindowDestroyed" or event.type == "ApplicationTerminated" then
      for i = #ids, 1, -1 do
        local id = ids[i]
        if (event.type == "WindowDestroyed" and id == event.id)
          or (event.type == "ApplicationTerminated" and pids[id] == event.pid) then
          pids[id] = nil
          table.remove(ids, i)
        end
      end
    end

    local before, version = core:state(), core:version()
    observation = nil
    local ok, reason = core:submit(event)
    if rejection then
      check(not ok and reason == rejection, "expected " .. rejection .. ", got " .. tostring(reason))
    elseif not ok then
      check(event.type == "MoveFocusedToOther" and
        (reason == "requires-two-columns" or reason == "no-eligible-replacement"), tostring(reason))
    end
    local after = core:state()
    check(observation and observation.version == core:version() and equal(observation.state, after),
      "STATE-002 observer did not see committed state")
    local intents = observation.intents
    if not ok then
      check(version == core:version() and equal(before, after) and #intents == 0,
        "rejected command changed state or emitted effects")
    end
    if event.type == "Reflow" then
      check(equal(before, after), "STATE-006 Reflow changed state")
    end

    local manager = after.manager
    check(equal(manager.spaces[SPACE].memberIds, ids), "membership/order differs from " .. table.concat(ids, ","))
    for id, window in pairs(manager.windows) do
      check(pids[id] == window.application.pid, "unexpected window or changed PID: " .. id)
    end
    for _, id in ipairs(ids) do check(manager.windows[id], "missing window " .. id) end
    local previous, current = before.coordinators[SPACE], after.coordinators[SPACE]
    for name, layout in pairs(current.layouts) do
      local seen = {}
      for _, group in ipairs(orders(layout)) do
        for _, id in ipairs(group) do
          check(pids[id] and not seen[id], name .. " retained dead or duplicate ID: " .. id)
          seen[id] = true
        end
      end
      if name == current.activeLayoutId then
        for _, id in ipairs(ids) do check(seen[id], name .. " lost retained ID: " .. id) end
      end
      if name == "stack" then
        local expected = {}
        for _, id in ipairs(ids) do if seen[id] then expected[#expected + 1] = id end end
        check(equal(layout.members, expected), "stack reordered admission order")
      end
      if event.type == "ActualFocusChanged" or event.type:match("^Focus")
        or event.type == "WindowAbsentFromSnapshot" or event.type == "WindowVisibilityObserved" then
        check(equal(orders(layout), orders(previous.layouts[name])), "focus/visibility changed " .. name .. " order")
      end
    end
    if ok and event.type == "MoveFocusedToOther" then
      check(not equal(orders(previous.layouts.columns), orders(current.layouts.columns)), "accepted move did not move")
    end

    local old, request = desired(before), desired(after)
    if event.type == "ActualFocusChanged" and old.pending then
      if old.targetId == event.id then
        check(not request.pending and manager.focus.actualWindow.id == event.id, "matching focus did not confirm")
      else
        check(equal(old, request) and equal(previous, current), "stale focus overwrote pending selection")
      end
    end
    local frames, focus = {}, nil
    for _, intent in ipairs(intents) do
      local id = intent.windowId
      check(intent.displayId == DISPLAY and intent.spaceId == SPACE, "wrong intent scope")
      check(available(manager.windows[id]), "intent for unavailable/nonmember ID: " .. tostring(id))
      if intent.kind == "frame" then
        check(not frames[id], "duplicate frame for " .. id)
        frames[id] = intent.frame
      else
        check(intent.kind == "focus" and not focus and request.pending and request.targetId == id
          and request.generation > old.generation and intent.generation == request.generation,
          "unexpected or stale focus intent")
        focus = id
      end
    end
    if request.pending and request.generation > old.generation and available(manager.windows[request.targetId]) then
      check(focus == request.targetId, "missing focus intent for new pending target " .. request.targetId)
    end
    if next(frames) or event.type == "Reflow" or ok and event.type == "MoveFocusedToOther" then
      for _, id in ipairs(ids) do
        check((frames[id] ~= nil) == available(manager.windows[id]), "frame coverage differs for " .. id)
      end
    end
    return after, frames, focus
  end
  return core, send, ids
end

local ACTIONS = {
  "WindowReady", "WindowReady", "WindowDestroyed", "ApplicationTerminated", "WindowVisibilityObserved",
  "WindowAbsentFromSnapshot", "WindowMinimized", "WindowRestored", "ApplicationHidden", "ApplicationUnhidden",
  "WindowEnteredNativeFullscreen", "WindowExitedNativeFullscreen", "ActualFocusChanged", "confirm", "popup",
  "CycleLayout", "FocusNext", "FocusPrevious", "FocusLeftGroup", "FocusRightGroup", "MoveFocusedToOther",
  "SwapGroups", "ResizeRatio", "ResetRatio", "Reflow",
}
local COLUMN_COMMAND = { FocusLeftGroup = true, FocusRightGroup = true, MoveFocusedToOther = true,
  SwapGroups = true, ResizeRatio = true, ResetRatio = true }
local WINDOW_EVENT = { WindowDestroyed = true, WindowVisibilityObserved = true, WindowAbsentFromSnapshot = true,
  WindowMinimized = true, WindowRestored = true, WindowEnteredNativeFullscreen = true, WindowExitedNativeFullscreen = true }

local function generated(seed)
  local value = seed
  local function random(limit)
    value = value * 48271 % 2147483647
    return value % limit + 1
  end
  local core, send, ids = sequence(seed)
  for _ = 1, 240 do
    local state = core:state()
    local kind = ACTIONS[random(#ACTIONS)]
    local id = ids[random(math.max(1, #ids))] or "w" .. random(7)
    local pid = random(3)
    local event = { type = kind }
    if WINDOW_EVENT[kind] then event.id = id end
    if kind:match("^Application") then event.pid = pid end
    if kind == "WindowReady" then
      event = ready(random(2) == 1 and id or "w" .. random(7), pid)
    elseif kind == "WindowVisibilityObserved" then
      event.visible = random(2) == 1
    elseif kind == "ResizeRatio" then
      event.ratio = random(2) == 1 and 0.3 or 0.7
    elseif kind == "MoveFocusedToOther" then
      event.memberId = state.manager.focus.actualWindow.id
      if not available(state.manager.windows[event.memberId]) then event = { type = "Reflow" } end
    elseif kind == "confirm" or kind == "popup" or kind == "ActualFocusChanged" then
      if kind == "confirm" then id = desired(state).targetId elseif kind == "popup" then id = nil end
      event = { type = "ActualFocusChanged", id = available(state.manager.windows[id]) and id or "popup" }
    end
    local unsupported = state.coordinators[SPACE].activeLayoutId == "stack" and COLUMN_COMMAND[event.type]
    send(event, unsupported and "unsupported")
  end
end

return {
  ["FOCUS-004 STACK-002: close without survivor focus history requests the last survivor"] = function()
    for _, survivor in ipairs({ "B", "C" }) do
      local _, send = sequence("close-" .. survivor)
      send(ready("A", 1)); send(ready("B", 2))
      if survivor == "C" then send(ready("C", 3)) end
      local selected = survivor == "C" and "B" or "A"
      -- Replace admission's pending request without confirming any survivor.
      send({ type = "FocusTarget", windowId = selected })
      send({ type = "ActualFocusChanged", id = selected })
      local state, _, target = send({ type = "WindowDestroyed", id = selected })
      assert(target == survivor and desired(state).pending and desired(state).targetId == survivor)
    end
  end,

  ["STATE-002 STATE-004 STATE-006 STATE-008 WIN-002 WIN-004 WIN-005 FOCUS-006: seeded Core sequences"] = function()
    for _, seed in ipairs({ 104729, 271828, 314159, 987643 }) do generated(seed) end
  end,

  ["FOCUS-006 COL-004 COL-006: confirm, reject, refill, and normalize through Core"] = function()
    local _, send = sequence("refill")
    local function focus(id) return send({ type = "ActualFocusChanged", id = id }) end
    local function columns(state, left, right)
      assert(equal(orders(state.coordinators[SPACE].layouts.columns), { left, right }), "wrong column assignments")
    end
    send(ready("A", 1)); focus("A")
    send(ready("B", 2)); focus("B")
    send({ type = "CycleLayout" })
    local pending, _, request = send(ready("C", 3))
    columns(pending, { "A" }, { "B", "C" })
    assert(request == "C" and desired(pending).pending and pending.manager.focus.actualWindow.id == "B")
    assert(desired(focus("B")).pending)
    assert(not desired(focus("C")).pending)
    focus("B"); focus("A") -- Confirm the retained destination top before moving A.

    send({ type = "WindowMinimized", id = "C" })
    send({ type = "ApplicationHidden", pid = 3 })
    local restoredWhileHidden, stillHidden = send({ type = "WindowRestored", id = "C" })
    assert(not restoredWhileHidden.manager.windows.C.lifecycle.minimized
      and restoredWhileHidden.manager.windows.C.lifecycle.appHidden and not stillHidden.C)
    local move = { type = "MoveFocusedToOther", memberId = "A" }
    local rejected = send(move, "no-eligible-replacement")
    columns(rejected, { "A" }, { "B", "C" })
    send({ type = "ApplicationUnhidden", pid = 3 })
    local moved, frames, target = send(move)
    columns(moved, { "C" }, { "A", "B" })
    assert(target == "A" and desired(moved).pending)
    assert(frames.C and frames.C.x == 10 and frames.A and frames.A.x == 610 and equal(frames.A, frames.B),
      "move did not emit the refilled split")
    focus("A")

    local normalized, visible, recovery = send({ type = "WindowMinimized", id = "C" })
    columns(normalized, { "C", "A" }, { "B" })
    assert(normalized.manager.windows.C.lifecycle.minimized and not visible.C and not recovery)
    assert(visible.A.x == 10 and visible.B.x == 610)
    local restored, all = send({ type = "WindowRestored", id = "C" })
    columns(restored, { "C", "A" }, { "B" })
    assert(all.C and equal(all.C, all.A))
  end,
}
