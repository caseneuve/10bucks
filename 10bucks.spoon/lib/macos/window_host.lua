-- Concrete direct-AX host. Creation callbacks can deliver hs.window wrappers
-- or AX elements; conversion and native handles stay here. Focus signals trigger
-- a current native focus read rather than treating their payload as global focus.
local peerTimeout, recoveryTimeout = 0.005, 0.04 -- seconds, per retained AX element only
local DesktopFocus = require('lib.macos.desktop_focus')
local Host = {}
Host.__index = Host

local ax = require('lib.macos.ax_calls')
local call, moduleCall = ax.call, ax.moduleCall
for name, method in pairs(require('lib.macos.window_sources')) do Host[name] = method end

local function booleanOrNil(value)
  if type(value) == "boolean" then return value end
  return nil
end

function Host.new(hs, context, instrumentation, handleRegistry, nativeValidity, nativeDiscovery)
  return setmetatable({ hs = hs, context = context, instrumentation = instrumentation, handleRegistry = handleRegistry,
    nativeDiscovery = nativeDiscovery, nativeValidity = nativeValidity, validitySerial = 0, generation = 0, serial = 0, started = false, owned = {}, appResources = {}, handles = {}, managedObservers = {}, frames = {}, readiness = {} }, Host)
end

function Host:_record(kind)
  if self.instrumentation then self.instrumentation:record(kind) end
end

function Host:_detach(record)
  if not record or record.detached then return end
  record.detached = true
  self.owned[record] = nil
  if record.watcher and record.watcher.stop then pcall(record.watcher.stop, record.watcher) end
end

function Host:_own(watcher)
  local record = { watcher = watcher }
  self.owned[record] = true
  return { detach = function() self:_detach(record) end }
end

-- Register before start: several native watcher APIs may have allocated a live
-- observer even when start reports an error.
function Host:_startOwned(watcher, events)
  local generation = self.generation
  local subscription = self:_own(watcher)
  if not self.started then subscription.detach(); return subscription end
  local ok, err = pcall(watcher.start, watcher, events)
  if not ok then subscription.detach(); error(err, 0) end
  if not self.started or self.generation ~= generation then subscription.detach() end
  return subscription
end

function Host:_nextLease()
  self.serial = self.serial + 1
  return self.serial
end

function Host:_forget(id, lease)
  local record = self.handles[id]
  if not record or record.lease ~= lease then return false end
  if self.validityTarget and self.validityTarget.record == record then self:_cancelValidity() end
  record.active = false
  if record.subscription then record.subscription.detach() end
  self.handles[id], self.frames[id], self.managedObservers[id] = nil, nil, nil
  if self.handleRegistry then self.handleRegistry:forget(id, record.handle, record.lease) end
  return true
end

function Host:_forgetPid(pid, appLease)
  for id, record in pairs(self.handles) do
    if record.pid == pid and record.appLease == appLease then self:_forget(id, record.lease) end
  end
  if self.handleRegistry then self.handleRegistry:forgetPid(pid, appLease) end
end

-- App identity is accepted independently of optional AX watcher construction.
-- A current conflicting same-PID wrapper is deferred rather than replacing the
-- record. This supplies every admitted window a non-nil app lease even when
-- the application watcher is unavailable or focus is observed first.
function Host:_acceptApp(app)
  local pid = call(app, "pid")
  if pid == nil then return nil end
  local existing = self.appResources[pid]
  if existing then
    if existing.active and existing.app == app then return existing end
    return nil
  end
  local record = { pid = pid, app = app, lease = self:_nextLease(), active = true }
  self.appResources[pid] = record
  return record
end

-- Repeated wrappers are accepted only when HS equality says they name the
-- already observed resource. A different wrapper for a current native ID is
-- ambiguous: keep the old lifetime and defer rather than replacing/deleting it.
function Host:_remember(window)
  local id, app = call(window, "id"), call(window, "application")
  local pid = call(app, "pid")
  if id == nil or pid == nil then return nil end
  local appRecord = self:_acceptApp(app)
  if not appRecord then return nil end
  local existing = self.handles[id]
  if existing then
    if existing.active and existing.pid == pid and existing.handle == window then return existing end
    return nil
  end
  -- Bound queries on this retained AX object only, not on other Hammerspoon
  -- clients. A nonreply is uncertainty, never evidence that the window died.
  local element = moduleCall(self.hs.axuielement.windowElement, window)
  if element and element.setTimeout and not call(element, "setTimeout", peerTimeout) then return nil end
  local record = { handle = window, element = element,
    pid = pid, appLease = appRecord.lease, lease = self:_nextLease(), active = true }
  self.handles[id] = record
  return record
