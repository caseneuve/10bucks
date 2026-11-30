-- Concrete direct-AX host. Creation callbacks can deliver hs.window wrappers
-- or AX elements; conversion and native handles stay here. Focus signals trigger
-- a current native focus read rather than treating their payload as global focus.
local peerTimeout, recoveryTimeout = 0.005, 0.04 -- seconds, per retained AX element only
local Host = {}
Host.__index = Host

local function call(object, method, ...)
  if not object or type(object[method]) ~= "function" then return nil end
  local ok, value = pcall(object[method], object, ...)
  if ok then return value end
  return nil
end

local function asWindow(element)
  if not element then return nil end
  -- Verified on Hammerspoon 1.1.1 with Ghostty: application:newWatcher()
  -- delivers hs.window userdata for AXWindowCreated/AXFocusedWindowChanged.
  if type(element.id) == "function" and type(element.newWatcher) == "function" then return element end
  if type(element.asHSWindow) ~= "function" then return nil end
  local ok, window = pcall(element.asHSWindow, element)
  return ok and window or nil
end

local function moduleCall(fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, value = pcall(fn, ...)
  if ok then return value end
  return nil
end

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

function Host:_soleOwner(id)
  local spaces = self.hs.spaces
  self:_record("targetedOwnershipQueries")
  local owners = spaces and moduleCall(spaces.windowSpaces, id)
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
    title = call(window, "title"), displayId = self.context.displayId, spaceId = spaceId, spaceType = spaceType,
    nativeFullscreen = nativeFullscreen,
    minimized = minimized, appHidden = appHidden,
    role = call(window, "role"), subrole = call(window, "subrole"),
    modal = booleanOrNil(modal),
    movable = booleanOrNil(movable),
    resizable = booleanOrNil(resizable),
    selfProcess = pid == self.hs.processInfo.processID, origin = origin,
  }
end

function Host:_cancelReadiness(id)
  local token = self.readiness[id]
  if not token then return end
  self.readiness[id] = nil
  if token.timer then
    local timer = token.timer; token.timer = nil
    pcall(timer.stop, timer)
  end
end

function Host:_readinessAuthority(token, expected)
  local app, retained = self.appResources[token.pid], self.handles[token.id]
  return self.started and self.readiness[token.id] == token
    and self.generation == token.generation and self.context == token.context
    and app == token.appRecord and app.active and app.app == token.app
    and (not retained or (retained.active and retained.handle == token.window))
    and (not expected or (retained == expected and retained.lease == token.publishLease))
end

function Host:_readinessCurrent(token, expected)
  if not self:_readinessAuthority(token, expected) then return false end
  -- All potentially reentrant native reads precede the final pure authority
  -- check. Never use handles/app records captured before these reads.
  local id = call(token.window, "id")
  local app = call(token.window, "application")
  local valid = moduleCall(token.element and token.element.isValid, token.element)
  return id == token.id and app == token.app and valid ~= false
    and self:_readinessAuthority(token, expected)
end

-- Candidate lifetime is independent of provisional focus leases. A failed
-- focus probe may forget its handle without cancelling this creation token.
function Host:_creationReady(window, origin, callback, waitForCreation)
  local id, app = call(window, "id"), call(window, "application")
  if id == nil then return end
  local old = self.readiness[id]
  if old and old.window == window and old.app == app then
    if origin == "created" then
      old.origin = "created"
      if old.onCreation then old.onCreation() end
    end
    return
  end
  self:_cancelReadiness(id)
  local record = self:_acceptApp(app)
  if not record then return end
  local token = { id = id, window = window, app = app, pid = record.pid, appRecord = record,
    generation = self.generation, context = self.context, attempts = waitForCreation and 1 or 0, origin = origin,
    element = moduleCall(self.hs.axuielement.windowElement, window) }
  self.readiness[id] = token
  local attempt
  local function guardedAttempt()
    local ok, err = pcall(attempt)
    if not ok then
      if self.readiness[id] == token then self:_cancelReadiness(id) end
      error(err, 0)
    end
  end
  local function schedule(awaitCreation)
    if token.attempts >= 3 or not (self.hs.timer and self.hs.timer.doAfter) then
      self:_cancelReadiness(id); return
    end
    local timer, attemptNumber = nil, token.attempts
    timer = self.hs.timer.doAfter(0.1, function()
      if self.readiness[id] ~= token or token.timer ~= timer or token.attempts ~= attemptNumber then return end
      token.timer, token.onCreation = nil, nil
      guardedAttempt()
    end)
    if not timer then error("creation readiness timer allocation failed", 0) end
    if self.readiness[id] ~= token or not self:_readinessAuthority(token) then
      pcall(timer.stop, timer)
      if self.readiness[id] == token then self:_cancelReadiness(id) end
      return
    end
    token.timer = timer
    if awaitCreation then
      token.onCreation = function()
        token.timer, token.onCreation = nil, nil
        pcall(timer.stop, timer)
        guardedAttempt()
      end
    end
  end
  attempt = function()
    if not self:_readinessCurrent(token) then
      if self.readiness[id] == token then self:_cancelReadiness(id) end
      return
    end
    token.attempts = token.attempts + 1
    local outcome = self:_ready(window, token.origin, callback, nil, token)
    if self.readiness[id] ~= token then return end
    if not self:_readinessCurrent(token) or (outcome ~= "uncertain" and outcome ~= "await-creation") then
      self:_cancelReadiness(id); return
    end
    schedule(outcome == "await-creation")
  end
  if waitForCreation then schedule(true) else guardedAttempt() end
