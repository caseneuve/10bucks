-- SPACE-007/008. No window is closed or moved. Switch off the captured Space,
-- then recheck its exact identity and native contents at the removal boundary.
local Context = require('lib.macos.context')
local Empty = require('lib.macos.space_empty')
local Switch = require('lib.workspace_switch')
local Delete = {}
local function index(list,id)
  for i,v in ipairs(list) do if v==id then return i end end
end
local function same(a,b)
  if #a~=#b then return false end
  for i,v in ipairs(a) do if v~=b[i] then return false end end
  return true
end
local function empty(id, prior)
  local ok,proof=pcall(Empty.spaceEmpty,hs,id,prior)
  return ok and type(proof)=="table" and proof
end
local function child(e,id)
  for _,v in ipairs(e and e.AXChildren or {}) do if v.AXIdentifier==id then return v end end
end
function Delete.cancel(o)
  local op=o.desktopDelete
  if not op then return end
  o.desktopDelete=nil
  if op.timer then op.timer:stop() end
  if op.tap then op.tap:stop() end
  if op.group and op.group==child(op.dock,'mc') then
    hs.spaces.closeMissionControl()
  end
end
function Delete.start(o)
  if not o.started or o.desktopDelete or o.windowSend or o.workspace:state().switch.inFlight
    or not Context.missionControlDismissed(hs) then return false end
  local fresh=Context.snapshot(hs,o.config.builtInDisplayUUID)
  local here=Context.keyboard(hs,fresh)
  if not here or not here.regularSpaceId then return false end
  local source,uuid,regular=here.regularSpaceId,here.displayId,here.regularSpaceIds
  if #regular<2 then hs.alert.show('Keep the last Desktop on this screen'); return false end
  local proof=empty(source)
  if not proof or hs.spaces.focusedSpace()~=source then hs.alert.show('Desktop is not confirmed empty'); return false end
  -- A different screen cannot deactivate this screen's current Space.
  local dest;local history=o.focusHistory:snapshot()
  for i=#history,1,-1 do
    local t=history[i]
    if t.spaceId~=source and index(regular,t.spaceId) and o:_targetIsManaged(t) and o.host:_soleOwner(t.windowId)==t.spaceId then dest=t.spaceId;break end
  end
  if not dest then
    local previous=Switch.previous(o.workspace:state());local i=index(regular,source)
    dest=previous~=source and index(regular,previous) and previous or regular[i-1] or regular[i+1]
  end
  local app=hs.application.get('com.apple.dock');local screen=hs.screen.find(uuid)
  if not app or not screen then return false end
  local op={app=app,dock=hs.axuielement.applicationElement(app)};o.desktopDelete=op
  local deadline=hs.timer.secondsSinceEpoch()+7
  local function topology()
    local t=Context.snapshot(hs,o.config.builtInDisplayUUID);local d=t.byDisplay[uuid]
    if not d or not same(d.fullSpaceIds,here.fullSpaceIds) or not same(d.regularSpaceIds,regular) then return end
    return d
  end
  local function check()
    if not o.started or hs.timer.secondsSinceEpoch()>deadline then Delete.cancel(o);return end
    if op.pressed then
      -- AXRemoveDesktop acknowledges the request before Dock finishes the
      -- transition. Wait for disappearance before dismissing our MC group.
      local current=Context.snapshot(hs,o.config.builtInDisplayUUID)
      if not current.bySpace[source] then Delete.cancel(o) end
      return
    end
    local d=topology();if not d then Delete.cancel(o);return end
    if o.workspace:state().switch.inFlight and not op.opened then return end
    if hs.spaces.focusedSpace()~=dest or d.regularSpaceId~=dest then Delete.cancel(o);return end
    if not op.opened then
      if not Context.missionControlDismissed(hs) or not empty(source,proof) then Delete.cancel(o);return end
      op.opened=true;hs.spaces.openMissionControl();return
    end
    local group=child(op.dock,'mc');if not group then if op.group then Delete.cancel(o) end;return end
    if op.group and group~=op.group then Delete.cancel(o);return end
    op.group=group
    local display;for _,v in ipairs(group.AXChildren or {}) do if v.AXIdentifier=='mc.display' and v.AXDisplayID==screen:id() then display=v end end
    local list=child(child(display,'mc.spaces'),'mc.spaces.list');local rows=list and list.AXChildren
    if not rows or #rows~=#d.fullSpaceIds then return end
    local row=rows[index(d.fullSpaceIds,source)]
    if row and empty(source,proof) and topology() and hs.spaces.focusedSpace()==dest and hs.spaces.activeSpaceOnScreen(screen)==dest and child(op.dock,'mc')==group then
      op.pressed=true -- one attempt; topology observations own retirement
      if row:performAction('AXRemoveDesktop') then return end
    end
    Delete.cancel(o)
  end
  local ok,accepted=pcall(function()
    local ev=hs.eventtap.event
    op.tap=hs.eventtap.new({ev.types.keyDown,ev.types.leftMouseDown,ev.types.rightMouseDown},function(e)
      if e:getProperty(ev.properties.eventSourceUnixProcessID)~=hs.processInfo.processID then Delete.cancel(o) end
      return false
    end):start()
    local started=o:_withEffectBatch(function() return o.workspace:submit({type='FocusRegularSpace',spaceId=dest}) end)
    if not started then return false end
    op.timer=hs.timer.doEvery(.1,function()
      if o.desktopDelete~=op then return end
      local success=pcall(check);if not success then Delete.cancel(o) end
    end)
    return true
  end)
  if not ok or not accepted then Delete.cancel(o);return false end
  return true
end
return Delete
