-- SPACE-010. Mission Control must expose an in-bounds thumbnail before release.
-- No title matching, destination activation, or retries of an issued drop.
local Context = require("lib.macos.context")
local Switch = require('lib.workspace_switch')
local Send = {}
local function child(e, id)
  for _, v in ipairs(e and e.AXChildren or {}) do if v.AXIdentifier == id then return v end end
end
local function titlebarHit(ax, hit)
  if hit == ax then return true end
  if not hit or hit.AXWindow ~= ax then return false end
  if hit.AXRole == 'AXStaticText' then return hit == ax.AXTitleUIElement end
  -- A unified title bar can expose its bare background as a toolbar. Do
  -- not walk up from a hit button, tab, or field to its toolbar ancestor.
  if hit.AXRole ~= 'AXToolbar' then return false end
  local actions = hit:actionNames()
  if type(actions) ~= 'table' then return false end
  for _, action in ipairs(actions) do
    if action ~= 'AXShowMenu' and action ~= 'AXScrollToVisible' then return false end
  end
  return true
end
function Send.cancel(o, stopping)
  local op = o.windowSend
  if not op then return end
  o.windowSend = nil
  if op.timer then op.timer:stop() end
  if op.tap then op.tap:stop() end
  if op.held then op.mouse('leftMouseUp', hs.mouse.absolutePosition()) end
  local mc = child(op.dock, 'mc')
  if mc and (mc == op.mc or (op.opened and not op.mc and not op.dismissed)) then
    local ev = hs.eventtap.event
    ev.newKeyEvent({}, 'escape', true):post(op.app); ev.newKeyEvent({}, 'escape', false):post(op.app)
  end
  if op.dragged and not op.interrupted then hs.mouse.absolutePosition(op.pointer) end
  if op.held and not stopping and not op.interrupted and o.core == op.sourceCore and o.topologyCurrent and hs.spaces.focusedSpace()==op.sourceCore.spaceId then
    op.sourceCore:submit({type='Reflow'}); o:_settleGeometry(op.sourceCore)
  end