end

function Host:_observeFullscreen(id, record, fullscreen)
  if type(fullscreen) ~= "boolean" or fullscreen == record.knownFullscreen then return false end
  record.knownFullscreen, self.frames[id] = fullscreen, nil
  if fullscreen then record.needsRegularOwner = {} end
  return true
end

local function settleReadyRecord(record, metadata, accepted, needsRegularOwner)
  if accepted == "provisional" then record.provisional = true
  elseif accepted == "excluded" or accepted == true then record.provisional = nil end
  -- Completion from an older exit cannot clear a reentrant fullscreen entry.
  if accepted == true and metadata.spaceType == "user" and metadata.nativeFullscreen == false
    and record.needsRegularOwner == needsRegularOwner then
    record.needsRegularOwner = nil
  end
end

function Host:_ready(window, origin, callback, membershipSet, token, fullscreenTarget)
  local id = call(window, "id")
  if id == nil or (membershipSet and not membershipSet[id]) then return "rejected" end
  if token and not self:_readinessCurrent(token) then return "rejected" end
  -- A complete discovery still enumerates a conflicting same-PID app, but it
  -- cannot reuse the retained app lifetime to admit that app's windows.
  if not fullscreenTarget and not self:_acceptApp(call(window, "application")) then return "rejected" end
  local retained = self.handles[id]
  if fullscreenTarget and (id ~= fullscreenTarget.windowId or not retained or retained.lease ~= fullscreenTarget.lease) then
    return "rejected"
  end
  local priorFullscreen = retained and retained.knownFullscreen
  local priorOwnerToken = retained and retained.needsRegularOwner
  local spaceId, spaceType
  -- Activation membership is a discovery hint, not sole ownership on exit.
  if membershipSet and not priorOwnerToken then spaceId, spaceType = self.context.regularSpaceId, "user"
  else spaceId, spaceType = self:_owner(id) end
  if not spaceId or (fullscreenTarget and (spaceType ~= "fullscreen" or spaceId ~= fullscreenTarget.spaceId)) then return "uncertain" end
  if token and not self:_readinessCurrent(token) then return "rejected" end
  local metadata = self:_metadata(window, origin, spaceId, spaceType)
  if not metadata then return "uncertain" end
  -- A membership snapshot is not proof of sole regular ownership for a
  -- provisional row (or its subsequent independent reclassification).
  if membershipSet and ((metadata.minimized and metadata.subrole == "AXDialog") or (retained and retained.provisional)) then
    local owner, kind = self:_owner(id)
    if owner ~= spaceId or kind ~= "user" then return "uncertain" end
  end
  if token and not self:_readinessCurrent(token) then return "rejected" end
  local record = retained
  if fullscreenTarget then
    -- Ownership/metadata reads can retire this lease. Confirmation must not
    -- acquire a replacement identity for the old handle.
    if self.handles[id] ~= retained or metadata.id ~= id or metadata.application.pid ~= retained.pid then return "rejected" end
  else
    record = self:_remember(window)
    if not record then return "rejected" end
  end
  local tabGroup, tabOwners
  if spaceType == "user" then tabGroup, tabOwners = self:_tabFacts(id, record, true) end
  if token then
    token.publishLease = record.lease
    if not self:_readinessCurrent(token, record) then return "rejected" end
    -- No native operation between the pure authority check and publication.
  end
  if (retained and retained ~= record) or not self:current(id, record.lease, record.appLease, record.pid) then return "rejected" end
  -- Native reads above can have delivered a fullscreen transition reentrantly.
  if record.knownFullscreen ~= priorFullscreen or record.needsRegularOwner ~= priorOwnerToken then return "uncertain" end
  -- Publication may defer; keep the same candidate identity and retry budget.
  self:_observeFullscreen(id, record, metadata.nativeFullscreen)
  local needsRegularOwner = record.needsRegularOwner
  local ok, accepted = pcall(callback, { kind = "ready", metadata = metadata, handle = window, resource = record.lease,
    appResource = record.appLease, creationGraceElapsed = token and token.attempts > 1,
    tabGroup = tabGroup, tabOwners = tabOwners })
  local deferred = accepted == "uncertain" or accepted == "await-creation"
  if token and not deferred and self.readiness[id] == token then self:_cancelReadiness(id) end
  if not ok then error(accepted, 0) end
  if deferred then return accepted end
  settleReadyRecord(record, metadata, accepted, needsRegularOwner)
  if accepted == "excluded" then return accepted end
  return accepted == false and "rejected" or "ready"
