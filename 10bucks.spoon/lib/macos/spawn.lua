-- Short-lived, explicit launcher intent. AX creation identifies a new window;
-- neither an activation nor absence from a discovery snapshot implies creation.
local Context = require('lib.macos.context')
local Spawn = {}

function Spawn.cancel(spoon)
  local r = spoon.spawn
  spoon.spawn = nil
  if r then
    if r.timer then r.timer:stop() end
    if r.input then r.input:stop() end
  end
end

function Spawn.begin(spoon, hs, bundle, created)
  if created and spoon.spawn then return false end
  Spawn.cancel(spoon)
  if type(bundle) ~= 'string' or bundle == '' or not spoon.started or not spoon.topologyCurrent then return false end
  local dest = Context.keyboard(hs, spoon.context)
  if not dest or not dest.regularSpaceId then return false end
  if created then
    -- With no launcher, only an independently observed, genuinely new window
    -- on a different visible display needs placement. Never act on discovery.
    if #spoon.context.displayOrder < 2 or spoon.handleRegistry:target(created:id()) then return false end
    local source = spoon.host:_soleOwner(created:id())
    local screen = created:screen()
    if not screen or screen:getUUID() == dest.displayId or source == dest.regularSpaceId then return false end
    -- WindowServer may not have assigned a sole owner at AXWindowCreated.
    -- Capture intent now, but do not mutate until valid() proves ownership.
    if source and hs.spaces.activeSpaceOnScreen(screen:getUUID()) ~= source then return false end
  end
  if hs.eventtap.isSecureInputEnabled() or not Context.missionControlDismissed(hs) or spoon.workspace:state().switch.inFlight then return false end
  local r = { bundle=bundle, space=dest.regularSpaceId, display=dest.displayId, old={}, map=hs.spaces.activeSpaces(),
    host=spoon.host, origin=hs.window.focusedWindow(), created=created }
  if not r.map or r.map[r.display] ~= r.space then return false end
  if not created then
    for _, app in ipairs(hs.application.applicationsForBundleID(bundle)) do
      for _, w in ipairs(app:allWindows()) do r.old[w:id()] = true end
    end
    for id, rec in pairs(r.host.handles) do if rec.active then r.old[id] = true end end
  end
  local function cancel() if spoon.spawn == r then Spawn.cancel(spoon) end end
  spoon.spawn = r
  local t = hs.eventtap.event.types
  -- A later gesture supersedes the request; do not inspect or store key data.
  r.input = hs.eventtap.new({t.keyDown,t.leftMouseDown,t.rightMouseDown,t.otherMouseDown}, function() cancel(); return false end):start()
  if not r.input:isEnabled() or hs.spaces.focusedSpace() ~= r.space then cancel(); return false end
  r.timer = hs.timer.doAfter(5, function()
    if spoon.spawn ~= r then return end
    if (not r.created or r.resource) and not r.exempt and not (r.window and hs.window.focusedWindow() == r.window and hs.spaces.focusedSpace() == r.space
      and r.host:_soleOwner(r.window:id()) == r.space) then
      hs.alert.show('10bucks: New window placement or keyboard focus was not confirmed.')
    end
    cancel()
    -- An unconfirmed move must not strand the window outside normal admission
    -- when the shorter readiness retry budget has already expired.
    if r.sent and not r.finishing and spoon.started and spoon.host == r.host
      and r.host:current(r.id,r.resource,r.appResource,r.pid) and not spoon.handleRegistry:target(r.id,r.resource) then
      r.host:_ready(r.window,'targetedReadiness',r.host.windowCallback)
    end
  end)
  return true
end

function Spawn.awaitCreation(spoon, event)
  local r = spoon.spawn
  return r and not r.created and not r.resource and event.application.bundleID == r.bundle and not r.old[event.id]
    and event.metadata.origin == 'targetedReadiness'
end

