-- Runtime composition for retained regular Spaces and current keyboard scope.
local Context = require("lib.macos.context")
local Core = require("lib.core")
local Stack = require("lib.layouts.stack")
local Columns = require("lib.layouts.columns")
local Model = require("lib.model")
local Runtime = require("lib.runtime")
local WorkspaceSwitch = require("lib.workspace_switch")
local Spaces = require("lib.macos.spaces")
local Chooser = require("lib.macos.chooser")

local Desktop = {}

function Desktop.exitMode(spoon)
  local mode = spoon.columnMode
  if not mode then return end
  spoon.columnMode = nil
  if mode.popup then mode.popup:stop() end
  for _, key in ipairs(mode.keys) do key:delete() end
  spoon:_publishBar()
end

local function enterMode(spoon, core, label)
  local mode = { label = label, core = core, displayId = spoon.keyboardContext.displayId, spaceId = spoon.keyboardContext.nativeSpaceId, keys = {} }
  local function bind(name, press)
    mode.keys[#mode.keys + 1] = assert(hs.hotkey.bind({}, name, function()
      if spoon.columnMode == mode then return press() end
    end))
  end
  spoon.columnMode = mode
  local ok, err = pcall(function()
    if label == "LAYOUT" then
      mode.popup = Chooser.new(hs, {
        {text="Stack", layoutId="stack"}, {text="Two columns", layoutId="columns"},
        {text="Three columns", layoutId="threeColumns"},
      }, function(choice)
        if spoon.columnMode == mode then
          Desktop.localCommand(spoon, {type="ActivateLayout", layoutId=choice.layoutId}, mode)
        end
        return true
      end, function() if spoon.columnMode == mode then Desktop.exitMode(spoon) end end)
      mode.popup.chooser:placeholderText("Choose a layout")
      mode.popup:show()
      return
    end
    bind("escape", function() Desktop.exitMode(spoon) end)
    local function command(key, kind, delta)
      bind(key, function() return Desktop.localCommand(spoon, { type = kind, delta = delta }, mode) end)
    end
    if label == "DESKTOP" then
      for digit = 1, 9 do
        bind(tostring(digit), function() return Desktop.localCommand(spoon, {type="SendToRegularPosition", position=digit}, mode) end)
      end
      command("d", "CreateRegularDesktop")
      command("n", "SendToNewDesktop")
      command("k", "DeleteEmptyDesktop")
    elseif label == "RESIZE" then
      command("h", "ResizeRatioDelta", -.05)
      command("l", "ResizeRatioDelta", .05)
      command("=", "ResetRatio")
    elseif label == "SWAP" then
      command("h", "SwapGroups", -1)
      command("l", "SwapGroups", 1)
      command("g", "SwapGroups")
    else
      command("h", "MoveFocusedToOther", -1)
      command("l", "MoveFocusedToOther", 1)
    end
  end)
  if not ok then Desktop.exitMode(spoon); return false, err end
  spoon:_publishBar()
  return true
end

local function snapshot(spoon)
  return Context.snapshot(hs, spoon.config.builtInDisplayUUID)
end

local function workspaceFact(spoon, context, operationScope)
  spoon.workspaceRevision = spoon.workspaceRevision + 1
  local displays = {}
  for id, display in pairs(context.byDisplay) do
    displays[id] = { displayId = id, nativeSpaceId = display.nativeSpaceId, nativeSpaceType = display.nativeSpaceType,
      regularSpaceIds = display.regularSpaceIds, fullSpaceIds = display.fullSpaceIds }
  end
  local fact = displays[context.displayOrder[1]]
  local result = { type = (operationScope and operationScope.workspaceEventType) or "RegularTopologyObserved",
    displays = displays, displayOrder = context.displayOrder, revision = spoon.workspaceRevision, operationScope = operationScope }
  for key, value in pairs(fact) do result[key] = value end
  return result
end

local function activeOperation(spoon)
  return spoon.workspace and spoon.workspace:state().switch.inFlight
end