end

function Host:subscribeWindow(window, callback)
  local record = self:_remember(window)
  local id, generation = call(window, "id"), self.generation
  if not record or id == nil then return nil end
  if record.subscription then return record.subscription end
  if record.windowAttachment then return nil end
  -- Verified by read-only installed-runtime query: focused hs.window.newWatcher
  -- is a function, its AX element's newWatcher is nil, and application.newWatcher
  -- is a function. Installed hs.window.filter source also calls win:newWatcher.
  -- The AX element is retained only for metadata; wrapper source is not evidence
  -- that a different userdata exposes the same method (Canary A proved it does not).
  if not id or type(window.newWatcher) ~= "function" then return nil end
  self:_observeFullscreen(id, record, call(window, "isFullScreen"))
  -- Attachment currentness is narrower than the accepted window lifetime. A
  -- watcher whose start failed may still deliver a queued callback after retry.
  local attachment = {}
  record.windowAttachment = attachment
  local ok, watcher = pcall(window.newWatcher, window, function(_, event)
    -- Aggregate raw delivery before resource guards, so acceptance can separate
    -- a missing native close signal from a stale callback rejected by us.
    if event == "AXUIElementDestroyed" then self:_record("rawWindowDestroyed") end
    if not self.started or generation ~= self.generation or not record.active or self.handles[id] ~= record
      or record.windowAttachment ~= attachment then
      if event == "AXUIElementDestroyed" then self:_record("staleWindowDestroyed") end
      return
    end
    local kinds = { AXUIElementDestroyed = "destroyed", AXWindowMiniaturized = "minimized", AXWindowDeminiaturized = "restored", AXTitleChanged = "titleChanged" }
    if event == "AXUIElementDestroyed" then
      local token = self.readiness[id]
      if token and token.window == window then self:_cancelReadiness(id) end
      -- The composition must reduce and route this authoritative fact before
      -- releaseWindow invalidates this lease and forgets its native handle.
      callback({ kind = "destroyed", id = id, resource = record.lease,
        presentationResource = self.presentationWindow == window and self.presentationLease or nil })
    elseif event == "AXWindowMiniaturized" or event == "AXWindowDeminiaturized" then
      if event == "AXWindowMiniaturized" and self.validityTarget and self.validityTarget.record == record then self:_cancelValidity() end
      self.frames[id] = nil; callback({ kind = kinds[event], id = id, resource = record.lease,
        presentationResource = self.presentationWindow == window and self.presentationLease or nil })
    elseif event == "AXWindowResized" then
      local fullscreen = call(window, "isFullScreen")
      if self:_observeFullscreen(id, record, fullscreen) then
        if fullscreen and self.validityTarget and self.validityTarget.record == record then self:_cancelValidity() end
        callback({ kind = fullscreen and "enteredNativeFullscreen" or "exitedNativeFullscreen", id = id, resource = record.lease,
          presentationResource = self.presentationWindow == window and self.presentationLease or nil })
      end
    elseif kinds[event] == "titleChanged" then callback({ kind = "titleChanged", id = id, title = call(window, "title") or "", resource = record.lease,
      presentationResource = self.presentationWindow == window and self.presentationLease or nil })
    elseif kinds[event] then callback({ kind = kinds[event], id = id, resource = record.lease,
      presentationResource = self.presentationWindow == window and self.presentationLease or nil }) end
  end)
  if not ok or not watcher then if record.windowAttachment == attachment then record.windowAttachment = nil end; return nil end
  local started, subscription = pcall(self._startOwned, self, watcher,
    { "AXUIElementDestroyed", "AXWindowMiniaturized", "AXWindowDeminiaturized", "AXTitleChanged", "AXWindowResized" })
  if not started then if record.windowAttachment == attachment then record.windowAttachment = nil end; error(subscription, 0) end
  if not self:current(id, record.lease, record.appLease, record.pid) or record.windowAttachment ~= attachment then subscription.detach(); return nil end
  local ownedSubscription = subscription
  subscription = { detach = function()
    if record.windowAttachment == attachment then
      record.windowAttachment = nil
      if self.managedObservers[id] and self.managedObservers[id].attachment == attachment then self.managedObservers[id] = nil end
      if record.subscription == subscription then record.subscription = nil end
    end
    ownedSubscription.detach()
  end }
  record.windowAttachment = attachment
  subscription.initialNativeFullscreen, subscription.resource = record.knownFullscreen, record.lease
  record.subscription = subscription
  -- A full lifecycle observer supersedes the focused-excluded title-only one.
  if self.presentationId == id and self.presentationWindow == window and self.presentationSubscription then
    self.presentationSubscription.detach()
    self.presentationSubscription = nil
  end
  self:_trackValidity()
  return subscription