end
function Send.start(o, position, create)
  if not o.started or o.windowSend or o.columnMode or not o.topologyCurrent or o.workspace:state().switch.inFlight then return false end
  local dest = position and Switch.numbered(o.workspace:state(), position)
  local w = hs.window.focusedWindow(); local id = w and w:id()
  local t = id and o.handleRegistry:target(id)
  local source = hs.spaces.focusedSpace()
  if (not create and not dest) or dest == source or not t or t.spaceId ~= source or not o.core or o.core.spaceId ~= source
    or not o.core:hasPlacedWindow(id) or o.handleRegistry:resolve(t) ~= w or o.host:_soleOwner(id) ~= source then return false end
  local screen = w:screen(); local uuid = screen:getUUID()
  if not create and o.context.bySpace[dest] ~= uuid then return false, 'send-requires-same-display' end
  local app = hs.application.get('com.apple.dock'); if not app then return false end
  local dock = hs.axuielement.applicationElement(app)
  if child(dock, 'mc') or hs.eventtap.checkMouseButtons().left then return false end
  local ax, f, point = hs.axuielement.windowElement(w), w:frame()
  for _, fraction in ipairs({.5,.35,.65,.25,.75}) do
    local p = {x=f.x+f.w*fraction,y=f.y+12}
    local hit=hs.axuielement.systemElementAtPosition(p)
    if titlebarHit(ax,hit) then point=p; break end
  end
  if not point then return false, 'send-no-exact-titlebar-hit' end
  local ev=hs.eventtap.event; local tag=0x10425
  local op={app=app,dock=dock,pointer=hs.mouse.absolutePosition(),sourceCore=o.core}; o.windowSend=op
  op.mouse=function(kind,p) ev.newMouseEvent(ev.types[kind],p):setProperty(ev.properties.eventSourceUserData,tag):post() end
  local deadline=hs.timer.secondsSinceEpoch()+(create and 7 or 4)
  local function alive()
    return o.windowSend==op and o.started and o.topologyCurrent and hs.spaces.focusedSpace()==source
      and o.context.bySpace[source]==uuid and (create or o.context.bySpace[dest]==uuid)
      and (create or Switch.numbered(o.workspace:state(), position)==dest) and o.handleRegistry:matches(id,t.lease)
  end
  local function later(delay, fn)
    op.timer=hs.timer.doAfter(delay,function()
      if o.windowSend~=op then return end
      if not alive() or hs.timer.secondsSinceEpoch()>deadline then Send.cancel(o); return end
      local ok,err=pcall(fn); if not ok then Send.cancel(o); hs.printf('10bucks SEND: %s',err) end
    end)
  end
  local function settle()
    if child(dock,'mc') or o.host:_soleOwner(id)~=dest then later(.05,settle); return end
    o.host:reconcileDisplayOwners()
    local core=o.cores[dest]; local moved=o.handleRegistry:target(id,t.lease)
    if core and moved and moved.spaceId==dest and o.host:_soleOwner(id)==dest then
      for wid,frame in pairs(core.currentFrames or {}) do
        local target=o.handleRegistry:target(wid); local win=target and o.handleRegistry:resolve(target)
        if alive() and o.cores[dest]==core and core.currentFrames and core.currentFrames[wid]==frame
          and win and target.spaceId==dest and core:hasPlacedWindow(wid) and o.host:_soleOwner(wid)==dest then
          win:setFrame(frame,0)
        end
      end
    end
    Send.cancel(o)
  end
  local function waitStrip()
    local mc=child(dock,'mc')
    if not mc then if op.mc then Send.cancel(o) else later(.05,waitStrip) end; return end
    if op.mc and op.mc~=mc then Send.cancel(o); return end
    op.mc=mc
    if op.cancelled then Send.cancel(o); return end
    local display
    for _,v in ipairs(mc.AXChildren or {}) do if v.AXIdentifier=='mc.display' and v.AXDisplayID==screen:id() then display=v end end
    local list=child(child(display,'mc.spaces'),'mc.spaces.list')
    local spaces=hs.spaces.spacesForScreen(screen); local index
    for i,sp in ipairs(spaces or {}) do if sp==dest then index=i end end
    if (not index and not create) or o.host:_soleOwner(id)~=source then Send.cancel(o); return end
    local sf=screen:fullFrame()
    if not op.expanded then op.mouse('leftMouseDragged',{x=sf.x+sf.w/2,y=sf.y+5});op.expanded=true;later(.7,waitStrip);return end
    if create and not dest then
      local scope=Context.snapshot(hs,o.config.builtInDisplayUUID).byDisplay[uuid]
      if not scope or scope.regularSpaceId~=source then Send.cancel(o);return end
      if not op.beforeAdd then
        local add=child(child(display,'mc.spaces'),'mc.spaces.add')
        if not add then later(.05,waitStrip);return end
        op.beforeAdd=scope -- issue the mutation only once
        if not add:performAction('AXPress') then Send.cancel(o);return end
      else
        dest=Switch.createdDestination(op.beforeAdd,scope)
      end
      later(.05,waitStrip);return
    end
    local rows=list and list.AXChildren; local row=rows and #rows==#spaces and rows[index]; local r=row and row.AXFrame
    local x,y=r and r.x+r.w/2,r and r.y+r.h/2
    if not r or x<sf.x or x>=sf.x+sf.w or y<sf.y or y>=sf.y+sf.h then later(.05,waitStrip);return end
    local p={x=x,y=y};op.mouse('leftMouseDragged',p);op.mouse('leftMouseUp',p);op.held=false
    local function dismiss()
      if o.host:_soleOwner(id)~=dest then later(.05,dismiss);return end
      if child(dock,'mc')==mc then
        for _,down in ipairs({true,false}) do ev.newKeyEvent({},'escape',down):setProperty(ev.properties.eventSourceUserData,tag):post(app) end
      end
      op.dismissed=true;op.mc=nil;later(.05,settle)
    end
    later(.1,dismiss)
  end
  local ok,err=pcall(function()
    op.tap=hs.eventtap.new({ev.types.leftMouseDown,ev.types.leftMouseDragged,ev.types.mouseMoved,ev.types.rightMouseDown,ev.types.keyDown},function(e)
      if e:getProperty(ev.properties.eventSourceUserData)~=tag then
        op.interrupted=true
        if op.opened and not op.mc and not op.dismissed then
          -- Dock may not have published its MC group yet. Release now, and
          -- dismiss that opening instead of dropping when its group appears.
          if op.held then op.mouse('leftMouseUp',hs.mouse.absolutePosition());op.held=false end
          op.cancelled=true
        else Send.cancel(o) end
      end
      return false
    end):start()
    local function begin()
      -- A still-held Hyper would turn the synthetic drag into a modified gesture.
      local mods=hs.eventtap.checkKeyboardModifiers()
      if mods.cmd or mods.alt or mods.ctrl or mods.shift then later(.03,begin); return end
      if hs.window.focusedWindow()~=w or o.host:_soleOwner(id)~=source or child(dock,'mc') then Send.cancel(o); return end
      local hit=hs.axuielement.systemElementAtPosition(point)
      if not titlebarHit(ax,hit) then Send.cancel(o); return end
      op.held=true;op.dragged=true;op.mouse('leftMouseDown',point)
      later(.06,function()
        op.mouse('leftMouseDragged',{x=point.x,y=point.y-8})
        later(.1,function() op.opened=true;hs.spaces.openMissionControl();later(.7,waitStrip) end)
      end)
    end
    begin()
  end)
  if not ok then Send.cancel(o);return false,err end
  return true
end
return Send