end

function Host:spaceOwners(id)
  local spaces = self.hs.spaces
  self:_record("targetedOwnershipQueries")
  return spaces and moduleCall(spaces.windowSpaces, id)
end

function Host:_soleOwner(id)
  local owners = self:spaceOwners(id)
  if type(owners) == "table" and #owners == 1 then return owners[1] end
end

function Host:_owner(id)
  local owner = self:_soleOwner(id)
  if not owner then return nil end
  local kind = moduleCall(self.hs.spaces.spaceType, owner)
  -- Persistent observation routes confirmed regular ownership to its actual
  -- retained scope, never merely to the currently active context.
  if kind == "fullscreen" or kind == "user" then return owner, kind end
end

-- AXTabGroup equality, not AX labels or owner absence, identifies a group.
-- Only use the immediate bar whose AXWindow is this exact selected window.
function Host:_tabFacts(id, record, confirmedOwner, refresh)
  local element = record.element
  local managed = self.managedObservers[id] ~= nil
  local retry = record.tabOwnerRetry and (refresh or confirmedOwner)
  if not refresh and not retry and record.tabChecked and not record.tabOwnerless
    and (not record.tabGroupElement or record.tabSelected) then
    return record.tabGroupToken, not managed and record.pendingTabOwners or nil
  end
  local children = call(element, "attributeValue", "AXChildren")
  local group
  if type(children) == "table" then
    for _, child in ipairs(children) do
      if call(child, "attributeValue", "AXRole") == "AXTabGroup"
        and call(child, "attributeValue", "AXWindow") == element then
        local tabs = call(child, "attributeValue", "AXTabs")
        local selected = call(child, "attributeValue", "AXValue")
        if type(tabs) == "table" then
          for _, tab in ipairs(tabs) do
            if tab == selected and call(tab, "attributeValue", "AXSubrole") == "AXTabButton" then group = child; break end
          end
        end
        if group then break end
      end
    end
  end
  if not self:current(id, record.lease, record.appLease, record.pid) then return end
  record.tabChecked = type(children) == "table"
  local token, owners = nil, {}
  local spaces = self.hs.spaces
  local candidates = {}
  local selectionChanged = group and (record.tabGroupElement ~= group or not record.tabSelected)
  if group then
    token = record.tabGroupElement == group and record.tabGroupToken or nil
    if selectionChanged or retry then
      record.tabOwnerRetry = nil
      for peerId, peer in pairs(self.handles) do
        if peer.appLease == record.appLease and peer.active then
          if peer.tabGroupElement == group then
            token, peer.tabSelected = peer.tabGroupToken, false
          end
          if peerId ~= id and self.managedObservers[peerId] then candidates[peerId] = peer end
        end
      end
      token = token or ("native-tabs:" .. self:_nextLease())
    end
    record.tabGroupElement, record.tabGroupToken, record.tabSelected = group, token, true
  end
  local ended = not group and record.tabGroupElement and call(record.tabGroupElement, "isValid") == false
  if record.tabOwnerless or ended then candidates[id] = record end
  for peerId, peer in pairs(candidates) do
    self:_record("targetedOwnershipQueries")
    local spacesForPeer = moduleCall(spaces and spaces.windowSpaces, peerId)
    if type(spacesForPeer) == "table" then
      local ownerless = next(spacesForPeer) == nil
      local exact = not ownerless or (token and peerId ~= id
        and call(peer.handle, "id") == peerId and call(peer.element, "isValid") == true)
      if exact and self:current(peerId, peer.lease, peer.appLease, peer.pid)
        and (ownerless ~= (peer.tabOwnerless == true) or (peerId == id and ended and not ownerless)) then
        peer.tabOwnerless = ownerless
        owners[peerId] = { lease = peer.lease, ownerless = ownerless }
      end
    elseif selectionChanged and peerId ~= id then
      -- One recheck at an existing main-window/readiness boundary, no timer.
      record.tabOwnerRetry = true
    end
  end
  if not self:current(id, record.lease, record.appLease, record.pid) then return end
  if confirmedOwner and (record.tabOwnerless or ended) then
    record.tabOwnerless = false
    owners[id] = { lease = record.lease, ownerless = false }
  end
  if ended and owners[id] and not owners[id].ownerless then
    record.tabGroupElement, record.tabGroupToken, record.tabSelected = nil, nil, nil
    return false, owners
  end
  if next(owners) and not managed then record.pendingTabOwners = owners end
  return token, next(owners) and owners or (not managed and record.pendingTabOwners or nil)
end

