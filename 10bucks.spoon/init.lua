local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("(.*/)")
if root then package.path = root .. "?.lua;" .. root .. "?/init.lua;" .. package.path end

local Config = require("lib.config")
local Rules = require("lib.rules")
local Spawn = require("lib.macos.spawn")
local Send = require("lib.macos.send_window")
local DeleteDesktop = require("lib.macos.delete_desktop")
local Desktop = require("lib.desktop_scope")
local Context = require("lib.macos.context")
local Host = require("lib.macos.window_host")
local Windows = require("lib.macos.windows")
local Bindings = require("lib.bindings")
local CanaryInstrumentation = require("lib.macos.canary_instrumentation")
local FocusHistory = require("lib.focus_history")
local HandleRegistry = require("lib.macos.handle_registry")
local Model = require("lib.model")
local Bar = require("lib.bar")
local DisplayBars = require("lib.macos.display_bars")
local WindowChooser = require("lib.window_chooser")
local NativeChooser = require("lib.macos.chooser")

local Tenbucks = {}
Tenbucks.__index = Tenbucks
Tenbucks.name = "10bucks"
Tenbucks.version = "0.2.1"
Tenbucks.defaultHotkeys = Config.defaults.hotkeys

function Tenbucks.new(nativeValidity, nativeDiscovery, exactWindowFocus)
  return setmetatable({ nativeValidity = nativeValidity, nativeDiscovery = nativeDiscovery, exactWindowFocus = exactWindowFocus, hotkeyBindings = {}, getenv = os.getenv,
    focusHistory = FocusHistory.new(), chooserRows = {}, appIcons = {}, actualPresentation = {}, handleRegistry = HandleRegistry.new() }, Tenbucks):configure({})
end

function Tenbucks:_record(kind)
  if self.instrumentation then self.instrumentation:record(kind) end
end

function Tenbucks:canaryStatus()
  if not self.instrumentation then return nil end
  local result = self.instrumentation:status()
  result.started, result.suspended = self.started == true, self.suspended == true
  result.activeTimers = self.bar and self.bar:timerCount() or 0
  result.memberCount, result.version = 0, self.core and self.core:version() or 0
  if self.core then
    local state = self.core:state()
    local space = state.manager.spaces[self.core.spaceId]
    result.memberCount = space and #space.memberIds or 0
  end
  return result
end

function Tenbucks:canaryExport()
  return self.instrumentation and self.instrumentation:export() or nil
end
function Tenbucks:configure(options) assert(not self.started, "Stop 10bucks before changing configuration"); self.config = Config.build(options); return self end
function Tenbucks:configureFile(path)
  assert(not self.started, "Stop 10bucks before changing configuration")
  if path == nil then
    local xdg, home = self.getenv("XDG_CONFIG_HOME"), self.getenv("HOME")
    if xdg and xdg ~= "" then path = xdg .. "/10bucks/config.lua"
    else
      if not home or home == "" then error("10bucks config: XDG_CONFIG_HOME or HOME must be set", 0) end
      path = home .. "/.config/10bucks/config.lua"
    end
  end
  return self:configure(Config.loadFile(path))
end

local function readBattery()
  -- Missing capacities return nil; an empty power-source list can also raise.
  local ok, percentage = pcall(function() return hs.battery and hs.battery.percentage() end)
  local chargingOK, charging = pcall(function() return hs.battery and hs.battery.isCharging() end)
  return ok and percentage or nil, chargingOK and charging == true
end

-- Native presentation resources only. Cache misses as well as images across
-- both surfaces so title changes and chooser typing never repeat a lookup.
function Tenbucks:_cacheAppIcon(id)
  if type(id) == "string" and id ~= "" and self.appIcons[id] == nil then
    self.appIcons[id] = hs.image and hs.image.imageFromAppBundle(id) or false
  end
end

function Tenbucks:_updateActualPresentation(event)
  local spaceId
  if event.type == "ActualFocusChanged" and event.id and self.keyboardContext and self.host then
    local owners = self.host:spaceOwners(event.id)
    for _, space in ipairs(type(owners) == "table" and owners or {}) do
      if space == self.keyboardContext.nativeSpaceId then spaceId = space; break end
    end
  end
  self.actualPresentation = Bar.reduceActual(self.actualPresentation, event, spaceId)
  if event.type == "ActualFocusChanged" then self:_cacheAppIcon(self.actualPresentation.bundleID) end
end

function Tenbucks:_publishBar()
  if not self.bar or not self.context then return end
  self.bar:present(self.context,self.cores,self.actualPresentation,self.appIcons,hs.timer.secondsSinceEpoch(),
    self.darkAppearance,self.batteryPercentage,self.batteryCharging,self.columnMode)
end

function Tenbucks:_stopObservers()
  if self.windows then self.windows:stop() end
  if self.host then self.host:stop() end
  self.host, self.windows, self.effectBatch = nil, nil, nil
end

-- WindowServer can finish moving/resizing after the admission/layout batch.
-- Verify once after that boundary; never wait for focus or poll for drift.
function Tenbucks:_settleGeometry(core)
  if not self:_coreCanExecute(core) then return end
  self.geometryChecks = self.geometryChecks or {}
  local checks = self.geometryChecks
  if checks[core] then checks[core]:stop() end
  local timer
  timer = hs.timer.doAfter(.25, function()
    if checks[core] ~= timer then return end
    checks[core] = nil
    if self.started and self:_coreCanExecute(core) then core:submit({ type = "Reflow" }) end
  end)
  checks[core] = timer
end

function Tenbucks:_stopScope()
  for core,timer in pairs(self.geometryChecks or {}) do timer:stop(); self.geometryChecks[core] = nil end
  self:_stopObservers()
  self.context, self.keyboardContext, self.lastKeyboardContext = nil, nil, nil
  self.core, self.cores, self.suspended = nil, nil, false
  self.topologyCurrent = false
end