end

function Host:_attachApp(app, callback)
  local generation = self.generation
  local record = self:_acceptApp(app)
  if not record then return nil end
  if record.subscription or record.appAttachment then return record end
  -- Read-only runtime preflight separately requires application.newWatcher on
  -- the focused app. An ordinary running/background application may still not expose an AX watcher.
  -- Its absence is uncertainty: defer it without disturbing other apps.
  local attachment = {}
  record.appAttachment = attachment
  local ok, watcher = pcall(app.newWatcher, app, function(element, event)
    if not self.started or generation ~= self.generation or not record.active or self.appResources[record.pid] ~= record
      or record.appAttachment ~= attachment then return end
    if event == "AXWindowCreated" then
      local window = asWindow(element)
      if window then self:_creationReady(window, "created", callback) end
    elseif event == "AXFocusedWindowChanged" then
      -- A missed close may no longer be the last presentation by the time
      -- focus signals arrive. Check only this event app's retained AX resources.
      self:_checkApplicationWindows(record.pid, record.lease)
      -- Payload is not global focus; sample independently after removal commits.
      self:observeFocus()
    elseif event == "AXMainWindowChanged" then
      self:observeFocus(nil, record.pid)
    end
  end)
  if not ok or not watcher then if record.appAttachment == attachment then record.appAttachment = nil end; return record end
  if not self.started or generation ~= self.generation or not record.active or self.appResources[record.pid] ~= record then pcall(watcher.stop, watcher); return nil end
  local started, subscription = pcall(self._startOwned, self, watcher, { "AXWindowCreated", "AXFocusedWindowChanged", "AXMainWindowChanged" })
  if not started then if record.appAttachment == attachment then record.appAttachment = nil end; error(subscription, 0) end
  if not self.started or generation ~= self.generation or not record.active or self.appResources[record.pid] ~= record then subscription.detach(); return nil end
  local ownedSubscription = subscription
  subscription = { detach = function()
    if record.appAttachment == attachment then
      record.appAttachment = nil
      if record.subscription == subscription then record.subscription = nil end
    end
    ownedSubscription.detach()
  end }
  record.appAttachment = attachment
  record.subscription = subscription
  return record
end

function Host:_publishTermination(record)
  local callback, owner, generation, context = self.applicationCallback, self.applicationOwner, self.generation, self.context
  if not callback or not self:appCurrent(record.pid, record.lease) or self.appResources[record.pid] ~= record then return end
  for id, token in pairs(self.readiness) do if token.appRecord == record then self:_cancelReadiness(id) end end
  if self.presentationApp == record.app then self:_observePresentation(nil, nil, nil, nil) end
  if self.generation ~= generation or self.context ~= context or self.applicationOwner ~= owner
    or not self:appCurrent(record.pid, record.lease) or self.appResources[record.pid] ~= record then return end
  callback({ kind = "terminated", pid = record.pid, resource = record.lease })
end

