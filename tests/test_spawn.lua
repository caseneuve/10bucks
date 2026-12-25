local Spawn = require('lib.macos.spawn')

local function fixture()
  local dest={nativeSpaceId=2,regularSpaceId=2,displayId='external'}
  local s={host={handles={}},started=true,topologyCurrent=true,context={displayOrder={'laptop','external'},bySpace={[2]='external'},byDisplay={external=dest}},
    workspace={state=function() return {switch={}} end}}
  local f={owner=1, keyboard=2, map={laptop=1,external=2}, moves=0}
  local screen={getUUID=function() return f.owner==1 and 'laptop' or 'external' end,frame=function() return {x=-900,y=0,w=900,h=600} end}
  local app={}; local old={id=function() return 7 end,isStandard=function() return true end}
  local w={id=function() return 8 end,application=function() return app end,screen=function() return screen end,
    frame=function() return {x=20,y=20,w=500,h=400} end,isMinimized=function() return false end,isFullScreen=function() return false end,
    setFrame=function(_,frame) assert(frame.x==-900); f.moves=f.moves+1 end,isStandard=function() return true end}
  f.windows={old}; app.allWindows=function() return f.windows end
  local dock={attributeValue=function() return {} end}; local stop={stop=function() end}
  local hs={screen={find=function() return screen end},axuielement={applicationElement=function() return dock end},
    application={applicationsForBundleID=function() return {app} end},window={focusedWindow=function() return f.front end},
    spaces={focusedSpace=function() return f.keyboard end,activeSpaces=function() return {laptop=f.map.laptop,external=f.map.external} end,
      activeSpaceOnScreen=function(id) return f.map[id] end,spaceType=function() return 'user' end,windowSpaces=function() return {f.owner} end},timer={doAfter=function(_,cb) f.expire=cb; return stop end},
    eventtap={isSecureInputEnabled=function() return false end,event={types={}},new=function(_,cb) f.input=cb;return {start=function() return {stop=function() end,isEnabled=function() return true end} end} end}}
  s.host.current=function() return true end; s.host._soleOwner=function() return f.owner end
  assert(Spawn.begin(s,hs,'example')); f.windows={old,w}
  local e={application={bundleID='example',pid=10}, id=8,resource=11,appResource=12,spaceId=1,decision={action='manage'},
    metadata={origin='created',createdAfterStart=true,subrole='AXStandardWindow',spaceType='user'}}
  return s,hs,e,w,f
end

return {
  ['SPAWN-001: a geometry receipt is not native Space ownership; move once and confirm exact target'] = function()
    local s,hs,e,w,f=fixture()
    assert(Spawn.place(s,hs,e,w)=='uncertain' and f.moves==1)
    assert(Spawn.place(s,hs,e,w)=='uncertain' and f.moves==1)
    f.owner=2; e.spaceId=2
    local request=Spawn.place(s,hs,e,w); assert(request==s.spawn)
    local target={spaceId=2}; s.handleRegistry={target=function() return target end,resolve=function() return w end}
    s._targetIsManaged=function() return true end
    s.host.focusVisibleTarget=function(_,t,authorized) assert(t==target and t.displayId=='external' and authorized()); f.front=w end
    Spawn.finish(s,hs,request,e,w); assert(not s.spawn and f.front==w)
  end,
  ['SPAWN-001 LIFE-004: an expired move reports failure and returns the same live window to ordinary readiness'] = function()
    local s,hs,e,w,f=fixture(); local warned,probed=false,false
    hs.alert={show=function() warned=true end}; s.handleRegistry={target=function() end}
    s.host._ready=function(_,handle,origin) assert(not s.spawn and handle==w and origin=='targetedReadiness'); probed=true end
    assert(Spawn.place(s,hs,e,w)=='uncertain'); f.expire(); assert(warned and probed and not s.spawn)
  end,
  ['SPAWN-001: an unarmed AX creation is scoped to the exact observed resource and current visible keyboard Desktop'] = function()
    local s,hs,e,w,f=fixture(); Spawn.cancel(s)
    s.handleRegistry={target=function() end}; s.host._soleOwner=function() return nil end -- owner not ready at creation
    assert(Spawn.begin(s,hs,'example',w)); assert(not Spawn.awaitCreation(s,e))
    assert(not Spawn.place(s,hs,e,{}) and f.moves==0)
    assert(Spawn.place(s,hs,e,w)=='uncertain' and f.moves==1)
    Spawn.cancel(s); f.owner=2; assert(not Spawn.begin(s,hs,'example',w))
  end,
  ['SPAWN-001 RULE-004: only new standard windows with current intent may be moved'] = function()
    for _,change in ipairs({function(s,hs,e) e.id=7 end,function(s,hs,e) e.metadata.createdAfterStart=false end,
      function(s,hs,e) e.decision.createFullscreen=true end,function(s,hs,e) e.decision.action='exclude' end,
      function(s,hs,e) e.tabGroup='group' end,function(s,hs,e,w,f) f.map.external=3 end,
      function(s,hs,e,w,f) f.input() end,function(s,hs,e,w,f) f.windows[3]={id=function() return 9 end,isStandard=function() return true end} end}) do
      local s,hs,e,w,f=fixture(); change(s,hs,e,w,f); assert(not Spawn.place(s,hs,e,w) and f.moves==0)
    end
  end,
}