-- hs.application:isHidden() sends AXHidden with the default AX timeout.
-- A focus/visibility callback can still refer to the departed, hung app.
function Host:_appHidden(app)
  if not app then return nil end
  local element = moduleCall(self.hs.axuielement.applicationElement, app)
  if element and call(element, "setTimeout", 0.005) then return booleanOrNil(call(element, "attributeValue", "AXHidden")) end
end

function Host:_metadata(window, origin, spaceId, spaceType)
  local displayId = self.context.displayId
  if self.context.bySpace then
    displayId = self.context.bySpace[spaceId]
    -- Independently confirmed fullscreen can precede the topology watcher.
    -- It has no regular slot, so this cannot authorize a frame or local focus.
    if not displayId and spaceType == "fullscreen" then
      local screenId = call(call(window, "screen"), "getUUID")
      if self.context.byDisplay[screenId] then displayId = screenId
      elseif #self.context.displayOrder == 1 then displayId = self.context.displayOrder[1] end
    end
  end
  if not displayId then return nil end
  local app, id = call(window, "application"), call(window, "id")
  local pid = call(app, "pid")
  local nativeFullscreen = booleanOrNil(call(window, "isFullScreen"))
  local minimized = booleanOrNil(call(window, "isMinimized"))
  local appHidden = self:_appHidden(app)
  if minimized == nil or appHidden == nil then return nil end
  local record = self.handles[id]
  if (spaceType == "fullscreen" and nativeFullscreen ~= true)
    or (spaceType == "user" and (nativeFullscreen == true
      or (record and record.needsRegularOwner and nativeFullscreen ~= false))) then return nil end
  local element = self.hs.axuielement.windowElement(window)
  if id == nil or pid == nil or not element then return nil end
  local modal = moduleCall(element.attributeValue, element, "AXModal")
  local movable = moduleCall(element.isAttributeSettable, element, "AXPosition")
  local resizable = moduleCall(element.isAttributeSettable, element, "AXSize")
  return {
    id = id, application = { pid = pid, bundleID = call(app, "bundleID"), name = call(app, "name") },
    title = call(window, "title"), displayId = displayId, spaceId = spaceId, spaceType = spaceType,
    nativeFullscreen = nativeFullscreen,
    minimized = minimized, appHidden = appHidden,
    role = call(window, "role"), subrole = call(window, "subrole"),
    modal = booleanOrNil(modal),
    movable = booleanOrNil(movable),
    resizable = booleanOrNil(resizable),
    selfProcess = pid == self.hs.processInfo.processID, origin = origin,
  }
end

function Host:confirmFullscreenOwner(target, spaceId)
  local record = self.handles[target.windowId]
  if not self.windowCallback or not record or record.lease ~= target.lease
    or not self:current(target.windowId, target.lease, record.appLease, record.pid) then return end
  self:_ready(record.handle, "targetedReadiness", self.windowCallback, nil, nil,
    { windowId = target.windowId, lease = target.lease, spaceId = spaceId })
end

function Host:appCurrent(pid, lease)
  local app = self.appResources[pid]
  return self.started and app and app.active and app.lease == lease
end

function Host:current(id, lease, appLease, pid)
  local record, app = self.handles[id], self.appResources[pid]
  return self.started and record and record.active and record.lease == lease
    and record.pid == pid and record.appLease == appLease and app and app.active and app.lease == appLease
end

-- One WindowServer order read over already-known destination candidates. The
-- numeric ID is only a join key: verify the retained AX resource and its owner
-- without publishing observations, admitting windows, or changing liveness.
function Host:visibleGroupTop(spaceId, candidates)
  local window = self.hs.window
  if not self.started or not window or not self.handleRegistry or self.context.regularSpaceId ~= spaceId then return end
  local ordered = moduleCall(window._orderedwinids)
  if type(ordered) ~= "table" then return end
  local wanted = {}
  for _, id in ipairs(candidates) do wanted[id] = true end
  for _, id in ipairs(ordered) do
    if wanted[id] then
      local record = self.handles[id]
      local target = record and self.handleRegistry:target(id, record.lease)
      if not target or target.spaceId ~= spaceId or not self.managedObservers[id]
        or not self:current(id, record.lease, record.appLease, record.pid)
        or self.handleRegistry:resolve(target) ~= record.handle then return end
      -- Re-read the ID through the retained AX element; hs.window:id() on
      -- the cached handle alone cannot distinguish a stale numeric ID.
      local fresh = call(record.element, "asHSWindow")
      if fresh ~= record.handle or call(fresh, "id") ~= id then return end
      local owner, kind = self:_owner(id)
      if owner == spaceId and kind == "user" then return id end
      -- An unverifiable front hit is not evidence that the next one is top.
      return
    end
  end
