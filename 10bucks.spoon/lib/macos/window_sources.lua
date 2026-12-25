-- Event and discovery methods of the window host. These produce readiness and
-- lifecycle observations; the host retains one identity/lease table throughout.
local Host = {}
local ax = require('lib.macos.ax_calls')
local call, moduleCall = ax.call, ax.moduleCall

local function asWindow(element)
  if not element then return nil end
  -- Verified on Hammerspoon 1.1.1 with Ghostty: application:newWatcher()
  -- delivers hs.window userdata for AXWindowCreated/AXFocusedWindowChanged.
  if type(element.id) == "function" and type(element.newWatcher) == "function" then return element end
  if type(element.asHSWindow) ~= "function" then return nil end
  local ok, window = pcall(element.asHSWindow, element)
  return ok and window or nil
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
  -- In multi-display mode a visibility snapshot only hints at discovery.
  -- An overlapping or stale listing must not admit into the wrong Space.
  local prior = membershipSet and retained and self.handleRegistry and self.handleRegistry:target(id, retained.lease)
  if membershipSet and not priorOwnerToken and (not prior or prior.spaceId == membershipSet[id])
    and not (self.context.displayOrder and #self.context.displayOrder > 1) then
    spaceId, spaceType = membershipSet[id], "user"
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
      if window then
        if self.captureCreated then self.captureCreated(window, record.app) end
        self:_creationReady(window, "created", callback)
      end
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

local function visibleRegular(context)
  local visible = {}
  if context.byDisplay then
    for id, display in pairs(context.byDisplay) do visible[id] = display.regularSpaceId end
  elseif context.regularSpaceId then visible[context.displayId or context.regularSpaceId] = context.regularSpaceId end
  return visible
end

function Host:reconcileDisplayOwners()
  for id, record in pairs(self.handles) do
    local target = record.active and self.handleRegistry:target(id, record.lease)
    if target then
      local owner = self:_soleOwner(id)
      if owner and owner ~= target.spaceId and self.handles[id] == record then
        self:_ready(record.handle, "bootstrap", self.windowCallback)
      end
    end
  end
end

function Host:subscribeExistingWindows(callback, bootstrap, attempt)
  local visible = visibleRegular(self.context)
  if bootstrap == false and (attempt == nil or attempt == 1) and next(visible)
    and not self:_checkRetainedApplications() then return { detach = function() end } end
  self.windowCallback = callback
  if bootstrap ~= false then
    self:_bootstrapWindows(callback)
    return { detach = function() end }
  end
  local members
  for _, spaceId in pairs(visible) do
    members = members or {}
    self:_record("bootstrapSpaceQueries")
    -- Each visible regular Space contributes hints; absence only defers admission.
    for _, id in ipairs(self.hs.spaces.windowsForSpace(spaceId) or {}) do members[id] = spaceId end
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
        local generation = self.generation
        local timer
        timer = self.hs.timer.doAfter(0.1, function()
          if self.discoveryTimer ~= timer then return end
          self.discoveryTimer = nil
          if self.started and generation == self.generation then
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
function Host:setContext(context)
  local previous = self.context
  local sameScope = previous and previous.displayId == context.displayId
    and previous.regularSpaceId == context.regularSpaceId
    and previous.nativeSpaceType == context.nativeSpaceType
  for id, token in pairs(self.readiness) do
    if sameScope then token.context = context else self:_cancelReadiness(id) end
  end
  -- Geometry/duplicate observations on this desktop must not cancel its finite
  -- discovery attempt. Only departure invalidates the outstanding retry.
  if previous and self.discoveryTimer then
    local before, after = visibleRegular(previous), visibleRegular(context)
    for id, space in pairs(before) do
      if after[id] ~= space then self.discoveryTimer:stop(); self.discoveryTimer = nil; break end
      after[id] = nil
    end
    if self.discoveryTimer and next(after) then self.discoveryTimer:stop(); self.discoveryTimer = nil end
  end
  self.context = context
  if sameScope and self.validityTarget then self.validityTarget.context = context
  else self:_cancelValidity() end
end

-- Native lifetime authority is independent of management (WIN-001/LIFE-003).
return Host