function Tenbucks:_observeCoreIntents(core, intents, version)
  if version > (self.canaryObservedVersion or 0) then
    self.canaryObservedVersion = version
    self:_record("reducerCommitVersions")
  end
  local entry = { core = core, intents = intents, version = version }
  if self.effectBatch then self.effectBatch[#self.effectBatch + 1] = entry
  else self:_flushCoreIntents({ entry }) end
end

function Tenbucks:_coreCanExecute(core)
  local display = self.topologyCurrent and self.context.byDisplay[core:displayId()]
  return display and display.regularSpaceId == core.spaceId and self.cores[core.spaceId] == core and self.host and self.windows
end

function Tenbucks:_scopedIntents(intents, core)
  local scoped = {}
  for _, intent in ipairs(intents) do
    local desired = core and core:state().manager.focus.desiredBySpace[core.spaceId]
    local current = intent.kind ~= "focus" or (desired and desired.pending
      and desired.targetId == intent.windowId and desired.generation == intent.generation)
    local window = core and core:state().manager.windows[intent.windowId]
    -- Fullscreen global requests use the direct exact-handle effect below;
    -- saved regular Core intents must not issue a second effect behind it.
    if current and intent.displayId == core:displayId()
      and not (intent.kind == "focus" and (core ~= self.core or self.suspended or (window and window.lifecycle.nativeFullscreen))) then
      local target = self.handleRegistry:target(intent.windowId, intent.visibleLease)
      local copy = {}; for key, value in pairs(intent) do copy[key] = value end
      if target and target.spaceId == copy.spaceId and self.handleRegistry:resolve(target) then copy.lease = target.lease end
      scoped[#scoped + 1] = copy
    end
  end
  return scoped
end

function Tenbucks:_flushCoreIntents(entries)
  -- Core reducers, global focus confirmation, and route updates all commit
  -- before the first native request. Stale/inactive batches own neither.
  for _, entry in ipairs(entries) do
    if self:_coreCanExecute(entry.core) then
      for _, intent in ipairs(self:_scopedIntents(entry.intents, entry.core)) do
        if intent.kind == "focus" then
          if intent.lease then self:_requestManagedFocus(intent)
          else
            self:_submitCore(entry.core, { type = "FocusRequestCancelled", spaceId = intent.spaceId })
            entry.focusRefused = true
          end
        end
      end
    end
  end
  local success = true
  for _, entry in ipairs(entries) do
    if self:_coreCanExecute(entry.core) then
      self:_publishBar()
      if entry.focusRefused then success = false end
      local attemptedFocus, timer = nil, self.managedFocusTimer
      local function current(intent)
        if not intent.lease or not self:_coreCanExecute(entry.core) or intent.displayId ~= entry.core:displayId() then return false end
        if intent.kind == "focus" then
          if entry.core ~= self.core or self.suspended then return false end
          local desired = entry.core:state().manager.focus.desiredBySpace[entry.core.spaceId]
          local pending = self.focusHistory:pending()
          return timer and self.managedFocusTimer == timer and desired.pending and desired.targetId == intent.windowId and desired.generation == intent.generation
            and pending and pending.windowId == intent.windowId and pending.spaceId == intent.spaceId
        end
        return intent.kind ~= "frame" or entry.core:frameIsCurrent(intent)
      end
      local executed = self.host:execute(self:_scopedIntents(entry.intents, entry.core), function(intent)
        if not current(intent) then return false end
        if intent.kind == "focus" then attemptedFocus = intent end
        return true
      end, function() return Context.missionControlDismissed(hs) end)
      if executed == false then
        -- A native callback may already have committed a newer request.
        if attemptedFocus and current(attemptedFocus) then self:_cancelManagedFocus() end
        success = false
      end
    end
  end
  return success
end

function Tenbucks:_withEffectBatch(work)
  local parent, batch = self.effectBatch, {}
  self.effectBatch = batch
  local ok, first, second = pcall(work)
  self.effectBatch = parent
  if not ok then error(first, 0) end
  if parent then
    for _, entry in ipairs(batch) do parent[#parent + 1] = entry end
  else
    self.effectBatch = batch
    local focusFailed = false
    local flushed, flushError = pcall(function()
    while #batch > 0 do
    local pending = batch; batch = {}; self.effectBatch = batch
    local cores, workspace = {}, {}
    for _, entry in ipairs(pending) do
      if entry.workspace then workspace[#workspace + 1] = entry else cores[#cores + 1] = entry end
    end
    if self:_flushCoreIntents(cores) == false then focusFailed = true end
    for _, entry in ipairs(workspace) do
      for _, intent in ipairs(entry.intents) do
        if self.spaces and self.workspace then
          if intent.kind == "resnapshotRegularTopology" then
            Desktop.resnapshot(self)
          elseif intent.kind ~= "RegularSpaceRemoved" then
            local op = self.workspace:state().switch.inFlight
            if intent.kind == "cancelRegularSwitch" or (op and not op.invalidated and op.generation == intent.generation) then
              self.spaces:execute(intent)
            end
          end
        end
      end
    end
    end
    end)
    self.effectBatch = nil
    if not flushed then
      local op = self.workspace and self.workspace:state().switch.inFlight
      if op and self.spaces and not self.spaces.operation then
        self.workspace:submit({ type = "RegularSwitchFailed", generation = op.generation,
          sourceId = op.sourceId, sourceType = op.sourceType, destinationId = op.destinationId })
      end
      error(flushError, 0)
    end
    if focusFailed and first == true then return false, "managed-focus-failed" end
  end
  return first, second
end

function Tenbucks:_submitCore(core, event)
  event.focusAuthority = core == self.core and self.topologyCurrent and not self.suspended
  event.keyboardLocal = true
  local accepted, failure = core:submit(event)
  if not accepted then error(failure, 0) end
end

Tenbucks._coreForSpace = Desktop.coreForSpace

function Tenbucks:_targetIsManaged(target)
  if not target then return false end
  local core = self.cores and self.cores[target.spaceId]
  local owner, uncertain = self.focusHistory:unplacedOwner(target.windowId)
  return not uncertain and (owner == target.spaceId or (core ~= nil and core:hasPlacedWindow(target.windowId)))
    and self.handleRegistry:resolve(target) ~= nil
end

-- A managed focus callback can arrive before the host's Space watcher. Route
-- it by retained membership rather than the host that happened to receive it.
function Tenbucks:_coreForManagedWindow(windowId, lease)
  local target = self.handleRegistry:target(windowId, lease)
  local core = target and self.cores and self.cores[target.spaceId]
  local window = core and core:state().manager.windows[windowId]
  if window then return core, window, target end
  if target then
    for _, retained in pairs(self.cores or {}) do
      local member = retained:state().manager.windows[windowId]
      if member and member.lifecycle.nativeFullscreen then
        return retained, member, { windowId = windowId, spaceId = retained.spaceId, lease = target.lease }
      end
    end
  end
end

function Tenbucks:_updateChooser(event)
  if event.type == "Upsert" then self:_cacheAppIcon(event.row.bundleID) end
  self.chooserRows = WindowChooser.reduce(self.chooserRows, event)
  if self.windowChooser then self.windowChooser:refresh() end
end

function Tenbucks:_provisionalRow(target)
  for _, row in ipairs(self.chooserRows) do
    if row.provisional and row.windowId == target.windowId and row.lease == target.lease then return row end
  end
end

function Tenbucks:_cacheReady(event)
  local route = self.handleRegistry:target(event.id, event.resource)
  if route and (type(route.lease) == "number" or type(route.lease) == "string") and self:_targetIsManaged(route) then
    self:_updateChooser({ type = "Upsert", row = { windowId = event.id, lease = route.lease,
      pid = event.application.pid, bundleID = event.application.bundleID, text = event.title or "", subText = event.application.name or "" } })
  end
end

function Tenbucks:_afterCoreEvent(event, eventCore)
  if event.type == "WindowDestroyed" then
    self.focusHistory:remove(event.id)
    if not self.focusHistory:pending() then self:_stopManagedFocusTimer() end
  elseif event.type == "ActualFocusChanged" then
    local window = eventCore and eventCore:state().manager.windows[event.id]
    local unplaced = self.focusHistory:unplacedTarget(event.id)
    local target = (unplaced and not unplaced.uncertain and unplaced.target)
      or (window and { windowId = event.id, spaceId = window.placementSpaceId })
    if target and self:_targetIsManaged(target) then
      self.focusHistory:observe(target)
      if not self.focusHistory:pending() then self:_stopManagedFocusTimer() end
      local handoff = self.previousHandoff
      if handoff and self.keyboardContext and self.keyboardContext.regularSpaceId == target.spaceId then
        self:_clearPreviousHandoff()
        if event.applicationPid == handoff.pid and not self.focusHistory:pending()
          and self:_targetIsManaged(handoff.source) then self:_focusManagedTarget(handoff.source) end
      end
    end
  end
end

function Tenbucks:_submitEvent(event, handle)
  return self:_withEffectBatch(function() return self:_deliverEvent(event, handle) end)
end

function Tenbucks:_deliverEvent(event, handle)
  if event.type == "ActualFocusChanged" then
    Desktop.observeFocus(self)
    if self.spawn then Spawn.focusObserved(self,hs,event) end
  end
  if event.tabOwners then
    local checked = {}
    for id, fact in pairs(event.tabOwners) do
      if self.handleRegistry:matches(id, fact.lease) then checked[id] = fact end
    end
    event.tabOwners = next(checked) and checked or nil
  end
  -- A stale lifecycle callback cannot route or mutate actual presentation by
  -- an ID alone after its window resource lease ended. Current global focus is
  -- a separate native read and remains presentation-authoritative.
  if event.id and event.resource and event.type ~= "WindowReady" and event.type ~= "ActualFocusChanged"
    and not self.handleRegistry:matches(event.id, event.resource) then
    -- Excluded lifetime events retire observation decisions, never enter Core.
    self:_publishBar(); return true
  end
  self:_updateActualPresentation(event)
  -- Resize can confirm the native property before it confirms a regular owner.
  -- Only regular WindowReady below restores or relocates the saved slot.
  if event.type == "WindowExitedNativeFullscreen" then self:_publishBar(); return true end
  if event.type == "ActualFocusChanged" and event.id == nil then self:_publishBar(); return true end
  if event.type == "PresentationEnded" then self:_publishBar(); return true end
  -- A title-only presentation observer has no managed window resource. It can
  -- update BAR actual presentation but cannot alias an equal numeric ID into a
  -- retained Core.
  if event.type == "WindowTitleChanged" and event.presentationResource ~= nil and event.resource == nil then
    self:_publishBar(); return true
  end
  if event.type == "ActualFocusChanged" and event.id ~= nil then
    -- A focused conflicting wrapper may share a native ID with a retained
    -- route. BAR may show the current native read, but managed selection/MRU
    -- require that route's exact accepted resource.
    local routed = self.handleRegistry:target(event.id)
    if routed and routed.lease ~= event.resource then self:_publishBar(); return true end
  end

  if event.type == "ApplicationHidden" or event.type == "ApplicationUnhidden" or event.type == "ApplicationTerminated" then
    if event.type ~= "ApplicationUnhidden" then
      local pending = self.focusHistory:pending()
      if pending and pending.provisionalPid == event.pid then self:_cancelManagedFocus() end
    end
    if event.type == "ApplicationHidden" then self:_updateChooser({ type = "HideApplication", pid = event.pid }) end
    if event.type ~= "ApplicationTerminated" then self.focusHistory:observeLifecycle(event) end
    if event.type ~= "ApplicationUnhidden" then
      local pending = self.focusHistory:pending()
      if pending and pending.restoreLease then
        local _, window = self:_coreForManagedWindow(pending.windowId, pending.restoreLease)
        if window and window.application.pid == event.pid then self:_cancelManagedFocus() end
      end
    end
    self:_withEffectBatch(function()
      local removed = {}
      for _, core in pairs(self.cores or {}) do
        if event.type == "ApplicationTerminated" then
          for id, window in pairs(core:state().manager.windows) do if window.application.pid == event.pid then removed[#removed + 1] = id end end
        end
        self:_submitCore(core, event)
      end
      if event.type == "ApplicationTerminated" then
        for _, id in ipairs(removed) do self.focusHistory:remove(id) end
        self.focusHistory:removeApplication(event.pid)
        self.handleRegistry:forgetPid(event.pid, event.resource)
        self:_updateChooser({ type = "RemoveApplication", pid = event.pid })
      end
    end)
    self:_publishBar()
    return true
  end

  if event.type == "WindowMinimized" or event.type == "WindowRestored"
    then
    self.focusHistory:observeLifecycle(event)
  end
  local readyAction = event.decision and event.decision.action or "manage"
  local function readyRouteAllowed()
    local prior = self.handleRegistry:target(event.id)
    if prior and prior.lease ~= event.resource then return false end
    return handle == nil or self.handleRegistry:canRemember(event.id, event.resource)
  end
  local function rememberReady()
    if handle ~= nil and not self.handleRegistry:remember(event.id, event.spaceId, handle, event.application.pid, event.resource, event.appResource) then
      error("current WindowReady route was refused after preflight", 0)
    end
  end
  if event.type == "WindowReady" and readyAction == "provisional" then
    if handle == nil or not readyRouteAllowed() or not self:_coreForSpace(event.spaceId) then return false end
    rememberReady()
    self:_updateChooser({ type = "Upsert", row = { windowId = event.id, lease = event.resource,
      pid = event.application.pid, bundleID = event.application.bundleID, text = event.title or "", subText = event.application.name or "", provisional = true } })
    return true
  end
  if event.type == "ProvisionalUnavailable" or (event.type == "WindowReady" and event.fromProvisional and readyAction == "exclude") then
    local pending = self.focusHistory:pending()
    self:_updateChooser({ type = "RemoveProvisional", windowId = event.id, lease = event.resource })
    if pending and pending.provisionalPid and pending.windowId == event.id and pending.restoreLease == event.resource then
      local timer = self.managedFocusTimer
      if readyAction == "exclude" and timer and pending.spaceId == event.spaceId
        and Rules.allowsRestoredDialog(event.metadata, self.config.rules) then
        local target = self.handleRegistry:target(event.id, event.resource)
        local handle = target and target.spaceId == event.spaceId and self.handleRegistry:resolve(target)
        local function authorized()
          return self.managedFocusTimer == timer and self.handleRegistry:resolve(target) == handle
        end
        if handle then
          local ok, result = pcall(self.host.focus, self.host, handle, event.resource, event.spaceId, false, nil, authorized, true)
          if (not ok or result == nil) and authorized() and hs.alert then
            hs.alert.show("10bucks: The dialog was restored but could not be focused. Visit its desktop to use it.")
          end
        end
      end
      if self.managedFocusTimer == timer then self:_cancelManagedFocus() end
    end
    if readyAction == "exclude" then self.handleRegistry:forget(event.id, nil, event.resource) end
    return true
  end
  if event.type == "WindowReady" and event.metadata and event.metadata.spaceType == "fullscreen" then
    if readyAction ~= "manage" then return true end
    if not readyRouteAllowed() then return false end
    local owner = self:_coreForManagedWindow(event.id, event.resource)
    local pending = self.focusHistory:pending()
    self.focusHistory:registerUnplaced(event)
    local entered = { type = "WindowEnteredNativeFullscreen", id = event.id, resource = event.resource,
      displayId = event.displayId, spaceId = event.spaceId }
    if owner then self:_submitCore(owner, entered) end
    rememberReady()
    if pending and not self.focusHistory:pending() then self:_stopManagedFocusTimer() end
    self.actualPresentation = Bar.reduceActual(self.actualPresentation, entered)
    self:_cacheReady(event)
    self:_publishBar(); return true
  end

  if event.type == "WindowReady" and readyAction == "manage" then
    if not readyRouteAllowed() or not self:_coreForSpace(event.spaceId) then return false end
    self:_withEffectBatch(function()
      local prior, saved, target = self:_coreForManagedWindow(event.id, event.resource)
      local unplaced = self.focusHistory:unplacedTarget(event.id)
      local destination = self:_coreForSpace(event.spaceId)
      if prior and target.spaceId ~= event.spaceId then
        self:_submitCore(prior, { type = "WindowRelocated", id = event.id })
        self.focusHistory:relocate({ windowId = event.id, spaceId = event.spaceId })
        self.focusHistory:promote({ windowId = event.id, spaceId = event.spaceId })
      elseif unplaced then
        self.focusHistory:promote({ windowId = event.id, spaceId = event.spaceId })
      end
      if not destination then return end
      local joined = not destination:hasPlacedWindow(event.id)
      self:_submitCore(destination, event)
      if joined then self:_settleGeometry(destination) end
      if event.metadata and event.metadata.nativeFullscreen == false and (unplaced or (saved and saved.lifecycle.nativeFullscreen)) then
        local exited = { type = "WindowExitedNativeFullscreen", id = event.id, resource = event.resource }
        if prior == destination and saved.lifecycle.nativeFullscreen then self:_submitCore(destination, exited) end
        self.actualPresentation = Bar.reduceActual(self.actualPresentation, exited)
      end
      rememberReady()
      self:_cacheReady(event)
    end)
    self:_publishBar(); return true
  end

  local eventCore = nil
  if event.type == "ActualFocusChanged" then
    local pending = self.focusHistory:pending()
    if pending and (pending.restoreLease or pending.windowId ~= event.id
      or (pending.visibleLease and pending.visibleLease ~= event.resource)) then self:_publishBar(); return true end
    eventCore = self:_coreForManagedWindow(event.id, event.resource) or self.core
  elseif event.id then
    eventCore = self:_coreForManagedWindow(event.id, event.resource)
  end
  if event.type == "WindowDestroyed" then
    self:_withEffectBatch(function()
      if eventCore then self:_submitCore(eventCore, event) end
      self:_afterCoreEvent(event, eventCore)
      self.handleRegistry:forget(event.id, nil, event.resource)
      self:_updateChooser({ type = "Remove", windowId = event.id, lease = event.resource })
    end)
  else
    if eventCore then self:_submitCore(eventCore, event) end
    self:_afterCoreEvent(event, eventCore)
    if event.type == "ActualFocusChanged" and (event.tabGroup or event.tabOwners) and self.windowChooser then
      self.windowChooser:refresh()
    end
    if event.type == "WindowRestored" or event.type == "WindowEnteredNativeFullscreen" then
      self:_updateChooser({ type = "RemoveProvisional", windowId = event.id, lease = event.resource })
    end
    if event.type == "WindowRestored" and eventCore then self:_focusRestoredTarget(event) end
    if event.type == "WindowTitleChanged" and self.handleRegistry:matches(event.id, event.resource) then
      self:_updateChooser({ type = "Title", windowId = event.id, lease = event.resource, title = event.title })
    end
  end
  self:_publishBar()
  return true
end

function Tenbucks:_clearPreviousHandoff()
  if self.previousHandoff then self.previousHandoff.timer:stop(); self.previousHandoff = nil end
end

local function fullscreenHandoffCandidate(self, entry)
  if not entry then return end
  local registered = self.focusHistory:unplacedTarget(entry.windowId)
  if registered then return registered.pid, not registered.uncertain and registered.target.spaceId end
  local core = self.cores[entry.spaceId]
  local window = core and core:state().manager.windows[entry.windowId]
  -- A placed source may have only the property change, not its native owner.
  if window and window.lifecycle.nativeFullscreen then return window.application.pid end
end

function Tenbucks:_focusManagedPrevious(creating)
  if self.previousHandoff then return true end
  if not self.focusHistory:pending() then
    local history = self.suspended and self.focusHistory:snapshot()
    local last = history and history[#history]
    local sourcePid, owner = fullscreenHandoffCandidate(self, last)
    if not sourcePid and history and #history >= 2 then
      -- AX may already have appended the regular destination while the source
      -- Space is still active. Its predecessor is then the fullscreen origin.
      last = history[#history - 1]
      sourcePid, owner = fullscreenHandoffCandidate(self, last)
    end
    local observed = self.host:observeFocus()
    -- The receiver can be frontmost before AX or the Space watcher settles.
    local spaceId = self.suspended and self.keyboardContext.nativeSpaceId
    if observed and spaceId and sourcePid and not creating and (owner == nil or owner == spaceId) then
      local front = hs.application.frontmostApplication and hs.application.frontmostApplication()
      local pid = front and front:pid()
      local actual = self.actualPresentation or {}
      if pid and pid ~= sourcePid and (not actual.id or actual.applicationPid == pid) then
        local exact = self.handleRegistry:target(last.windowId)
        if owner == nil then
          if exact and exact.spaceId == last.spaceId and self:_targetIsManaged(exact) then
            self.host:confirmFullscreenOwner(exact, spaceId)
            exact = self.handleRegistry:target(last.windowId, exact.lease)
          end
          -- No regular-placement fallback when the fullscreen owner is unproved.
          if not exact or exact.spaceId ~= spaceId then return false, "no-previous-managed-window" end
        end
        if exact and exact.spaceId == spaceId and self:_targetIsManaged(exact)
          and self.suspended and self.keyboardContext.nativeSpaceId == spaceId and not self.focusHistory:pending() then
          if self.previousHandoff then return true end
          local handoff = { source = exact, pid = pid }
          self.previousHandoff = handoff
          handoff.timer = hs.timer.doAfter(1.5, function()
            if self.previousHandoff == handoff then self:_clearPreviousHandoff() end
          end)
          return true
        end
      end
    end
  end
  local target = self.focusHistory:previous(function(candidate) return self:_targetIsManaged(candidate) end)
  if creating then
    local core = target and self.cores[target.spaceId]
    local window = core and core:state().manager.windows[target.windowId]
    if not window or core ~= self.core or self.suspended or window.lifecycle.nativeFullscreen then
      return false, "desktop-creation-pending"
    end
  end
  if not target then return false, "no-previous-managed-window" end
  return self:_focusManagedTarget(target)
end

function Tenbucks:_stopManagedFocusTimer()
  if self.managedFocusTimer then self.managedFocusTimer:stop(); self.managedFocusTimer = nil end
  if self.host then self.host:cancelRestore() end
end

function Tenbucks:_cancelManagedFocus(keepCore)
  self:_stopManagedFocusTimer()
  self.focusHistory:cancel()
  for _, core in pairs(self.cores or {}) do
    if core ~= keepCore then self:_submitCore(core, { type = "FocusRequestCancelled", spaceId = core.spaceId }) end
  end
end

function Tenbucks:_focusRestoredTarget(event)
  local pending, timer = self.focusHistory:pending(), self.managedFocusTimer
  if not timer or not pending or pending.windowId ~= event.id or not pending.restoreLease
    or pending.restoreLease ~= event.resource then return end
  local target = self.handleRegistry:target(event.id, event.resource)
  local handle = target and target.spaceId == pending.spaceId and self:_targetIsManaged(target)
    and self.handleRegistry:resolve(target)
  local function authorized() return self.managedFocusTimer == timer and self:_targetIsManaged(target) end
  -- The lifecycle fact already committed. Only actual focus can now settle history.
  self.focusHistory:request(pending)
  local ok, requested
  if handle then ok, requested = pcall(self.host.focus, self.host, handle, event.resource, pending.spaceId, false, nil, authorized) end
  if (not ok or requested == nil) and self.managedFocusTimer == timer then
    self:_cancelManagedFocus()
    if hs.alert then hs.alert.show("10bucks: Could not focus the restored window. Try selecting it again.") end
  end
end

function Tenbucks:_requestManagedFocus(target, restoreLease, provisionalPid)
  self:_stopManagedFocusTimer()
  self.focusHistory:request(target, restoreLease, provisionalPid)
  local timer
  timer = hs.timer.doAfter(5, function()
    if self.managedFocusTimer ~= timer then return end
    self.managedFocusTimer = nil
    local pending = self.focusHistory:pending()
    -- This timer owns the request, not its original Space descriptor. An
    -- exact ownership change can rebind the same window without a new request.
    if not self.started or not pending or pending.windowId ~= target.windowId then return end
    self:_withEffectBatch(function() self:_cancelManagedFocus() end)
    self.host:observeFocus() -- reconcile actual state, never retry the effect
    if hs.alert then hs.alert.show("10bucks: Window focus was not confirmed. Visit the window and try again.") end
  end)
  self.managedFocusTimer = timer
  return timer
end

function Tenbucks:_restoreProvisional(target, row)
  local pending = self.focusHistory:pending()
  if pending and pending.provisionalPid and pending.windowId == target.windowId
    and pending.restoreLease == target.lease and pending.spaceId == target.spaceId then return true end
  self:_cancelManagedFocus()
  local handle = self.handleRegistry:resolve(target)
  if not handle then return false, "stale-chooser-target" end
  local timer = self:_requestManagedFocus(target, target.lease, row.pid)
  local function authorized()
    return self.managedFocusTimer == timer and self:_provisionalRow(target) ~= nil
      and self:_chooserRoute(row) ~= nil and self.handleRegistry:resolve(target) == handle
  end
  local function eligible(metadata)
    local event = Rules.ready(metadata)
    return event and Rules.filter(event.metadata, self.config.rules, event.decision).action == "provisional"
  end
  if self.host:unminimize(handle, target.lease, target.spaceId, authorized, eligible) then return true end
  if self.managedFocusTimer == timer then self:_cancelManagedFocus() end
  return false, "managed-restore-failed"
end

function Tenbucks:_focusManagedTarget(target, fromChooser)
  if not self.host or not self:_targetIsManaged(target) then return false, "stale-chooser-target" end
  local targetCore, window = self:_coreForManagedWindow(target.windowId, target.lease)
  local unplaced = self.focusHistory:unplacedTarget(target.windowId)
  if (window and window.lifecycle.appHidden) or (unplaced and unplaced.appHidden) then
    return false, "managed-window-hidden"
  end
  local restoring = window and window.lifecycle.minimized
  if (unplaced and unplaced.minimized) or (restoring and window.lifecycle.nativeFullscreen) then
    return false, "chooser-restoration-deferred"
  end
  if restoring then
    if self.workspace and self.workspace:state().switch.inFlight then return false, "desktop-switch-pending" end
    local exact = self.handleRegistry:target(target.windowId, target.lease)
    if not exact or exact.spaceId ~= target.spaceId then return false, "stale-chooser-target" end
    target = exact
    local pending = self.focusHistory:pending()
    if pending and pending.windowId == target.windowId and pending.spaceId == target.spaceId
      and pending.restoreLease == target.lease then return true end
  end
  -- Use a live visibility read: an inactive owner still needs the existing
  -- Space-changing route, while a visible owner needs an exact handoff.
  if fromChooser and targetCore and not restoring and not window.lifecycle.nativeFullscreen
    and self.context and #self.context.displayOrder > 1 then
    local displayId = targetCore:displayId()
    local ok, visible = pcall(hs.spaces.activeSpaceOnScreen, displayId)
    if not ok or not visible then return false, "managed-focus-failed" end
    if visible == target.spaceId then
      target.displayId, target.visibleLease = displayId, target.lease
    end
  end
  -- A global target supersedes local requests in other scopes. Retire their
  -- reducer authority, not just the old native effect, before requesting focus.
  for _, core in pairs(self.cores or {}) do
    if core ~= targetCore or restoring then
      local accepted, failure = core:submit({ type = "FocusRequestCancelled", spaceId = core.spaceId })
      if not accepted then return false, failure end
    end
  end
  local viaCore = not restoring and targetCore and targetCore == self.core and not self.suspended
    and target.spaceId == targetCore.spaceId and not window.lifecycle.nativeFullscreen
  local timer
  if not viaCore then timer = self:_requestManagedFocus(target, restoring and target.lease or nil) end
  local handle = self.handleRegistry:resolve(target)
  if not handle then self:_cancelManagedFocus(); return false, "stale-chooser-target" end
  if restoring then
    local function authorized() return self.managedFocusTimer == timer and self:_targetIsManaged(target) end
    if self.host:unminimize(handle, target.lease, target.spaceId, authorized) then return true end
    if self.managedFocusTimer == timer then self:_cancelManagedFocus() end
    return false, "managed-restore-failed"
  end
  if targetCore then
    local accepted, failure = targetCore:submit({ type = "FocusTarget", windowId = target.windowId,
      visibleLease = target.visibleLease })
    if not accepted then self:_cancelManagedFocus(); return false, failure end
    if viaCore then return true end -- the Core intent owns the deadline
  end
  -- Use the same targeted post-effect confirmation path as Core focus intents;
  -- hs.window:focus() may not emit an unchanged-focus AX callback.
  if not self:_targetIsManaged(target) then self:_cancelManagedFocus(); return false, "stale-chooser-target" end
  local ok, requested
  if target.visibleLease then
    local function authorized()
      return Context.missionControlDismissed(hs) and self.managedFocusTimer == timer
        and self:_targetIsManaged(target)
    end
    ok, requested = pcall(self.host.focusVisibleTarget, self.host, target, authorized)
  else
    ok, requested = pcall(self.host.focus, self.host, handle, target.lease, target.spaceId,
      (window and window.lifecycle.nativeFullscreen) or unplaced ~= nil,
      unplaced and unplaced.target.spaceId) -- Native focus may change Spaces.
  end
  if not ok or requested == nil or not self:_targetIsManaged(target) then
    if self.managedFocusTimer == timer then self:_cancelManagedFocus() end
    return false, "managed-focus-failed"
  end
  return true
end

function Tenbucks:_chooserRoute(row)
  if type(row.lease) ~= "number" and type(row.lease) ~= "string" then return nil end
  local target = self.handleRegistry:target(row.windowId, row.lease)
  if not target then return nil end
  local core = self.cores[target.spaceId]
  if row.provisional then
    -- Provisional admission creates a regular Core even for an inactive owner;
    -- topology retirement drops that Core without discarding the row or lease.
    if not core then return nil end
  elseif not self:_targetIsManaged(target) then return nil end
  if not core or core:chooserTabVisible(target.windowId) then return target end
end

function Tenbucks:_chooseWindow(choice)
  local target = self.started and self:_chooserRoute(choice)
  if not target then return false, "stale-chooser-target" end
  if choice.provisional then
    local row = self:_provisionalRow(target)
    if not row or not self.host then return false, "stale-chooser-target" end
    if self.workspace and self.workspace:state().switch.inFlight then return false, "desktop-switch-pending" end
    return self:_withEffectBatch(function() return self:_restoreProvisional(target, row) end)
  end
  local core, window = self:_coreForManagedWindow(target.windowId, target.lease)
  local unplaced = self.focusHistory:unplacedTarget(target.windowId)
  if not window and not unplaced then return false, "stale-chooser-target" end
  local operation = self.workspace and self.workspace:state().switch.inFlight
  if operation then
    if not operation.creating then return false, "desktop-switch-pending" end
    if core ~= self.core or self.suspended or not window or window.lifecycle.nativeFullscreen then
      return false, "desktop-creation-pending"
    end
  end
  return self:_withEffectBatch(function() return self:_focusManagedTarget(target, true) end)
end

function Tenbucks:prepareWindowLaunch(bundle)
  return Spawn.begin(self, hs, bundle)
end

function Tenbucks:_submitCommand(command)
  -- Plain mode keys dispatch directly; consume normal hotkeys without side effects.
  if self.columnMode then return false, "column-mode-active" end
  if self.windowSend then return false, "window-send-pending" end
  if self.desktopDelete then return false, "desktop-delete-pending" end
  if command.type == "DeleteEmptyDesktop" then return DeleteDesktop.start(self) end
  if command.type == "SendToNewDesktop" then return Send.start(self, nil, true) end
  if command.type == "SendToRegularPosition" then return Send.start(self, command.position) end
  if self.spawn then Spawn.cancel(self) end
  if command.type ~= "FocusManagedPrevious" and command.type ~= "MoveFocusedToOther" then self:_clearPreviousHandoff() end
  if command.type == "OpenWindowChooser" then
    if not self.started then return false, "not-started" end
    if not self.windowChooser then
      self.windowChooser = NativeChooser.new(hs, function(query)
        local rows = {}
        for _, row in ipairs(self.chooserRows) do
          if self:_chooserRoute(row) then rows[#rows + 1] = row end
        end
        local choices = WindowChooser.filter(rows, query)
        for _, choice in ipairs(choices) do choice.image = self.appIcons[choice.bundleID] or nil end
        return choices
      end,
        function(choice) return self:_chooseWindow(choice) end,
        function() if self.started and self.host then self.host:observeFocus() end end)
    end
    self.windowChooser:show(); return true
  end
  local operation = self.workspace and self.workspace:state().switch.inFlight
  if command.type == "FocusRegularPosition" or command.type == "FocusRelativeRegular"
    or command.type == "FocusPreviousDesktop" or command.type == "CreateRegularDesktop" then
    return Desktop.workspaceCommand(self, command)
  end
  if command.type == "FocusManagedPrevious" then
    if operation and not operation.creating then return false, "desktop-switch-pending" end
    return self:_withEffectBatch(function() return self:_focusManagedPrevious(operation and operation.creating) end)
  end
  if command.type == "FocusNextDisplay" then
    if operation then return false, "desktop-switch-pending" end
    return Desktop.handoff(self)
  end
  return Desktop.localCommand(self, command)
end

function Tenbucks:_startHost(context)
  -- Context and Core exist before bootstrap can synchronously publish facts.
  local host, adapter
  local records = {} -- Host-scoped primitive state; Rules.reduce is its only writer.
  local ok, err = pcall(function()
    host = Host.new(hs, context, self.instrumentation, self.handleRegistry, self.nativeValidity, self.nativeDiscovery):start()
    host.exactWindowFocus = self.exactWindowFocus
    host.captureCreated = function(w,app)
      if self.started and not self.spawn and #self.context.displayOrder > 1 then Spawn.begin(self,hs,app:bundleID(),w) end
    end
    local native = {
      subscribeApplications = function(callback) return host:subscribeApplications(callback) end,
      subscribeExistingWindows = function(callback, bootstrap) return host:subscribeExistingWindows(callback, bootstrap) end,
      subscribeWindow = function(handle, callback) return host:subscribeWindow(handle, callback) end,
      probeReadiness = function(id, callback) return host:probeReadiness(id, callback) end,
      releaseWindow = function(id, lease) return host:releaseWindow(id, lease) end,
      releaseApplication = function(pid, lease) return host:releaseApplication(pid, lease) end,
      requestCreationFullscreen = function(...) return host:requestCreationFullscreen(...) end,
      decide = function(event, creationGraceElapsed)
        local prior = Rules.action(records, event.id, event.resource, event.appResource, event.application.pid)
        if records[event.id] and not prior then return { action = "defer", reason = "conflicting-resource" } end
        if not prior and not creationGraceElapsed and Spawn.awaitCreation(self, event) then
          return { action = "defer", reason = "await-creation" }
        end
        event.decision = prior and { action = prior } or Rules.filter(event.metadata, self.config.rules, event.decision, creationGraceElapsed)
        records = Rules.reduce(records, event)
        return event.decision
      end,
      current = function(...) return host:current(...) end,
      appCurrent = function(...) return host:appCurrent(...) end,
      committed = function(event)
        local route = self.handleRegistry:target(event.id, event.resource)
        return route ~= nil and self:_targetIsManaged(route)
      end,
      placeCreated = function(event, window) return Spawn.place(self, hs, event, window) end,
      finishPlacement = function(request, event, window) Spawn.finish(self, hs, request, event, window) end,
      enableManaged = function(...) return host:enableManaged(...) end,
      focusPromoted = function(event) self:_focusRestoredTarget(event) end,
      record = function(kind) self:_record(kind) end,
      recordEvent = function(eventType) if self.instrumentation then self.instrumentation:recordEvent(eventType) end end,
    }
    adapter = Windows.new({ native = native,
      withTransaction = function(work) return self:_withEffectBatch(work) end,
      sink = function(event)
      if (event.type == "ApplicationHidden" or event.type == "ApplicationUnhidden" or event.type == "ApplicationTerminated")
        and not host:appCurrent(event.pid, event.resource) then return false end
      local observed = event.id and records[event.id]
      local authorized = observed and observed.resource == event.resource
      records = Rules.reduce(records, event)
      if event.type == "WindowReady" and event.decision.action == "exclude" and not event.fromProvisional then return true end
      if event.type ~= "WindowReady" and authorized and observed.action == "exclude" then
        self:_updateActualPresentation(event)
        self:_publishBar(); return true
      end
      return self:_submitEvent(event, event.id and adapter:handleForId(event.id,
        event.type == "WindowReady" and event.decision.action == "provisional"))
    end })
    self.host, self.windows = host, adapter
    for _, core in pairs(self.cores or {}) do
      local observedCore = core
      observedCore.observer = function(intents, version) self:_observeCoreIntents(observedCore, intents, version) end
    end
    adapter:start() -- one runtime-lifetime observer set; initial full discovery.
    -- Bootstrap readiness may precede the only focus observation; sample once
    -- without requesting focus.
    if host.started and adapter.started then host:observeFocus() end
  end)
  if not ok then
    if adapter then adapter:stop() end
    if host then host:stop() end
    self.host, self.windows = nil, nil
    error(err, 0)
  end
end

function Tenbucks:start()
  if self.started then return self end
  self.instrumentation = self.config.canaryInstrumentation and CanaryInstrumentation.new() or nil
  self.canaryObservedVersion = 0
  if self.instrumentation then self.instrumentation:setActiveTimers(0) end
  local bindings, contextSubscription
  self.starting = true
  local ok, err = pcall(function()
    -- Prepare the required image before any native observation or bindings;
    -- injected worker factories may omit this optional preparation operation.
    local validity = self.nativeValidity or require("lib.macos.ax_validity")
    if validity.prepare then validity.prepare() end
    local discovery = self.nativeDiscovery or require("lib.macos.regular_discovery")
    if discovery.prepare then discovery.prepare() end
    if not self.starting then return end
    local style = hs.host and hs.host.interfaceStyle and hs.host.interfaceStyle() or nil
    self.darkAppearance = style == "Dark" -- appearance-change notification remains Hypothesis; no polling.
    -- The chooser itself can acquire actual focus on first open.
    self:_cacheAppIcon(hs.processInfo.bundleID)
    self.batteryPercentage, self.batteryCharging = readBattery()
    self.bar = DisplayBars.new(hs, function(kind)
      if kind == "clock" then
        self.batteryPercentage, self.batteryCharging = readBattery()
      elseif kind == "appearance" then
        local current = hs.host and hs.host.interfaceStyle and hs.host.interfaceStyle() or nil
        self.darkAppearance = current == "Dark" -- Hypothesis pending manual theme-toggle evidence.
      end
      self:_publishBar()
    end)
    Desktop.begin(self, Context.snapshot(hs, self.config.builtInDisplayUUID))
    if not self.starting then return end
    self:_publishBar()
    bindings = Bindings.bind(hs, function(command) return self:_submitCommand(command) end, self.config.hotkeys)
    if not self.starting then Bindings.delete(bindings); return end
    contextSubscription = Context.watch(hs, self.config.builtInDisplayUUID, function(context, _, screenChanged)
      if not self.started then return end
      if screenChanged then self.bar:screenChanged() end
      Desktop.change(self, context)
    end, function(context)
      if self.spaces then self.spaces:dockBoundary(context) end
    end)
  end)
  if not ok then
    if contextSubscription then contextSubscription.detach() end
    -- Use the ordinary whole-scope stop path: bootstrap may already have
    -- committed routes/history/presentation before a later binding failure.
    Bindings.delete(bindings)
    self:stop()
    error(err, 0)
  end
  if not self.starting then
    if contextSubscription then contextSubscription.detach() end
    Bindings.delete(bindings)
    self:stop(); return self
  end
  self.starting = nil
  self.contextSubscription, self.hotkeyBindings, self.started = contextSubscription, bindings, true
  return self
end

function Tenbucks:stop()
  DeleteDesktop.cancel(self)
  Send.cancel(self, true)
  Spawn.cancel(self)
  Desktop.exitMode(self)
  self:_clearPreviousHandoff()
  self.started, self.starting = false, nil
  if self.managedFocusTimer then self.managedFocusTimer:stop(); self.managedFocusTimer = nil end
  if self.contextSubscription then self.contextSubscription.detach() end
  self.contextSubscription = nil
  if self.workspace then self.workspace:submit({ type = "WorkspaceSwitchStopped" }) end
  if self.spaces then self.spaces:stop() end
  self.spaces, self.workspace, self.effectBatch = nil, nil, nil
  self:_stopScope()
  if self.bar then self.bar:stop(); self.bar = nil end
  self.canaryObservedVersion = nil
  if self.windowChooser then self.windowChooser:stop(); self.windowChooser = nil end
  self.chooserRows, self.appIcons = {}, {}
  self.focusHistory = FocusHistory.new()
  self.actualPresentation = {}
  self.handleRegistry:clear()
  Bindings.delete(self.hotkeyBindings)
  self.hotkeyBindings = {}
  return self
end

function Tenbucks:bindHotkeys(mapping)
  assert(not self.started, "Stop 10bucks before changing hotkeys")
  -- Rebuild the complete validated plain config so binding changes cannot discard
  -- semantic fields supplied by configureFile (or later explicit config fields).
  local complete = Config.build(self.config)
  complete.hotkeys = mapping or complete.hotkeys
  self.config = Config.build(complete)
  return self
end

return Tenbucks.new()