function Desktop.coreForSpace(spoon, spaceId)
  local core = spoon.cores and spoon.cores[spaceId]
  local context = spoon.topologyCurrent and spoon.context
  local display = context and context.byDisplay[context.bySpace[spaceId]]
  if not display then return end
  local regular = false
  for _, id in ipairs(display.regularSpaceIds) do if id == spaceId then regular = true; break end end
  if not regular then return end
  if core then return core end
  local gap = spoon.config.columnGap
  core = Core.new({ displayId = display.displayId, regularSpaceId = spaceId, workArea = display.workArea,
    layoutDependencies = { activeLayoutId = "stack", layoutIds = { "stack", "columns", "threeColumns" }, registry = { stack = Stack, columns = Columns, threeColumns = Columns },
      layoutConfigs = { stack = { columnGap = gap }, threeColumns = { maxColumns = 3, minRatio = .30, maxRatio = .70, defaultRatio = .5, columnGap = gap },
        columns = { minRatio = .30, maxRatio = .70, defaultRatio = .5, columnGap = gap } } },
    observeIntents = function(intents, version) spoon:_observeCoreIntents(core, intents, version) end })
  spoon.cores[spaceId] = core
  return core
end

local function retire(spoon, spaceId, core)
  local windows = {}
  for _, window in pairs(core:state().manager.windows) do windows[#windows + 1] = window end
  spoon.focusHistory:invalidateSpace(spaceId, windows)
  spoon:_submitCore(core, { type = "FocusRequestCancelled", spaceId = spaceId })
  spoon.cores[spaceId] = nil
  if spoon.core == core then spoon.core = nil end
  if spoon.windowChooser then spoon.windowChooser:refresh() end
end

local function hostContext(spoon)
  local topology = spoon.topologyCurrent and spoon.context
  local result = { byDisplay = topology and topology.byDisplay or {}, bySpace = topology and topology.bySpace or {},
    displayOrder = topology and topology.displayOrder or {} }
  for key, value in pairs(spoon.keyboardContext or {}) do result[key] = value end
  return result
end

function Desktop.refreshKeyboard(spoon, refreshHost)
  local current = spoon.keyboardContext
  local context = Context.keyboard(hs, spoon.topologyCurrent and spoon.context)
  if spoon.columnMode and (not context or context.nativeSpaceId ~= spoon.columnMode.spaceId or context.displayId ~= spoon.columnMode.displayId) then
    Desktop.exitMode(spoon)
  end
  if not context then
    -- Withhold local authority, but an unknown sample is not a departure.
    -- Keep pending focus and the last confirmed scope for the next positive read.
    spoon.keyboardContext, spoon.core, spoon.suspended = nil, nil, false
    if spoon.host and (current or refreshHost) then spoon.host:setContext(hostContext(spoon)) end
    return false
  end
  local before = spoon.lastKeyboardContext
  local oldCore = before and before.regularSpaceId and spoon.cores[before.regularSpaceId] or spoon.core
  local core = context.regularSpaceId and spoon:_coreForSpace(context.regularSpaceId)
  local changed = not before or before.nativeSpaceId ~= context.nativeSpaceId or before.displayId ~= context.displayId
  local suspended = context.regularSpaceId == nil
  spoon.lastKeyboardContext, spoon.keyboardContext = context, context
  spoon.core, spoon.suspended = core or (suspended and oldCore or nil), suspended
  if changed and oldCore then
    local pending = spoon.focusHistory:pending()
    local window
    if pending then local _; _, window = spoon:_coreForManagedWindow(pending.windowId) end
    if pending and pending.spaceId == oldCore.spaceId and not (window and window.lifecycle.nativeFullscreen) then
      spoon:_stopManagedFocusTimer()
      spoon.focusHistory:cancel()
    end
    spoon:_submitCore(oldCore, { type = "FocusRequestCancelled", spaceId = oldCore.spaceId })
  end
  if spoon.host and (not current or changed or refreshHost) then spoon.host:setContext(hostContext(spoon)) end
  local workspace = spoon.workspace and spoon.workspace:state()
  if workspace and not workspace.switch.inFlight and workspace.keyboardConfirmedSpaceId ~= context.nativeSpaceId
    and Context.missionControlDismissed(hs) then
    assert(spoon.workspace:submit({ type = "KeyboardDesktopObserved", spaceId = context.nativeSpaceId }))
  end
  return changed
end

function Desktop.begin(spoon, context)
  spoon.cores, spoon.workspaceRevision = {}, 0
  spoon.workspace = Runtime.new({ initialState = WorkspaceSwitch.initial(workspaceFact(spoon, context)),
    reduce = WorkspaceSwitch.reduce, validate = WorkspaceSwitch.validate, deriveIntents = WorkspaceSwitch.deriveIntents,
    observeIntents = function(intents)
      if spoon.effectBatch then spoon.effectBatch[#spoon.effectBatch + 1] = { workspace = true, intents = intents } end
    end })
  spoon.spaces = Spaces.new(hs, { current = function() return activeOperation(spoon) end,
    snapshot = function()
      local topology, op = snapshot(spoon), activeOperation(spoon)
      local scope = op and topology.byDisplay[op.displayId]
      if not scope then return topology end
      local observed = { topology = topology }
      for key, value in pairs(scope) do observed[key] = value end
      return observed
    end,
    contextChanged = function(observation) return Desktop.change(spoon, observation.topology or observation) end,
    submit = function(event)
      if spoon.workspace then spoon:_withEffectBatch(function() assert(spoon.workspace:submit(event)) end) end
    end })
  spoon.context, spoon.topologyCurrent = context, true
  Desktop.refreshKeyboard(spoon)
  spoon:_startHost(hostContext(spoon))
end

function Desktop.change(spoon, context)
  return spoon:_withEffectBatch(function()
    if not context then
      spoon.topologyCurrent = false
      Desktop.refreshKeyboard(spoon, true)
      return
    end
    local before = spoon.context
    local op = activeOperation(spoon)
    local scope = op and context.byDisplay[op.displayId]
    local keyboard = Context.keyboard(hs, context)
    -- A pressed thumbnail can appear on one display without getting keyboard
    -- focus. Never let a visibility-only callback settle the native operation.
    if scope and (op.phase ~= "pressed" or scope.nativeSpaceId ~= op.destinationId
      or (keyboard and keyboard.nativeSpaceId == op.destinationId and Context.missionControlDismissed(hs))) then
      scope = spoon.spaces:observe(scope)
    end
    if spoon.workspace then assert(spoon.workspace:submit(workspaceFact(spoon, context, scope))) end
    spoon.context, spoon.topologyCurrent = context, true
    for id, core in pairs(spoon.cores) do
      local old = core:displayId()
      local owner = context.bySpace[id]
      if owner and owner ~= old then
        spoon:_submitCore(core, { type = "SpaceDisplayChanged", spaceId = id, displayId = owner })
      elseif not owner and context.byDisplay[old] then
        retire(spoon, id, core)
      end -- A disconnected display alone is not destruction evidence.
    end
    local reflow, activated = {}, false
    for id, display in pairs(context.byDisplay) do
      local prior = before and before.byDisplay[id]
      local core = display.regularSpaceId and spoon:_coreForSpace(display.regularSpaceId)
      if core then
        local arrived = not prior or prior.regularSpaceId ~= display.regularSpaceId
        local resized = core:setWorkArea(display.workArea)
        if arrived then activated = true end
        if arrived or resized then reflow[core] = arrived and "Synchronize" or "Reflow" end
      end
    end
    local changed = Desktop.refreshKeyboard(spoon, true)
    -- A surviving display can keep the same active Desktop while macOS
    -- redistributes individual windows, including windows on inactive Spaces.
    local screensChanged = before and #before.displayOrder ~= #context.displayOrder
    for id in pairs(before and before.byDisplay or {}) do
      if not context.byDisplay[id] then screensChanged = true; break end
    end
    if screensChanged then spoon.host:reconcileDisplayOwners() end
    if activated or screensChanged then spoon.windows:discover() end
    -- Joining a relocated member can select its column even when the keyboard
    -- Desktop and focused window stayed put. Reobserve after rediscovery.
    if activated or changed or screensChanged then spoon.host:observeFocus() end
    for core, command in pairs(reflow) do core:submit({ type = command }) end
    spoon:_publishBar()
    local pending = spoon.focusHistory:pending()
    local core = spoon.core
    -- A visible chooser request already dispatches exact focus. A keyboard
    -- transfer is not permission to replay it via the Space-changing route.
    if changed and not spoon.suspended and core and pending and not pending.visibleLease
      and pending.spaceId == core.spaceId and spoon:_targetIsManaged(pending) then
      core:submit({ type = "FocusTarget", windowId = pending.windowId })
    end
  end)
end

function Desktop.resnapshot(spoon)
  local ok, context = pcall(snapshot, spoon)
  return Desktop.change(spoon, ok and context or nil)
end

function Desktop.observeFocus(spoon)
  Desktop.refreshKeyboard(spoon)
  local op = activeOperation(spoon)
  if op and op.phase == "pressed" and spoon.keyboardContext and spoon.keyboardContext.nativeSpaceId == op.destinationId then
    Desktop.resnapshot(spoon)
  end
end

function Desktop.handoff(spoon, destinationId)
  if spoon.visibleHandoff then return false, "screen-switch-pending" end
  local ok, topology = pcall(snapshot, spoon)
  local source = ok and Context.keyboard(hs, topology)
  if not source or not Context.missionControlDismissed(hs) then return false, "keyboard-desktop-uncertain" end
  local destination = destinationId and topology.byDisplay[topology.bySpace[destinationId]]
  if not destinationId then
    for i, id in ipairs(topology.displayOrder) do
      if id == source.displayId and #topology.displayOrder > 1 then
        destination = topology.byDisplay[topology.displayOrder[i % #topology.displayOrder + 1]]
        break
      end
    end
  end
  if not destination or not destination.regularSpaceId or (destinationId and destination.regularSpaceId ~= destinationId) then
    return false, "no-visible-regular-destination"
  end
  if destination.displayId == source.displayId then return true end
  local core = spoon:_coreForSpace(destination.regularSpaceId)
  if not core or core:displayId() ~= destination.displayId then return false, "screen-target-uncertain" end
  local id = core:preferredWindowId()
  local target = id and spoon.handleRegistry:target(id)
  if id and (not target or not target.lease or target.spaceId ~= destination.regularSpaceId or not spoon.handleRegistry:resolve(target)) then
    return false, "screen-target-uncertain"
  end
  if target then target.displayId = destination.displayId end
  spoon:_cancelManagedFocus()
  local token = {}
  spoon.visibleHandoff = token
  local function authorized()
    if not spoon.started or spoon.visibleHandoff ~= token or spoon.workspace:state().switch.inFlight
      or not Context.missionControlDismissed(hs) then return false end
    local current = snapshot(spoon)
    local keyboard = Context.keyboard(hs, current)
    if not keyboard or keyboard.nativeSpaceId ~= source.nativeSpaceId or keyboard.displayId ~= source.displayId
      or #current.displayOrder ~= #topology.displayOrder then return false end
    for displayId, display in pairs(topology.byDisplay) do
      if not current.byDisplay[displayId] or current.byDisplay[displayId].nativeSpaceId ~= display.nativeSpaceId then return false end
    end
    return not target or (core:preferredWindowId() == id and spoon.handleRegistry:resolve(target) ~= nil)
  end
  local requested, result
  if target then requested, result = pcall(spoon.host.focusVisibleTarget, spoon.host, target, authorized)
  else requested, result = pcall(spoon.host.focusVisibleBackground, spoon.host, destination, authorized) end
  spoon.visibleHandoff = nil
  Desktop.refreshKeyboard(spoon)
  if (requested and result ~= nil and result ~= false)
    or (spoon.keyboardContext and spoon.keyboardContext.nativeSpaceId == destination.regularSpaceId) then return true end
  return false, "screen-focus-unconfirmed"
end

function Desktop.workspaceCommand(spoon, command)
  local op = activeOperation(spoon)
  if op and op.creating then return false, "desktop-creation-pending" end
  if op and command.type == "CreateRegularDesktop" then return false, "desktop-switch-pending" end
  return spoon:_withEffectBatch(function()
    spoon:_cancelManagedFocus()
    Desktop.resnapshot(spoon)
    if not spoon.topologyCurrent then return false, "desktop-topology-uncertain" end
    if command.type == "FocusRelativeRegular"
      and not spoon.context.byDisplay[spoon.config.builtInDisplayUUID] then return false, "built-in-display-disconnected" end
    if command.type == "CreateRegularDesktop" then
      local keyboard = spoon.keyboardContext
      if not keyboard then return false, "keyboard-desktop-uncertain" end
      command = {type=command.type, displayId=keyboard.displayId}
    end
    local state = spoon.workspace:state()
    if not state.switch.inFlight and (command.type == "FocusRegularPosition" or command.type == "FocusPreviousDesktop") then
      local destination = command.type == "FocusRegularPosition" and WorkspaceSwitch.numbered(state, command.position)
        or (command.type == "FocusPreviousDesktop" and WorkspaceSwitch.previous(state))
      local topology = spoon.context
      local display = destination and topology.byDisplay[topology.bySpace[destination]]
      if display and display.regularSpaceId == destination then return Desktop.handoff(spoon, destination) end
    end
    return spoon.workspace:submit(command)
  end)
end

function Desktop.localCommand(spoon, command, mode)
  Desktop.refreshKeyboard(spoon)
  if not spoon.keyboardContext then return false, "keyboard-desktop-uncertain" end
  local core = spoon.core
  if mode and (spoon.columnMode ~= mode or core ~= mode.core or not Context.missionControlDismissed(hs)) then
    Desktop.exitMode(spoon); return false, "column-mode-ended"
  end
  if command.type == "DesktopMode" then return enterMode(spoon, core, "DESKTOP") end
  if mode and mode.label == "DESKTOP" then
    Desktop.exitMode(spoon)
    if command.type == "SendToRegularPosition" and spoon.suspended then return false end
    return spoon:_submitCommand(command)
  end
  if spoon.suspended or not core then return false, "native-fullscreen-has-no-regular-layout" end
  if command.type == "ChooseLayout" then return enterMode(spoon, core, "LAYOUT") end
  if mode and command.type == "ActivateLayout" then Desktop.exitMode(spoon) end
  if command.type == "ResizeModeOrReflow" then
    local _, layout = core:status()
    if layout == "columns" or layout == "threeColumns" then return enterMode(spoon, core, "RESIZE") end
    command = { type = "Reflow" }
  end
  local swap = command.type == "SwapGroups" and select(2, core:status()) == "threeColumns"
  if swap or command.type == "MoveFocusedToOther" then
    local actual = spoon.actualPresentation or {}
    local lease = spoon.host and spoon.host:focusedManagedLease(actual.id, actual.presentationResource)
    local owner, window
    if lease then owner, window = spoon:_coreForManagedWindow(actual.id, lease) end
    if owner ~= core or not window or not Model.isAvailable(window) then return false, "actual-focus-is-not-managed" end
    if swap and not mode then return enterMode(spoon, core, "SWAP") end
    if not swap and not command.delta then
      local _, layout = core:status()
      if layout == "threeColumns" then return enterMode(spoon, core, "MOVE") end
    end
    return spoon:_withEffectBatch(function()
      local accepted, reason = core:submit({ type = command.type, memberId = window.id, delta = command.delta, keyboardLocal = true })
      if accepted then
        spoon:_clearPreviousHandoff()
        local pending = spoon.focusHistory:pending()
        if pending and pending.provisionalPid then spoon:_cancelManagedFocus(core) end
      end
      return accepted, reason
    end)
  end
  return spoon:_withEffectBatch(function()
    local pending = spoon.focusHistory:pending()
    if pending and pending.provisionalPid then spoon:_cancelManagedFocus() end
    local localCommand = { keyboardLocal = true }
    for key, value in pairs(command) do localCommand[key] = value end
    localCommand.keyboardLocal = true
    local candidates = core:groupFocusCandidates(command.type)
    if candidates then localCommand.visibleWindowId = spoon.host:visibleGroupTop(core.spaceId, candidates) end
    local accepted, reason = core:submit(localCommand)
    if accepted and (command.type == "CycleLayout" or command.type == "ActivateLayout") then
      spoon:_settleGeometry(core)
    end
    return accepted, reason
  end)
end

return Desktop