end

function Host:focusedManagedLease(id, presentationLease)
  local record = self.handles[id]
  local app = record and self.appResources[record.pid]
  if record and app and self:current(id, record.lease, record.appLease, record.pid)
    and self.managedObservers[id] and self.presentationId == id
    and self.presentationLease == presentationLease and self.presentationWindow == record.handle
    and self.presentationApp == app.app then return record.lease end
end

function Host:enableManaged(id, lease)
  local record = self.handles[id]
  if record and record.lease == lease and record.active and record.subscription then
    self.managedObservers[id] = { record = record, attachment = record.windowAttachment }
    record.pendingTabOwners = nil
    self:_trackValidity()
  end
end

function Host:releaseWindow(id, lease)
  return self:_forget(id, lease)
end

function Host:releaseApplication(pid, lease)
  local record = self.appResources[pid]
  if not record or not record.active or record.lease ~= lease then return false end
  for id, token in pairs(self.readiness) do if token.appRecord == record then self:_cancelReadiness(id) end end
  record.active = false
  if self.presentationApp == record.app then self:_observePresentation(nil, nil, nil, nil) end
  self:_forgetPid(pid, lease)
  if record.subscription then record.subscription.detach() end
  self.appResources[pid] = nil
  return true
end

function Host:start()
  if self.started then return self end
  self.generation = self.generation + 1; self.started = true; return self
end
function Host:stop()
  if not self.started then return self end
  self.started = false; self.generation = self.generation + 1
  self.applicationCallback, self.applicationOwner = nil, nil
  self:_cancelActivationFocus()
  self:_cancelValidity()
  if self.startupTimer then pcall(self.startupTimer.stop, self.startupTimer); self.startupTimer = nil end
  if self.discoveryJob then call(self.discoveryJob, "cancel"); self.discoveryJob = nil end
  self.startupDiscovery = { pending = false, complete = false, unresolvedCount = 0, reason = "stopped" }
  local worker = self.validityWorker; self.validityWorker, self.restoreWorker = nil, nil
  if worker and not pcall(worker.stop, worker) then self.validityError = "worker_stop_failed" end
  for id in pairs(self.readiness) do self:_cancelReadiness(id) end
  if self.discoveryTimer then self.discoveryTimer:stop(); self.discoveryTimer = nil end
  self:_observePresentation(nil, nil, nil, nil)
  for record in pairs(self.owned) do self:_detach(record) end
  for _, record in pairs(self.handles) do record.active = false end
  for _, record in pairs(self.appResources) do record.active = false end
  self.owned, self.appResources, self.handles, self.managedObservers, self.frames, self.windowCallback = {}, {}, {}, {}, {}, nil
  return self
end

function Host:_cancelValidity()
  self.validityTarget = nil
  local timer = self.validityTimer; self.validityTimer = nil
  if timer then
    local ok = pcall(timer.stop, timer)
    if not ok then self.validityError = "mailbox_stop_failed" end
  end
  if self.validityWorker then
    local ok = pcall(self.validityWorker.set, self.validityWorker, nil, self.validitySerial)
    if not ok then self.validityError = "worker_clear_failed" end
  end
end

function Host:_validityCurrent(target)
  local record = self.handles[target.id]
  local app = self.appResources[target.pid]
  return self.started and self.validityTarget == target and self.generation == target.generation
    and self.context == target.context and self.context.regularSpaceId == target.spaceId
    and record == target.record and record.active and record.lease == target.lease
    and record.element == target.element and record.appLease == target.appLease
    and app == target.appRecord and app.active and app.lease == target.appLease
    and self.managedObservers[target.id] and self.presentationWindow == record.handle
    and self.presentationId == target.id
end

function Host:_ensureValidityWorker()
  if self.validityWorker then return self.validityWorker end
  local generation = self.generation
  local factory = self.nativeValidity or require("lib.macos.ax_validity")
  local worker = factory.create()
  if not self.started or generation ~= self.generation then worker:stop(); return end
  self.validityWorker = worker
  return worker
end

