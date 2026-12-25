local DesktopFocus = require('lib.macos.desktop_focus')
return {
  ['ENV-004: empty-screen handoff never clicks an icon, an overlay or an unverified background'] = function()
    local background = require('lib.macos.desktop_background'); local n, restored = 0, false
    local target = { displayId='x', regularSpaceId=6 }; local axFrame = {x=2,y=2,w=4,h=4}
    local function ax(role, parent, actions)
      return { pid=function() return 1 end, actionNames=function() return actions end,
        attributeValue=function(self,key) return ({AXRole=role, AXParent=parent, AXChildren=self.children, AXFrame=axFrame})[key] end }
    end
    local root=ax('AXApplication',nil,{}); local scroll=ax('AXScrollArea',root,{}); local g=ax('AXGroup',scroll,{'AXShowMenu'})
    local item=ax('AXImage',g,{}); g.children={item}; local hit=item; local rows={}
    local screen={getUUID=function() return 'x' end, fullFrame=function() return {x=0,y=0,w=100,h=100} end}; screen.frame=screen.fullFrame
    local e={types={leftMouseDown=1,leftMouseUp=2},newMouseEvent=function() return {
      setFlags=function(self,flags) assert(not next(flags));return self end,post=function() n=n+1 end} end}
    local hs={screen={find=function() return screen end},window={list=function() return rows end},
      axuielement={systemWideElement=function() return {elementAtPosition=function() return hit end} end},
      application={applicationForPID=function() return {bundleID=function() return 'com.apple.finder' end} end},
      eventtap={event=e,checkMouseButtons=function() return {} end},spaces={activeSpaceOnScreen=function() return 6 end},
      mouse={absolutePosition=function(p) if p then restored=true else return {x=200,y=10} end end}}
    local function go() return background.request(hs,target,function() return true end) end
    assert(not go() and n==0); hit=g; axFrame.x,axFrame.y=49,49;assert(not go() and n==0)
    axFrame.x=2; rows[1]={kCGWindowLayer=20,kCGWindowBounds={X=0,Y=0,Width=100,Height=100}};assert(not go() and n==0)
    rows={};assert(go() and n==2 and restored)
  end,
  ['ENV-004 FOCUS-006: only explicit handoff can request focus outside the current keyboard desktop'] = function()
    local visible, keyboard, screen, pid, allowed = 6, 6, 'external', 11, true
    local exact, main, broad = 0, 0, 0
    local hs = { spaces = { activeSpaceOnScreen = function(id) assert(id == 'external'); return visible end,
      focusedSpace = function() return keyboard end }, application = { frontmostApplication = function()
        return { pid = function() return pid end } end } }
    local window = { screen = function() return { getUUID = function() return screen end } end,
      becomeMain = function() main = main + 1; return true end, focus = function() broad = broad + 1 end }
    local retained = { element = {}, pid = 22 }
    local target = { displayId = 'external', spaceId = 6, windowId = 88 }
    local function request(handoff, succeeds)
      return DesktopFocus.request(hs, window, retained, target, function() return allowed end, handoff,
        function(ax, id, owner) exact = exact + 1; assert(ax == retained.element and id == 88 and owner == 22); return succeeds end)
    end
    assert(request(false, true) and exact == 1) -- different app, exact window; never app-wide activation
    assert(not request(false, false) and exact == 2 and main == 0) -- no fallback after refusal
    pid = 22; assert(request(false) and main == 1 and exact == 2)
    keyboard = 1; assert(not request(false)); assert(request(true, true) and exact == 3)
    screen = 'original'; assert(not request(true)); screen = 'external'
    visible = 7; assert(not request(true)); visible = 6
    allowed = false; assert(not request(true)); allowed = true
    keyboard=6; assert(not DesktopFocus.request(hs,window,retained,target,function() keyboard=1;return true end,false,
      function() exact=exact+1;return true end)) -- keyboard moved during authorization
    pid = nil; assert(not request(true)); assert(exact == 3 and main == 1 and broad == 0)
  end,
}