local function valid(spoon, hs, r, event, w)
  local h = r.host
  local map = hs.spaces.activeSpaces()
  if not map or hs.spaces.spaceType(r.space) ~= 'user' or not Context.missionControlDismissed(hs) then return false end
  for id, space in pairs(r.map) do if map[id] ~= space then return false end end
  for id in pairs(map) do if not r.map[id] then return false end end
  local owners = hs.spaces.windowSpaces(event.id)
  local screen = w:screen()
  local front = hs.window.focusedWindow()
  if front ~= r.origin and (not front or front:application() ~= w:application()) then return false end
  return screen and owners and #owners == 1 and owners[1] == event.spaceId and map[screen:getUUID()] == owners[1]
    and w:id() == event.id and w:isMinimized() == false and w:isFullScreen() == false
    and spoon.spawn == r and spoon.host == h and spoon.topologyCurrent and not spoon.workspace:state().switch.inFlight
    and h:current(event.id,event.resource,event.appResource,event.application.pid)
end

-- Before regular admission, after classification. Always publish the observed
-- owner, never the requested one. A pending AX move uses existing readiness retries.
function Spawn.place(spoon, hs, event, w)
  local r = spoon.spawn
  if not r or r.finishing or event.application.bundleID ~= r.bundle or r.old[event.id] or (r.created and w ~= r.created) then return end
  if event.decision.createFullscreen or event.decision.action == 'exclude' then
    r.old[event.id] = true
    if r.created then Spawn.cancel(spoon) elseif event.metadata.createdAfterStart then r.exempt = true end
    return
  end
  if not w or event.tabGroup
    or event.metadata.subrole ~= 'AXStandardWindow' or event.metadata.nativeFullscreen or event.metadata.minimized
    or event.metadata.appHidden or event.metadata.spaceType ~= 'user' or event.decision.action ~= 'manage' then
    if r.created then Spawn.cancel(spoon) end
    return
  end
  if r.resource and r.resource ~= event.resource then return end
  if not r.resource then
    if not event.metadata.createdAfterStart or not event.resource then return end
    -- Creation is positive evidence. The inventory is only a veto: don't
    -- choose between two new standard windows from one warm process.
    if not r.created then
      for _, peer in ipairs(w:application():allWindows()) do
        if peer ~= w and peer:isStandard() and not r.old[peer:id()] then Spawn.cancel(spoon); return end
      end
    end
  end
  if not valid(spoon,hs,r,event,w) then return end
  r.resource, r.window, r.id, r.appResource, r.pid = event.resource, w, event.id, event.appResource, event.application.pid
  if event.spaceId ~= r.space then
    if not r.sent then
      local screen = hs.screen.find(r.display)
      if not screen then return end
      local frame, area = w:frame(), screen:frame()
      if not frame or not area or not valid(spoon,hs,r,event,w) then return end
      r.sent = true
      w:setFrame({x=area.x,y=area.y,w=math.min(frame.w,area.w),h=math.min(frame.h,area.h)},0)
    end
    -- Even an immediate AX success must be followed by a fresh owner read.
    return 'uncertain'
  end
  if w:screen():getUUID() == r.display then return r end
  return 'uncertain'
end

function Spawn.focusObserved(spoon, hs, event)
  local r = spoon.spawn
  if r and r.finishing and r.id == event.id and r.resource == event.resource and hs.window.focusedWindow() == r.window
    and hs.spaces.focusedSpace() == r.space and r.host:_soleOwner(event.id) == r.space then Spawn.cancel(spoon) end
end

function Spawn.finish(spoon, hs, r, event, w)
  if spoon.spawn ~= r or r.finishing then return end
  r.finishing = true
  local target = spoon.handleRegistry:target(event.id,event.resource)
  if target and target.spaceId == r.space then
    target.displayId = r.display
    local function authorized()
      return valid(spoon,hs,r,event,w) and spoon.handleRegistry:resolve(target) == w
        and spoon:_targetIsManaged(target) and r.host:_soleOwner(event.id) == r.space
    end
    if authorized() and not (hs.window.focusedWindow() == w and hs.spaces.focusedSpace() == r.space) then
      r.host:focusVisibleTarget(target,authorized)
    end
  end
  if spoon.spawn == r and hs.window.focusedWindow() == w and hs.spaces.focusedSpace() == r.space
    and r.host:_soleOwner(event.id) == r.space then Spawn.cancel(spoon) end
end

return Spawn