function Host:_trackValidity()
  local id = self.presentationId
  local record = id and self.handles[id]
  local app = record and self.appResources[record.pid]
  local minimized = record and call(record.handle, "isMinimized")
  local hidden = app and self:_appHidden(app.app)
  local fullscreen = record and call(record.handle, "isFullScreen")
  if not self.started or not record or not record.active or not app or not app.active
    or not self.managedObservers[id] or self.presentationWindow ~= record.handle
    or minimized ~= false or hidden ~= false or fullscreen ~= false
    or not self.context.regularSpaceId or not record.element then self:_cancelValidity(); return end
  if self.handles[id] ~= record or self.appResources[record.pid] ~= app
    or not record.active or not app.active or self.presentationWindow ~= record.handle then return end
  if self.validityTarget and self:_validityCurrent(self.validityTarget) then return end
  self:_cancelValidity()
  self.validitySerial = self.validitySerial + 1
  local target = { id = id, pid = record.pid, record = record, appRecord = app,
    lease = record.lease, appLease = record.appLease, element = record.element,
    token = self.validitySerial, generation = self.generation, context = self.context,
    spaceId = self.context.regularSpaceId }
  self.validityTarget = target
  local ok, failure = pcall(function()
  local worker = self:_ensureValidityWorker()
  if not worker or not self:_validityCurrent(target) then return end
  worker:set(target.element, target.token)
  if not self:_validityCurrent(target) then
    if self.validityWorker == worker then worker:set(nil, target.token) end
    return
  end
  local timer = assert(self.hs.timer.doEvery(0.05, function()
    if not self:_validityCurrent(target) then
      if self.validityTarget == target then self:_cancelValidity() end
      return
    end
    local read, rows = pcall(worker.poll, worker) -- no AX query here
    if not read then
      if self.validityTarget == target then self.validityError = "mailbox_poll_failed"; self:_cancelValidity() end
      return
    end
    if not self:_validityCurrent(target) then return end
    for _, row in ipairs(rows) do
      if row.token == target.token and row.status == "invalid" and row.error == -25202
        and self:_validityCurrent(target) and self.windowCallback then
        -- A mailbox result may have been sampled while the screen was locked.
        -- Reconfirm the exact resource in the current usable session before
        -- treating it as destruction; lock-invalid AX handles can revive.
        self:_checkWindowValidity(target.id, target.record)
        return
      end
    end
  end), "validity mailbox timer allocation failed")
  if not self:_validityCurrent(target) then pcall(timer.stop, timer); return end
  self.validityTimer = timer
  end)
  if not ok then
    if self.validityTarget == target then self:_cancelValidity() end
    error(failure, 0)
  end
end

function Host:_observePresentation(window, id, pid, app)
  if self.presentationWindow ~= window or self.presentationId ~= id then self:_cancelValidity() end
  -- Presentation is a focused native source, not a numerical window/PID alias.
  -- Its stable token exists even when optional title observation cannot attach.
  if self.presentationId == id and self.presentationWindow == window then return end
  self.presentationAttachment = nil
  if self.presentationSubscription then self.presentationSubscription.detach(); self.presentationSubscription = nil end
  self.presentationId, self.presentationPid, self.presentationWindow, self.presentationApp = id, pid, window, app
  self.presentationLease = id ~= nil and self:_nextLease() or nil
  if id == nil then return end
  local managed = self.managedObservers[id]
  -- A managed window has its full lifecycle title observer. A focused excluded
  -- window gets one replaceable title-only observer, independent of a deferred
  -- conflicting record with the same native ID.
  if (managed and managed.record and managed.record.active and managed.record.handle == window)
    or type(window.newWatcher) ~= "function" then return end
  local generation, lease, attachment = self.generation, self.presentationLease, {}
  local ok, watcher = pcall(window.newWatcher, window, function(_, event)
    if self.started and generation == self.generation and self.presentationLease == lease
      and self.presentationAttachment == attachment and self.presentationWindow == window
      and event == "AXTitleChanged" and self.windowCallback then
      self.windowCallback({ kind = "titleChanged", id = id, title = call(window, "title") or "", presentationResource = lease })
    end
  end)
  if not ok or not watcher then return end
  local stopped = false
  local function detach()
    if stopped then return end
    stopped = true
    if watcher.stop then pcall(watcher.stop, watcher) end
  end
  ok = pcall(watcher.start, watcher, { "AXTitleChanged" })
  if not ok then detach(); return end
  self.presentationAttachment = attachment
  self.presentationSubscription = { detach = function()
    if self.presentationAttachment == attachment then self.presentationAttachment = nil end
    detach()
  end }
end