function Host:_checkRetainedApplications()
  local generation, context, callback, owner = self.generation, self.context, self.applicationCallback, self.applicationOwner
  local function current()
    return self.started and self.generation == generation and self.context == context and self.applicationOwner == owner
  end
  if not callback then return current() end
  local records = {}
  for _, record in pairs(self.appResources) do records[#records + 1] = record end
  for _, record in ipairs(records) do
    if not current() then return false end
    if record.active and self.appResources[record.pid] == record then
      self:_record("targetedApplicationLivenessQueries")
      local running = call(record.app, "isRunning")
      if not current() then return false end
      -- HS 1.1.1 checks PID existence: true (including PID reuse) is not
      -- lifetime proof. Only explicit false retires; errors/nil retain.
      if running == false and record.active and self.appResources[record.pid] == record then
        self:_publishTermination(record)
      end
    end
  end
  return current()
end

function Host:_cancelActivationFocus()
  local pending = self.activationFocus
  self.activationFocus = nil
  if pending and pending.timer then pending.timer:stop() end
end

function Host:_activationFocus(app)
  if self.activationFocus and self.activationFocus.app == app then return end
  self:_cancelActivationFocus()
  local pending = { app = app }
  self.activationFocus = pending
  local function reconcile(attempt)
    self:observeFocus(nil, nil, nil, attempt > 0 and pending or nil)
    if self.activationFocus ~= pending then return end
    if attempt == 6 or not (self.hs.timer and self.hs.timer.doAfter) then
      self:_cancelActivationFocus(); return
    end
    local timer
    timer = self.hs.timer.doAfter(math.min(0.1 * 2^attempt, 0.5), function()
      if self.activationFocus ~= pending or pending.timer ~= timer then return end
      pending.timer = nil
      reconcile(attempt + 1)
    end)
    pending.timer = timer
  end
  reconcile(0)
end

function Host:subscribeApplications(callback)
  self:_cancelActivationFocus()
  local generation, owner = self.generation, {}
  self.applicationCallback, self.applicationOwner = callback, owner
  local watcher = self.hs.application.watcher.new(function(_, event, app)
    if not self.started or generation ~= self.generation or self.applicationOwner ~= owner or not app then return end
    local pid = call(app, "pid")
    if event == self.hs.application.watcher.launched then
      if self.windowCallback then
        -- One launch-scoped scan closes the attach-vs-first-window race. This
        -- is event-triggered and app-local: no timer, global rescan, or poll.
        local attached, record = pcall(self._attachApp, self, app, self.windowCallback)
        if not attached then record = self.appResources[call(app, "pid")] end
        if record then
          local ok, windows = pcall(app.allWindows, app)
          if ok and type(windows) == "table" then
            for _, window in ipairs(windows) do
              self:_creationReady(window, "targetedReadiness", self.windowCallback)
            end
          end
        end
      end
    elseif event == self.hs.application.watcher.activated then
      self:_activationFocus(app)
    elseif event == self.hs.application.watcher.terminated then
      if self.activationFocus and self.activationFocus.app == app then self:_cancelActivationFocus() end
      local record = self.appResources[pid]
      -- A deferred presentation may be a different same-PID source from the
      -- accepted app record. End only that presentation; never fan out a PID
      -- lifecycle fact to the retained app A.
      if self.presentationApp == app and not (record and record.active and record.app == app) then
        local id, presentationResource = self.presentationId, self.presentationLease
        self:_observePresentation(nil, nil, nil, nil)
        if id ~= nil and presentationResource ~= nil and self.windowCallback then
          self.windowCallback({ kind = "presentationEnded", id = id, presentationResource = presentationResource })
        end
      end
      -- The global watcher gives a PID, so require the delivered application
      -- object to equal the retained live resource. Mismatch is uncertainty;
      -- a later independent discovery may attach only after this lifetime ends.
      if record and record.active and record.app == app then
        self:_publishTermination(record)
      end
    elseif event == self.hs.application.watcher.hidden then
      local target = self.validityTarget
      if target and target.appRecord.app == app then self:_cancelValidity() end
      local record = self.appResources[pid]
      if record and record.active and record.app == app then callback({ kind = "hidden", pid = pid, resource = record.lease }) end
    elseif event == self.hs.application.watcher.unhidden then
      local record = self.appResources[pid]
      if record and record.active and record.app == app then callback({ kind = "unhidden", pid = pid, resource = record.lease }) end
    end
  end)
  local subscription = self:_startOwned(watcher)
  if not self.started or self.generation ~= generation then
    if self.applicationOwner == owner then self.applicationCallback, self.applicationOwner = nil, nil end
  end
  return { detach = function()
    if self.applicationOwner == owner then
      self:_cancelActivationFocus()
      self.applicationCallback, self.applicationOwner = nil, nil
    end
    subscription.detach()
  end }
end

function Host:discoveryStatus()
  local s = self.startupDiscovery or { pending = false, complete = false, unresolvedCount = 0, reason = "not-started" }
  return { pending = s.pending, complete = s.complete, unresolvedCount = s.unresolvedCount, reason = s.reason }
end

function Host:_bootstrapWindows(callback)
  local factory = self.nativeDiscovery or require("lib.macos.regular_discovery")
  local generation, candidates, seen, missing = self.generation, {}, {}, {}
  local function bootstrapCurrent()
    return self.started and generation == self.generation
  end
  local function finish(count, reason)
    self.startupDiscovery = { pending = false, complete = count == 0 and not reason,
      unresolvedCount = count, reason = reason }
  end
  if not bootstrapCurrent() then return end
  self.startupDiscovery = { pending = true, complete = false, unresolvedCount = 0 }
  -- Missing startup hints prevent discovery, not future lifecycle observation.
  self:_record("bootstrapApplicationQueries")
  local apps = self.hs.application.runningApplications()
  for _, app in ipairs(apps) do
    if not bootstrapCurrent() then return end
    pcall(self._attachApp, self, app, callback)
  end
  if not bootstrapCurrent() then return end

  local topology = moduleCall(self.hs.spaces.allSpaces)
  if not bootstrapCurrent() then return end
  local inventory = moduleCall(factory.inventory)
  if not bootstrapCurrent() then return end
  if type(topology) ~= "table" or type(inventory) ~= "table" then
    return finish(0, "inventory-unavailable")
  end
  local listed, fullscreenPids = {}, {}
  for _, spaces in pairs(topology) do
    for _, space in ipairs(spaces) do
      local kind = moduleCall(self.hs.spaces.spaceType, space)
      if not bootstrapCurrent() then return end
      if not kind then
        return finish(0, "ownership-unavailable")
      end
      if kind == "user" or kind == "fullscreen" then
        local ids = moduleCall(self.hs.spaces.windowsForSpace, space)
        if not bootstrapCurrent() then return end
        if type(ids) ~= "table" then
          return finish(0, "ownership-unavailable")
        end
        for _, id in ipairs(ids) do listed[id] = kind end
      end
    end
  end
  for _, row in ipairs(inventory) do
    if listed[row.windowId] and row.pid ~= self.hs.processInfo.processID then
      candidates[row.windowId] = row
      if listed[row.windowId] == "fullscreen" then fullscreenPids[row.pid] = true end
    end
  end
  for _, app in ipairs(apps) do
    if not bootstrapCurrent() then return end
    local pid = call(app, "pid")
    local function accept(window, fullscreenOnly)
      if not bootstrapCurrent() then return end
      local id = call(window, "id")
      local candidate = candidates[id]
      if candidate and not seen[id] and candidate.pid == pid
        and (not fullscreenOnly or (listed[id] == "fullscreen" and call(window, "application") == app)) then
        local outcome = self:_ready(window, "bootstrap", callback)
        seen[id] = outcome == "ready" or outcome == "excluded"
      end
    end
    local windows = call(app, "allWindows")
    if type(windows) == "table" then for _, window in ipairs(windows) do accept(window) end end
    -- A background app can expose its fullscreen main window but no AXWindows.
    -- Reading this attribute neither activates the app nor requests focus.
    if fullscreenPids[pid] and bootstrapCurrent() then
      accept(call(app, "mainWindow"), true)
    end
  end
  if not bootstrapCurrent() then return end
  local captured = {}
  for id, row in pairs(candidates) do
    if not seen[id] then
      missing[#missing + 1] = { pid = row.pid, windowId = id }
      captured[row.pid] = self.appResources[row.pid]
    end
  end
  -- Scheduling only: normal-level hints get the finite budget first. Every
  -- listed foreign candidate remains required, including higher-level rows.
  table.sort(missing, function(a, b)
    local normalA = candidates[a.windowId].layer == 0
    local normalB = candidates[b.windowId].layer == 0
    if normalA ~= normalB then return normalA end
    if a.pid ~= b.pid then return a.pid < b.pid end
    return a.windowId < b.windowId
  end)
  if #missing == 0 then finish(0); return end
  local job = moduleCall(factory.create, missing)
  if not bootstrapCurrent() then
    if job then call(job, "cancel") end
    return
  end
  if not job then finish(#missing, "resolution-unavailable"); return end
  self.discoveryJob = job
  local clock = self.hs.timer and self.hs.timer.absoluteTime
    and function() return self.hs.timer.absoluteTime() / 1e9 end or os.clock
  local deadline, timer = clock() + 1, nil
  local function current()
    return self.started and generation == self.generation and self.discoveryJob == job
  end
  local function settle(count, reason)
    if not current() then return end
    if timer then pcall(timer.stop, timer); timer = nil end
    call(job, "cancel")
    if not current() then return end
    self.discoveryJob, self.startupTimer = nil, nil
    finish(count, reason)
    if count == 0 and not reason then self:observeFocus() end
  end
  local poll
  poll = function()
    if not current() then return end
    self.startupTimer, timer = nil, nil
    local ok = pcall(function()
      if clock() >= deadline then settle(#missing, "resolution-timeout"); return end
      local result = job:poll()
      if not current() then return end
      if result and result.done then
        local unresolved = #missing
        for _, row in ipairs(result.results or {}) do
          if not current() then return end
          local candidate, app = candidates[row.windowId], captured[row.pid]
          local window = candidate and candidate.pid == row.pid and not seen[row.windowId] and asWindow(row.ax)
          if not current() then return end
          if window and app and app.active and self.appResources[row.pid] == app
            and call(window, "id") == row.windowId and call(window, "application") == app.app then
            if not current() then return end
            local outcome = self:_ready(window, "bootstrap", callback)
            if outcome == "ready" or outcome == "excluded" then
              seen[row.windowId] = true; unresolved = unresolved - 1
            end
          end
        end
        settle(unresolved, unresolved > 0 and "unresolved-candidates" or nil)
      else
        timer = assert(self.hs.timer.doAfter(0.01, poll), "discovery timer unavailable")
        if current() then self.startupTimer = timer else pcall(timer.stop, timer) end
      end
    end)
    if not ok then settle(#missing, "resolution-failed") end
  end
  poll()
end

function Host:subscribeExistingWindows(callback, bootstrap, attempt)
  if bootstrap == false and (attempt == nil or attempt == 1) and self.context.regularSpaceId
    and not self:_checkRetainedApplications() then return { detach = function() end } end
  self.windowCallback = callback
  if bootstrap ~= false then
    self:_bootstrapWindows(callback)
    return { detach = function() end }
  end
  local members
  if self.context.regularSpaceId then
    members = {}
    self:_record("bootstrapSpaceQueries")
    -- One relevant regular-Space snapshot; absence only defers admission.
    for _, id in ipairs(self.hs.spaces.windowsForSpace(self.context.regularSpaceId) or {}) do members[id] = true end
  end
  if bootstrap == false then
    if not members then return { detach = function() end } end
    local unknown = {}
    for id in pairs(members) do
      local record = self.handles[id]
      if record and record.active then
        self:_ready(record.handle, "bootstrap", callback, members)
      else unknown[id] = true end
    end
    if next(unknown) then
      local unresolved = false
      -- WindowServer rows are discovery hints only. Missing rows never remove
      -- members or imply death; AX readiness independently confirms admission.
      self:_record("discoveryOwnerQueries")
      local rows = moduleCall(self.hs.window.list, true)
      local owners = {}
      for _, row in ipairs(type(rows) == "table" and rows or {}) do
        if unknown[row.kCGWindowNumber] and type(row.kCGWindowOwnerPID) == "number" then
          owners[row.kCGWindowOwnerPID] = true
        end
      end
      for pid in pairs(owners) do
        local app = moduleCall(self.hs.application.applicationForPID, pid)
        local record = app and self:_acceptApp(app)
        if record then
          pcall(self._attachApp, self, app, callback)
          self:_record("discoveryApplicationQueries")
          local ok, windows = pcall(app.allWindows, app)
          if ok and type(windows) == "table" then
            for _, window in ipairs(windows) do self:_ready(window, "bootstrap", callback, members) end
          end
        end
      end
      for id in pairs(unknown) do if not self.handles[id] then unresolved = true; break end end
      -- WindowServer exposure can lag the Space callback. A short, bounded
      -- retry belongs to this activation only; never a permanent discovery poll.
      attempt = attempt or 1
      if unresolved and attempt < 3 and self.hs.timer and self.hs.timer.doAfter then
        if self.discoveryTimer then self.discoveryTimer:stop() end
        local generation, context = self.generation, self.context
        local timer
        timer = self.hs.timer.doAfter(0.1, function()
          if self.discoveryTimer ~= timer then return end
          self.discoveryTimer = nil
          local current = self.context
          if self.started and generation == self.generation and current
            and current.displayId == context.displayId and current.regularSpaceId == context.regularSpaceId
            and current.spaceType == context.spaceType then
            self:subscribeExistingWindows(callback, false, attempt + 1)
          end
        end)
        self.discoveryTimer = timer
      end
    end
    return { detach = function() end }
  end
  self:_bootstrapWindows(callback)
  return { detach = function() end }
end

function Host:probeReadiness(id, callback)
  local record = self.handles[id]
  local priorFullscreen = record and record.knownFullscreen
  local priorOwnerToken = record and record.needsRegularOwner
  local spaceId, spaceType
  if record then spaceId, spaceType = self:_owner(id) end
  local metadata = spaceId and self:_metadata(record.handle, "targetedReadiness", spaceId, spaceType)
  local tabGroup, tabOwners
  if metadata then
    self:_remember(record.handle)
    if spaceType == "user" then tabGroup, tabOwners = self:_tabFacts(id, record, true) end
  end
  if metadata and self:current(id, record.lease, record.appLease, record.pid)
    and record.knownFullscreen == priorFullscreen and record.needsRegularOwner == priorOwnerToken then
    self:_observeFullscreen(id, record, metadata.nativeFullscreen)
    local needsRegularOwner = record.needsRegularOwner
    local admitted = callback(metadata, record.handle, record.lease, record.appLease, tabGroup, tabOwners)
    settleReadyRecord(record, metadata, admitted, needsRegularOwner)
    -- Admission does not change MRU. Observe again only after the independent
    -- fullscreen readiness transaction, guarding against intervening focus.
    if admitted == true and spaceType == "fullscreen" then self:observeFocus(id)
    elseif admitted == "await-creation" and self.windowCallback and self:current(id, record.lease, record.appLease, record.pid) then
      -- Native focus can precede AXWindowCreated. Only an unknown window
      -- matching the create rule gets this one initial readiness grace.
      self:_creationReady(record.handle, "targetedReadiness", self.windowCallback, true)
    end
  else callback(nil, nil, record and record.lease, record and record.appLease) end
  return { detach = function() end }
end

-- The handoff may outlast resize-time ownership uncertainty. Probe only this
-- retained lease and publish readiness only for the expected fullscreen Space.
function Host:confirmFullscreenOwner(target, spaceId)
  local record = self.handles[target.windowId]
  if not self.windowCallback or not record or record.lease ~= target.lease
    or not self:current(target.windowId, target.lease, record.appLease, record.pid) then return end
  self:_ready(record.handle, "targetedReadiness", self.windowCallback, nil, nil,
    { windowId = target.windowId, lease = target.lease, spaceId = spaceId })
end

function Host:setContext(context)
  local previous = self.context
  local sameScope = previous and previous.displayId == context.displayId
    and previous.regularSpaceId == context.regularSpaceId
    and previous.spaceType == context.spaceType
  for id, token in pairs(self.readiness) do
    if sameScope then token.context = context else self:_cancelReadiness(id) end
  end
  -- Geometry/duplicate observations on this desktop must not cancel its finite
  -- discovery attempt. Only departure invalidates the outstanding retry.
  if not sameScope and self.discoveryTimer then self.discoveryTimer:stop(); self.discoveryTimer = nil end
  self.context = context
  if sameScope and self.validityTarget then self.validityTarget.context = context
  else self:_cancelValidity() end
end

-- Native lifetime authority is independent of management (WIN-001/LIFE-003).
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

function Host:focus(window, lease, spaceId, fullscreen, fullscreenOwner, restoredAuthority, provisional, closeRecovery)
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
          or not restoredAuthority() then return end
      end
      if not self:current(requestedId, lease, record.appLease, record.pid) then return end
    end
  end
  self:_record("focusRequests")
  local ok, result = pcall(window.focus, window)
  if not ok or result == false then return end
  return self:observeFocus(requestedId, nil, restoredAuthority and record or nil)
end

function Host:_applyFrame(intent, current, record, window)
  local id, frame = intent.windowId, intent.frame
  local function authorized()
    return (not current or current(intent)) and self.context.regularSpaceId == intent.spaceId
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
  local same = actual and actual.x == frame.x and actual.y == frame.y and actual.w == frame.w and actual.h == frame.h
  self:_record("frameRequests")
  if not authorized() then return end
  if not same and (actual or not previous or previous.x ~= frame.x or previous.y ~= frame.y or previous.w ~= frame.w or previous.h ~= frame.h) then
    -- A manual Space move (or tab switch) can leave the cached route stale.
    -- Only validate a prospective write. The active context already identifies
    -- the regular Space; no topology read or readiness publication is needed here.
    if self:_soleOwner(id) ~= intent.spaceId or not authorized() then return end
    window:setFrame(frame, 0)
    self:_record("frameWrites")
    if not authorized() then return end
  end
  self.frames[id] = { x = frame.x, y = frame.y, w = frame.w, h = frame.h }
end

function Host:execute(intents, current)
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
      local result = self:focus(window, intent.lease, intent.spaceId, false, nil, nil, nil, intent.closeRecovery)
      if result == nil then focusFailed = true end -- still apply current geometry
    end
    end
    end
  end
  if focusFailed then return false end
end

return Host
