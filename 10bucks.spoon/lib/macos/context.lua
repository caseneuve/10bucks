local Context = {}

local function displayContext(display, selected, displayId, bySpace)
  assert(display and type(display.Spaces) == "table" and type(display["Current Space"]) == "table",
    "10bucks requires complete display Space topology")
  local space = display["Current Space"].ManagedSpaceID
  local spaceType, regularPositions, fullSpaceIds
  assert(space ~= nil, "10bucks requires an active Space")
  regularPositions, fullSpaceIds = {}, {}
  for _, item in ipairs(display.Spaces) do
    local id = item.ManagedSpaceID
    local validId = (type(id) == "number" and id > 0 and id % 1 == 0) or (type(id) == "string" and id ~= "")
    assert(validId and not bySpace[id] and (item.type == 0 or item.type == 4),
      "10bucks requires complete unambiguous Space topology")
    bySpace[id] = displayId
    fullSpaceIds[#fullSpaceIds + 1] = id
    if item.ManagedSpaceID == space then spaceType = item.type == 0 and "user" or item.type == 4 and "fullscreen" or nil end
    if item.type == 0 then regularPositions[#regularPositions + 1] = item.ManagedSpaceID end
  end
  assert(spaceType == "user" or spaceType == "fullscreen", "10bucks requires a regular or native fullscreen Space")
  -- hs.geometry exposes x/y/w/h through its metatable while pairs() exposes
  -- private _x/_y/_w/_h storage. Keep only primitive geometry across the
  -- adapter boundary so downstream defensive copies preserve the work area.
  local frame, fullFrame = selected:frame(), selected:fullFrame()
  local workArea = { x = frame.x, y = math.max(frame.y, fullFrame.y + 32), w = frame.w,
    h = math.max(0, frame.h - math.max(0, math.max(frame.y, fullFrame.y + 32) - frame.y)) }
  assert(type(workArea.x) == "number" and type(workArea.y) == "number"
      and type(workArea.w) == "number" and type(workArea.h) == "number",
    "10bucks display frame must provide numeric x/y/w/h")
  assert(type(fullFrame.x) == "number" and type(fullFrame.y) == "number" and type(fullFrame.w) == "number",
    "10bucks display fullFrame must provide numeric x/y/w/h")
  return { displayId = displayId, regularSpaceId = spaceType == "user" and space or nil,
    workArea = workArea, barFrame = { x = fullFrame.x, y = fullFrame.y, w = fullFrame.w, h = 32 },
    regularPositions = regularPositions, regularSpaceIds = regularPositions, fullSpaceIds = fullSpaceIds,
    nativeSpaceId = space, nativeSpaceType = spaceType }
end

function Context.snapshot(hs, builtInDisplayUUID)
  assert(type(builtInDisplayUUID) == "string" and builtInDisplayUUID ~= "",
    "10bucks requires config.builtInDisplayUUID before switching runtime")
  local connected = {}
  for _, screen in ipairs(hs.screen.allScreens()) do
    local id = screen:getUUID()
    assert(type(id) == "string" and id ~= "" and not connected[id], "10bucks requires unambiguous display identities")
    connected[id] = screen
  end
  -- One native read (POC-003); mismatched screen/Space inventories are not
  -- authoritative during a configuration transition.
  local topology = assert(hs.spaces.data_managedDisplaySpaces(), "10bucks requires managed Space topology")
  local byDisplay, bySpace, displayOrder = {}, {}, {}
  for _, display in ipairs(topology) do
    local id = display["Display Identifier"]
    assert(connected[id] and not byDisplay[id], "10bucks requires matching screen and Space topology")
    byDisplay[id] = displayContext(display, connected[id], id, bySpace)
    displayOrder[#displayOrder + 1] = id
  end
  for id in pairs(connected) do assert(byDisplay[id], "10bucks requires Space topology for each connected display") end
  for index, id in ipairs(displayOrder) do
    if id == builtInDisplayUUID then
      table.remove(displayOrder, index); table.insert(displayOrder, 1, id); break
    end
  end
  -- With the lid closed only connected displays have geometry or Spaces.
  local anchor = assert(byDisplay[displayOrder[1]], "10bucks requires a connected display")
  local context = { byDisplay = byDisplay, bySpace = bySpace, displayOrder = displayOrder }
  for key, value in pairs(anchor) do context[key] = value end
  return context
end

function Context.keyboard(hs, context)
  if not context then return end
  -- This is a native keyboard-Space read, not pointer location, app frontness,
  -- or a guess from a visible desktop (even on one display).
  local read = hs.spaces.focusedSpace
  if not read then return end
  local ok, id = pcall(read)
  local display = ok and id and context.byDisplay[context.bySpace[id]]
  if display and display.nativeSpaceId == id then return display end
end

function Context.missionControlDismissed(hs)
  local ok, dismissed = pcall(function()
    local apps = hs.application.applicationsForBundleID("com.apple.dock")
    if not apps or #apps ~= 1 then return false end
    local dock = hs.axuielement.applicationElement(apps[1])
    local children = dock and dock:attributeValue("AXChildren")
    if type(children) ~= "table" then return false end
    for _, child in ipairs(children) do
      local id, err = child:attributeValue("AXIdentifier")
      if err or id == "mc" then return false end
    end
    return true
  end)
  return ok and dismissed == true
end

-- The Space watcher owns only confirmed context changes. It deliberately does
-- not infer a new scope from a watcher payload: a fresh explicit snapshot is
-- the confirmation boundary.
-- Dock destruction is a proved reconciliation trigger, not UI ownership or liveness.
function Context.watch(hs, builtInDisplayUUID, callback, onDockBoundary)
  assert(type(callback) == "function", "context watcher requires a callback")
  assert(hs.spaces.watcher and hs.spaces.watcher.new,
    "10bucks requires hs.spaces.watcher for active-Space context")
  local watcher, screenWatcher, dockObserver, appWatcher, dockPid, stopped, generation
  local boundaryError
  stopped, generation = false, 0
  local function detach()
    if stopped then return end
    stopped, generation = true, generation + 1
    if watcher and watcher.stop then pcall(watcher.stop, watcher) end
    if screenWatcher and screenWatcher.stop then pcall(screenWatcher.stop, screenWatcher) end
    if dockObserver then pcall(dockObserver.stop, dockObserver); dockObserver = nil end
    if appWatcher then pcall(appWatcher.stop, appWatcher); appWatcher = nil end
  end
  -- Own both event sources before start. A screen change updates geometry and
  -- cached positions even when the active Space ID itself is unchanged.
  local function refresh(screenChanged)
    local captured = generation
    if stopped then return end
    local ok, snapshot = pcall(Context.snapshot, hs, builtInDisplayUUID)
    if stopped or captured ~= generation then return end
    callback(ok and snapshot or nil, captured, screenChanged == true)
  end
  watcher = hs.spaces.watcher.new(refresh)
  assert(hs.screen.watcher and hs.screen.watcher.new, "10bucks requires hs.screen.watcher for bar geometry")
  screenWatcher = hs.screen.watcher.new(function() refresh(true) end)
  local ok, err = pcall(watcher.start, watcher)
  if not ok then detach(); error(err, 0) end
  ok, err = pcall(screenWatcher.start, screenWatcher)
  if not ok then detach(); error(err, 0) end
  if onDockBoundary then
    local function boundary()
      if stopped then return end
      local captured = generation
      local success, context = pcall(Context.snapshot, hs, builtInDisplayUUID)
      local delivered, failure = pcall(onDockBoundary, success and context or nil)
      if not delivered then boundaryError = tostring(failure) end
      if not success then boundaryError = tostring(context) end
      if not stopped and captured == generation then
        delivered, failure = pcall(callback, success and context or nil, captured)
        if not delivered then boundaryError = tostring(failure) end
      end
    end
    local function attach(app)
      if dockObserver then pcall(dockObserver.stop, dockObserver); dockObserver = nil end
      dockPid = app:pid()
      local owned
      local success, failure = pcall(function()
        owned = hs.axuielement.observer.new(dockPid)
        dockObserver = owned -- register ownership before callback/start
        owned:callback(function(_, _, notification)
          if stopped or dockObserver ~= owned then return end
          if notification == "AXUIElementDestroyed" then boundary() end
        end)
        assert(owned:addWatcher(hs.axuielement.applicationElement(app), "AXUIElementDestroyed"), "Dock boundary registration failed")
        assert(owned:start(), "Dock boundary observer start failed")
      end)
      if not success then
        if owned then pcall(owned.stop, owned) end
        dockObserver = nil; boundaryError = tostring(failure)
      else boundaryError = nil end
      return success, failure
    end
    ok, err = pcall(function()
      appWatcher = hs.application.watcher.new(function(_, event, app)
        if stopped or not app then return end
        local success, failure = pcall(function()
          if event == hs.application.watcher.terminated and app:pid() == dockPid then
            if dockObserver then pcall(dockObserver.stop, dockObserver); dockObserver = nil end
            dockPid = nil; boundary(); boundaryError = "Dock unavailable; desktop topology observation suspended."
          elseif event == hs.application.watcher.launched and app:bundleID() == "com.apple.dock" then
            attach(app); boundary()
          end
        end)
        if not success then boundaryError = tostring(failure) end
      end)
      appWatcher:start()
      local apps = hs.application.applicationsForBundleID("com.apple.dock")
      assert(apps and #apps == 1, "one Dock required for topology observation")
      local attached, failure = attach(apps[1]); assert(attached, failure)
    end)
    if not ok then detach(); error(err, 0) end
  end
  return { detach = detach, status = function() return { dockBoundaryError = boundaryError } end }
end

return Context