-- POC-009 verified that unchanged native focus need not produce
-- AXFocusedWindowChanged. This is one targeted global actual-focus read, never
-- a scan or timer. An optional expected ID guards post-effect confirmation.
function Host:_checkApplicationWindows(pid, appLease)
  local records = {}
  for id, record in pairs(self.handles) do
    if record.pid == pid and record.appLease == appLease then records[#records + 1] = { id, record } end
  end
  for _, entry in ipairs(records) do self:_checkWindowValidity(entry[1], entry[2]) end
end

function Host:_checkPreviousFocus()
  local id = self.presentationId
  local record = id and self.handles[id]
  if record and record.handle == self.presentationWindow then return self:_checkWindowValidity(id, record) end
end

function Host:_sessionAllowsValidity()
  local caffeinate = self.hs.caffeinate
  if not caffeinate or type(caffeinate.sessionProperties) ~= "function" then return true end
  local properties = moduleCall(caffeinate.sessionProperties)
  return type(properties) == "table" and properties.CGSSessionScreenIsLocked ~= true
    and properties.kCGSSessionOnConsoleKey == true
end

function Host:_checkWindowValidity(id, record, provisional, closeRecovery)
  if not self.windowCallback or not record or self.handles[id] ~= record or not record.active
    or record.checkingValidity or not (self.managedObservers[id] or (provisional and record.subscription)) then return end
  local element = record.element
  if not element or type(element.isValid) ~= "function" or not self:_sessionAllowsValidity() then return end
  self:_record("targetedValidityQueries")
  -- Only the API's explicit InvalidUIElement result is removal evidence.
  -- nil/errors, hidden/minimized status and snapshot absence retain uncertainty.
  -- A healthy recovery target can miss the cheap peer-probe deadline even
  -- before expansion. Give just this one read a bounded foreground budget.
  local extended = closeRecovery and call(element, "setTimeout", recoveryTimeout)
  local ok, valid = pcall(element.isValid, element)
  if extended then call(element, "setTimeout", peerTimeout) end
  if not ok or type(valid) ~= "boolean" then return nil end
  if valid then return true end
  if not self:_sessionAllowsValidity() then return end
  record.checkingValidity = true
  local emitted, failure = pcall(self.windowCallback, { kind = "destroyed", id = id,
    resource = record.lease, presentationResource = self.presentationId == id and self.presentationWindow == record.handle and self.presentationLease or nil })
  record.checkingValidity = nil
  if not emitted then error(failure, 0) end
  return false
end

local function readFocusedWindow(hs)
  local ax = hs.axuielement
  -- On Space activation and chooser dismissal even AXFocusedApplication on
  -- the system element can wait on the foreground process. Check that it can
  -- answer first. This is NOT focus authority (e.g. a background app's panel).
  local front = moduleCall(hs.application.frontmostApplication)
  if front then
    local probe = ax.applicationElement(front)
    if not probe or not probe:setTimeout(0.010) then return false end
    local _, err = probe:attributeValue("AXFocusedWindow")
    if err then return false end
  end
  -- Match hs.window.focusedWindow's global AX source, not the frontmost app.
  -- Setting a timeout on the system-wide object would change the global default.
  if not ax then return false end
  local system = ax.systemWideElement()
  local app, err = system:attributeValue("AXFocusedApplication")
  if err then return false end
  if app == nil then return true end
  if not app:setTimeout(0.010) then return false end
  local element, windowErr = app:attributeValue("AXFocusedWindow")
  if windowErr then return false end
  if element == nil then return true end
  if not element:setTimeout(0.010) then return false end
  local window = element:asHSWindow()
  return window ~= nil, window
end

function Host:observeFocus(expectedId, mainPid, expectedRecord, activationRetry)
  -- A close can omit AX destruction yet leave an invalid exact AX resource.
  -- Reduce that fact before macOS fallback focus can redirect source recovery.
  if not activationRetry and expectedId == nil and not mainPid and self.windowCallback then self:_checkPreviousFocus() end
  self:_record("targetedFocusQueries")
  local ok, known, focused = pcall(readFocusedWindow, self.hs)
  if not ok or not known or not self.windowCallback then return false end
  if focused == nil then
    if activationRetry or expectedId ~= nil or mainPid then return false end
    self:_observePresentation(nil, nil, nil, nil)
    self:_cancelValidity()
    self.windowCallback({ kind = "focus" }); return true
  end
  local actualId = call(focused, "id")
  -- A non-nil object without an ID is a failed/uncertain read, not successful
  -- no-focus. Preserve presentation instead of clearing it.
  if actualId == nil then return false end
  -- An expected post-effect read only confirms its matching target; a
  -- nonmatching result is not a no-focus observation.
  if expectedId ~= nil and actualId ~= expectedId then return false end
  if expectedRecord and (focused ~= expectedRecord.handle or self.handles[actualId] ~= expectedRecord) then return false end
  local app = call(focused, "application")
  if activationRetry then
    if activationRetry.app ~= app then return false end
    if self:_checkPreviousFocus() == false or self.activationFocus ~= activationRetry then return false end
  end
  local pid = call(app, "pid")
  if mainPid and mainPid ~= pid then return false end
  -- App acceptance is independent from a same-ID window conflict. BAR needs
  -- the accepted app lease to clear a genuinely terminated focused source.
  local appRecord = self:_acceptApp(app)
  local record = self:_remember(focused)
  local tabGroup, tabOwners
  if record then tabGroup, tabOwners = self:_tabFacts(actualId, record, false, mainPid ~= nil) end
  if mainPid and tabGroup == nil and not tabOwners then return false end
  if self.activationFocus and self.activationFocus.app == app then self:_cancelActivationFocus() end
  self:_observePresentation(focused, actualId, pid, app)
  local fullscreen = call(focused, "isFullScreen")
  self.windowCallback({ kind = "focus", id = actualId, title = call(focused, "title"),
    displayId = call(call(focused, 'screen'), 'getUUID'),
    applicationName = call(app, "name"), bundleID = call(app, "bundleID"), applicationPid = pid, nativeFullscreen = fullscreen == true,
    needsRegularOwner = expectedId == nil and record and record.needsRegularOwner ~= nil and fullscreen == false,
    resource = record and record.lease, appResource = appRecord and appRecord.lease, presentationResource = self.presentationLease,
    tabGroup = tabGroup, tabOwners = tabOwners })
  self:_trackValidity()
  return true
end

function Host:requestCreationFullscreen(event, fallback)
  local id, pid = event.id, event.application.pid
  local record = self.handles[id]
  if not record or not record.subscription then return end
  local function current()
    return self.handles[id] == record and self:current(id, event.resource, event.appResource, pid)
  end
  if not current() then return end
  local element, window = record.element, record.handle
  local owner, kind = self:_owner(id)
  if owner ~= event.spaceId or kind ~= "user" or call(window, "id") ~= id
    or call(window, "isFullScreen") ~= false or call(window, "isMinimized") ~= false
    or call(element, "isValid") ~= true or call(element, "isAttributeSettable", "AXFullScreen") ~= true
    or not current() then return end
  -- The setter acknowledges the write, not the Space transition. The resize
  -- and Space/focus boundaries can confirm early; the deadline only re-reads.
  local timer = moduleCall(self.hs.timer.doAfter, 2, function() if current() then fallback() end end)
  if not timer then return end
  local deadline = self:_own(timer)
  if not current() or not call(element, "setAttributeValue", "AXFullScreen", true) then
    deadline.detach(); return
  end
  return deadline
end

function Host:unminimize(window, lease, spaceId, authorized, provisionalEligible)
  local id = call(window, "id")
  local record = id and self.handles[id]
  local app = record and self.appResources[record.pid]
  local function current()
    return record and self.handles[id] == record and lease ~= nil and record.handle == window
      and self:current(id, lease, record.appLease, record.pid) and authorized()
  end
  if not current() or self:_checkWindowValidity(id, record, provisionalEligible ~= nil) ~= true then return false end
  local owner, kind = self:_owner(id)
  if owner ~= spaceId or kind ~= "user" or call(window, "isFullScreen") ~= false
    or call(window, "isMinimized") ~= true or self:_appHidden(app and app.app) ~= false
    or not current() then return false end
  if provisionalEligible then
    local metadata = self:_metadata(window, "bootstrap", owner, kind)
    if not metadata or not provisionalEligible(metadata) then return false end
  end
  local ok, accepted = pcall(function()
    local worker = self:_ensureValidityWorker()
    if not worker or not current() then return false end
    if not worker:unminimize(record.element) then return false end
    self.restoreWorker = worker
    return true
  end)
  return ok and accepted == true
end

function Host:cancelRestore()
  local worker = self.restoreWorker; self.restoreWorker = nil
  if worker then worker:cancelRestore() end
end

function Host:focusVisibleBackground(target, authorized)
  return self.started and require('lib.macos.desktop_background').request(self.hs, target, authorized)
end

function Host:focusVisibleTarget(target, authorized)
  local window = self.handleRegistry:resolve(target)
  if not window then return end
  return self:focus(window, target.lease, target.spaceId, false, nil, authorized, nil, nil, target, true)
end

function Host:focus(window, lease, spaceId, fullscreen, fullscreenOwner, restoredAuthority, provisional, closeRecovery, scoped, handoff)
  if scoped and (not lease or not restoredAuthority) then return end
  local requestedId = call(window, "id")
  if requestedId == nil then return end
  local record = self.handles[requestedId]
  if lease ~= nil and (not record or record.handle ~= window
    or not self:current(requestedId, lease, record.appLease, record.pid)) then return end
  if record and record.handle == window then
    local valid = self:_checkWindowValidity(requestedId, record, provisional, closeRecovery)
    if not record.active or self.handles[requestedId] ~= record then return end
    if lease ~= nil then
      if valid ~= true then return end
      local owner, kind = self:_owner(requestedId)
      local nativeFullscreen = call(window, "isFullScreen")
      if not owner or nativeFullscreen ~= (fullscreen == true)
        or (fullscreen and (kind ~= "fullscreen" or (fullscreenOwner and owner ~= fullscreenOwner)))
        or (not fullscreen and (kind ~= "user" or owner ~= spaceId)) then return end
      if restoredAuthority then
        local app = self.appResources[record.pid]
        if call(window, "isMinimized") ~= false or self:_appHidden(app and app.app) ~= false
          or (not scoped and not restoredAuthority()) then return end
      end
      if not self:current(requestedId, lease, record.appLease, record.pid) then return end
    end
  end
  self:_record("focusRequests")
  local ok, result
  if scoped then
    ok, result = pcall(DesktopFocus.request, self.hs, window, record, scoped, restoredAuthority, handoff, self.exactWindowFocus)
  else
    ok, result = pcall(window.focus, window)
  end
  if not ok or result == false then return end
  return self:observeFocus(requestedId, nil, restoredAuthority and record or nil)
end

function Host:_applyFrame(intent, current, record, window)
  local id, frame = intent.windowId, intent.frame
  local function authorized()
    local context = self.context
    local display = context.byDisplay and context.byDisplay[intent.displayId] or (not context.byDisplay and context)
    return (not current or current(intent)) and display and display.regularSpaceId == intent.spaceId
      and self.handleRegistry:resolve(intent) == window
      and self.handles[id] == record
      and (not record or (not record.tabOwnerless and record.tabSelected ~= false
        and self:current(id, record.lease, record.appLease, record.pid)))
  end
  if not authorized() then return end
  -- Readback at synchronization boundaries detects drift even when our last write matches.
  self:_record("frameQueries")
  local actual = call(window, "frame")
  local previous = self.frames[id]
  -- hs.window:setFrame floors each component before the zero-duration AX write.
  local same = actual and actual.x == math.floor(frame.x) and actual.y == math.floor(frame.y)
    and actual.w == math.floor(frame.w) and actual.h == math.floor(frame.h)
  self:_record("frameRequests")
  if not authorized() then return end
  if not same and (actual or not previous or previous.x ~= frame.x or previous.y ~= frame.y or previous.w ~= frame.w or previous.h ~= frame.h) then
    -- A manual Space move (or tab switch) can leave the cached route stale.
    -- For multiple displays, also reconfirm the Space is still visible on
    -- the display used to project this frame before mutating the exact window.
    if self:_soleOwner(id) ~= intent.spaceId then return end
    if self.context.displayOrder and #self.context.displayOrder > 1
      and moduleCall(self.hs.spaces.activeSpaceOnScreen, intent.displayId) ~= intent.spaceId then return end
    if not authorized() then return end
    window:setFrame(frame, 0)
    self:_record("frameWrites")
    if not authorized() then return end
  end
  self.frames[id] = { x = frame.x, y = frame.y, w = frame.w, h = frame.h }
end

function Host:execute(intents, current, mcDismissed)
  local focusFailed = false
  for _, intent in ipairs(intents) do
    if not current or current(intent) then
    local record = self.handles[intent.windowId]
    -- focus() validates its own exact target. For geometry, a nonreply from
    -- the validity read must not lead to more synchronous calls to that peer.
    local responsive = true
    if intent.kind == "frame" and record and (intent.lease == nil or intent.lease == record.lease)
      and self.managedObservers[intent.windowId] then
      responsive = self:_checkWindowValidity(intent.windowId, record) == true
    end
    if responsive and (not current or current(intent)) then
    -- Composition intents carry the committed target descriptor.
    local window = self.handleRegistry:resolve(intent)
    if window and intent.kind == "frame" then
      self:_applyFrame(intent, current, record, window)
    elseif window and intent.kind == "focus" then
      local scoped = (intent.keyboardLocal or intent.visibleLease) and intent or nil
      local authority = scoped and function() return mcDismissed and mcDismissed() and (not current or current(intent)) end
      local result = self:focus(window, intent.lease, intent.spaceId, false, nil, authority, nil, intent.closeRecovery,
        scoped, intent.visibleLease ~= nil)
      if result == nil then focusFailed = true end -- still apply current geometry
    elseif intent.kind == 'focus' and (intent.keyboardLocal or intent.visibleLease) then
      focusFailed = true -- missing exact target cannot commit a new keyboard selection
    end
    end
    end
  end
  if focusFailed then return false end
end

return Host
