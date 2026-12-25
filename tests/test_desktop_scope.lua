local Context = require("lib.macos.context")
local Desktop = require("lib.desktop_scope")

local function setup()
  local f = { keyboard = 1, visible = { builtin = 1, external = 2 }, slots = { builtin = {1}, external = {2,3,4} },
    attempts = {}, frames = {}, handoffs = {}, timers = {}, opens = 0 }
  local function screen(uuid, id, x, w)
    local frame = { x = x, y = 0, w = w, h = 700 }
    return { getUUID = function() return uuid end, id = function() return id end,
      frame = function() return frame end, fullFrame = function() return frame end }
  end
  local function node(id, children, displayId)
    return { attributeValue = function(_, attr)
      if attr == "AXIdentifier" then return id end
      if attr == "AXChildren" then return children end
      if attr == "AXDisplayID" then return displayId end
    end }
  end
  local dock = {}
  _G.hs = { screen = { allScreens = function() return { screen("external", 22, -800, 800), screen("builtin", 11, 0, 1000) } end },
    spaces = { focusedSpace = function() return f.keyboard end,
      data_managedDisplaySpaces = function()
        local displays = {}
        for _, name in ipairs({ "external", "builtin" }) do
          local spaces = {}
          for _, id in ipairs(f.slots[name]) do spaces[#spaces + 1] = { ManagedSpaceID = id, type = id == 4 and 4 or 0 } end
          displays[#displays + 1] = { ["Display Identifier"] = name, ["Current Space"] = { ManagedSpaceID = f.visible[name] }, Spaces = spaces }
        end
        return displays
      end,
      openMissionControl = function()
        f.opens = f.opens + 1
        local displays = {}
        for _, name in ipairs({ "builtin", "external" }) do
          local buttons = {}
          for _, id in ipairs(f.slots[name]) do
            local button = node("desktop", {})
            button.performAction = function(self, action) assert(action == "AXPress"); f.pressed = id; return self end
            buttons[#buttons + 1] = button
          end
          displays[#displays + 1] = node("mc.display", { node("mc.spaces", { node("mc.spaces.list", buttons) }) }, name == "builtin" and 11 or 22)
        end
        f.mc = node("mc", displays)
      end },
    application = { applicationsForBundleID = function() return { dock } end },
    axuielement = { applicationElement = function() return node("dock", f.mc and { f.mc } or {}) end },
    eventtap = { event = { newKeyEvent = function() return { post = function() end } end } },
    timer = { absoluteTime = function() return 0 end, doAfter = function(delay, callback)
      local timer = { stop = function(self) self.stopped = true end, delay = delay, callback = callback }
      f.timers[#f.timers + 1] = timer; return timer
    end } }
  local ten = dofile("10bucks.spoon/init.lua").new():configure({ builtInDisplayUUID = "builtin" })
  function f:update() Desktop.change(ten, Context.snapshot(hs, "builtin")) end
  function f:fire(delay)
    for _, timer in ipairs(self.timers) do
      if timer.delay == delay and not timer.stopped and not timer.fired then timer.fired = true; timer.callback(); return end
    end
    error("missing timer")
  end
  function f:actual(id)
    local target = ten.handleRegistry:target(id)
    assert(ten:_submitEvent({ type = "ActualFocusChanged", id = id, resource = target and target.lease }))
  end
  function f:admit(id, space)
    local display = ten.context.bySpace[space]
    local application = { pid = id, name = "Fixture" }
    assert(ten:_submitEvent({ type = "WindowReady", id = id, spaceId = space, displayId = display, title = "Fixture",
      application = application, resource = id, appResource = id, decision = { action = "manage" }, metadata = {
        id = id, application = application, displayId = display, spaceId = space, origin = "bootstrap",
        role = "AXWindow", subrole = "AXStandardWindow", modal = false, movable = true, resizable = true,
        createdAfterStart = false, selfProcess = false,
      } }, { id = function() return id end }))
  end
  function ten:_startHost()
    self.windows = { discover = function() end }
    self.host = { spaceOwners = function(_,id)
      local t=ten.handleRegistry:target(id);return t and {t.spaceId} or {}
    end, setContext = function() end, observeFocus = function() end, cancelRestore = function() end,
      visibleGroupTop = function() return nil end,
      execute = function(_, intents, current, mcDismissed)
        for _, intent in ipairs(intents) do
          if current(intent) then
            if intent.kind == "frame" then f.frames[#f.frames + 1] = intent
            else
              assert(intent.keyboardLocal and intent.lease and intent.spaceId == f.keyboard and mcDismissed())
              f.attempts[#f.attempts + 1] = intent
              if f.refuse then return false end
              if not f.deferFocus then f:actual(intent.windowId) end
            end
          end
        end
      end,
      focusVisibleTarget = function(_, target, authorized)
        assert(authorized() and f.visible[target.displayId] == target.spaceId and target.lease)
        f.handoffs[#f.handoffs + 1] = target.spaceId
        f.keyboard = target.spaceId
        f:actual(target.windowId)
        return true
      end }
  end
  Desktop.begin(ten, Context.snapshot(hs, "builtin"))
  ten.started = true
  f.ten = ten
  return f, ten
end

return {
  ["LAY-002 LAY-003: native layout chooser applies only on its original keyboard Desktop"] = function()
    local f,ten=setup()
    local complete, rows, visible
    hs.chooser={new=function(cb)
      complete=cb
      return {placeholderText=function() end, query=function() end, choices=function(_,r) rows=r end,
        show=function() visible=true end, hide=function() visible=false; cb(nil) end,
        isVisible=function() return visible end, delete=function() visible=false end}
    end}
    local function layout() return select(2,ten.core:status()) end
    local function open() assert(ten:_submitCommand({type='ChooseLayout'}) and visible) end
    f:admit(1,1); f:actual(1)
    open(); assert(layout()=='stack' and #rows==3); complete(rows[3])
    assert(layout()=='threeColumns' and not visible and not ten.columnMode)
    open(); complete(nil); assert(layout()=='threeColumns' and not visible)
    open(); local stale=complete; f.keyboard=2; stale(rows[2])
    assert(not visible and layout()=='stack')
    f.keyboard=1; f:update(); assert(layout()=='threeColumns')
    open(); stale(rows[1]); assert(visible); complete(rows[2]); assert(layout()=='columns')
    open(); complete(rows[1]); assert(layout()=='stack')
  end,
  ["SPACE-007: an offscreen exception needs the same native identity and surviving regular owner at recheck"] = function()
    local members,owners={[17]=21},{1,2,3}
    local env=setmetatable({package={loadlib=function() return function() return function() return members end end end}}, {__index=_G})
    local check=assert(loadfile('10bucks.spoon/lib/macos/space_empty.lua','t',env))().spaceEmpty
    local fake={spaces={windowsForSpace=function() return {17} end,windowSpaces=function() return owners end,
      spaceType=function(id) return id==3 and 'fullscreen' or 'user' end}}
    local proof=assert(check(fake,1));assert(check(fake,1,proof))
    owners={1,3};assert(not check(fake,1,proof) and not check(fake,1));owners={1,4};assert(not check(fake,1,proof))
    owners={1,2};members={[17]=22};assert(not check(fake,1,proof));members={[18]=21};assert(not check(fake,1,proof))
    members=nil;assert(not check(fake,1));members={};assert(check(fake,1,proof))
  end,
  ["SPACE-007 SPACE-008: never delete the last Desktop or one repopulated during the switch"] = function()
    local f,ten=setup();local message
    hs.alert={show=function(s) message=s end}
    assert(not ten:_submitCommand({type='DeleteEmptyDesktop'}) and message:match('last Desktop') and f.opens==0)
    f.keyboard=2;f:update()
    local reads,tick=0,nil
    local disc=require('lib.macos.space_empty');local saved=disc.spaceEmpty
    local proof={};disc.spaceEmpty=function(_,id,prior)
      assert(id==2);reads=reads+1;if reads==1 then assert(not prior);return proof end
      assert(prior==proof);return nil
    end
    local ok,err=pcall(function()
      hs.screen.find=function() return hs.screen.allScreens()[1] end
      hs.application.get=function() return {} end
      hs.eventtap.event.types={};hs.eventtap.new=function() return {start=function(self) return self end,stop=function() end} end
      hs.timer.secondsSinceEpoch=function() return 1 end
      hs.timer.doEvery=function(_,fn) tick=fn;return {stop=function() end} end
      ten.workspace={state=function() return {switch={}} end,submit=function(_,cmd)
        assert(cmd.type=='FocusRegularSpace' and cmd.spaceId==3); f.visible.external=3;f.keyboard=3;return true
      end}
      assert(ten:_submitCommand({type='DeleteEmptyDesktop'}));tick()
      assert(reads==2 and f.opens==0 and not ten.desktopDelete)
    end)
    disc.spaceEmpty=saved;assert(ok,err)
  end,
  ["SPACE-010: toolbar hits must belong to the exact window and stay noninteractive until mouse-down"] = function()
    local f,o=setup(); f.keyboard=2; f:update(); f:admit(21,2)
    local w=o.handleRegistry:resolve(o.handleRegistry:target(21));local ax={}
    w.screen=function() return hs.screen.allScreens()[1] end;w.frame=function() return {x=0,y=0,w=500,h=400} end
    hs.window={focusedWindow=function() return w end};o.host._soleOwner=function() return 2 end
    hs.application.get=function() return {} end;hs.axuielement.windowElement=function() return ax end
    hs.mouse={absolutePosition=function() return {x=0,y=0} end};hs.timer.secondsSinceEpoch=function() return 0 end
    hs.eventtap.checkMouseButtons=function() return {} end;hs.eventtap.checkKeyboardModifiers=function() return {} end
    hs.eventtap.event.types={};hs.eventtap.new=function() return {start=function(self) return self end,stop=function() end} end
    local function hit(role,owner,actions) return {AXRole=role,AXWindow=owner,actionNames=function() return actions end} end
    local button=hit('AXButton',ax,{'AXPress'})
    for _,bad in ipairs({button,hit('AXToolbar',{},{}),hit('AXToolbar',ax,{'AXPress'}),hit('AXToolbar',ax,nil)}) do
      hs.axuielement.systemElementAtPosition=function() return bad end
      local ok,why=o:_submitCommand({type='SendToRegularPosition',position=3});assert(not ok and why=='send-no-exact-titlebar-hit')
    end
    local reads=0;hs.axuielement.systemElementAtPosition=function() reads=reads+1;return reads==1 and hit('AXToolbar',ax,{'AXShowMenu','AXScrollToVisible'}) or button end
    assert(o:_submitCommand({type='SendToRegularPosition',position=3}));assert(reads==2 and not o.windowSend)
  end,
  ["SPACE-010: DESKTOP commits only a plain choice from the initiating Space"] = function()
    local f,ten=setup();local keys,chosen={},{}
    hs.hotkey={bind=function(mods,name,cb) assert(#mods==0);keys[name]=cb;return {delete=function() keys[name]=nil end} end}
    local submit=ten._submitCommand
    ten._submitCommand=function(self,c)
      if not self.columnMode and (c.type=='SendToRegularPosition' or c.type=='SendToNewDesktop' or c.type=='CreateRegularDesktop' or c.type=='DeleteEmptyDesktop') then chosen[#chosen+1]=c;return true end
      return submit(self,c)
    end
    local function open() assert(ten:_submitCommand({type='DesktopMode'}) and ten.columnMode.label=='DESKTOP') end
    open();assert(not ten:_submitCommand({type='FocusRegularPosition',position=2}));keys.escape();assert(not next(keys) and #chosen==0)
    open();keys['8']();assert(not next(keys) and chosen[1].position==8 and chosen[1].type=='SendToRegularPosition')
    open();keys.d();assert(not next(keys) and chosen[2].type=='CreateRegularDesktop')
    open();keys.n();assert(not next(keys) and chosen[3].type=='SendToNewDesktop')
    open();keys.k();assert(not next(keys) and chosen[4].type=='DeleteEmptyDesktop')
    open();f.keyboard=2;keys.d();assert(not next(keys) and #chosen==4)
  end,
  ["COL-008 COL-011: resize prefix preserves stack reflow and does not resize on entry"] = function()
    local f, ten = setup()
    local keys = {}
    hs.hotkey = { bind = function(mods,name,fn)
      assert(#mods==0 and not keys[name]); keys[name]=fn
      return {delete=function() keys[name]=nil end}
    end }
    f:admit(1,1); f:admit(2,1)
    local cmd={type='ResizeModeOrReflow'}
    assert(ten:_submitCommand(cmd) and not ten.columnMode)
    assert(ten.core:submit({type='ActivateLayout',layoutId='columns'}))
    local n=#f.frames
    assert(ten:_submitCommand(cmd) and ten.columnMode.label=='RESIZE' and #f.frames==n)
    assert(keys.h and keys.l and keys['='] and keys.escape)
    assert(not ten:_submitCommand({type='FocusLeftGroup'}))
    assert(not ten:_submitCommand({type='MoveFocusedToOther'}))
    assert(ten.columnMode.label=='RESIZE' and #f.frames==n)
    local stale=keys.l
    keys.l(); assert(#f.frames>n)
    keys['='](); assert(ten.columnMode); keys.escape(); n=#f.frames
    stale(); assert(not next(keys) and #f.frames==n and not ten.columnMode)
  end,
  ["COL-011 ENV-004: move mode cannot transfer a bare key to a new keyboard Desktop"] = function()
    local f, ten = setup()
    local keys = {}
    hs.hotkey = { bind = function(mods, name, fn)
      assert(#mods == 0 and not keys[name]); keys[name] = fn
      return { delete = function() keys[name] = nil end }
    end }
    for i=1,3 do f:admit(i,1) end
    assert(ten.core:submit({type='ActivateLayout', layoutId='threeColumns'}))
    f:actual(3); ten.host.focusedManagedLease = function(_,id) return id end
    local before = #f.attempts
    assert(ten:_submitCommand({type='MoveFocusedToOther'}))
    assert(keys.h and keys.l and keys.escape and #f.attempts == before)
    local mode, frames = ten.columnMode, #f.frames
    for _,kind in ipairs({'FocusRightGroup','FocusLeftGroup','ResizeModeOrReflow','OpenWindowChooser'}) do
      assert(not ten:_submitCommand({type=kind}))
      assert(ten.columnMode == mode and #f.frames == frames and #f.attempts == before)
    end
    local stale = keys.h
    f.keyboard = 2; stale() -- switch before the Space watcher runs
    assert(not ten.columnMode and not next(keys) and #f.attempts == before)
    f.keyboard = 1; stale(); assert(#f.attempts == before)
  end,
  ["ENV-004 FOCUS-002 FOCUS-006: local keys route to native keyboard Space and refused focus preserves excluded-source selection"] = function()
    local f, ten = setup()
    f:admit(10, 1); f:admit(20, 2); f:admit(21, 2)
    assert(#f.frames == 4 and f.frames[1].frame.w == 1000 and f.frames[2].frame.x == -800 and f.frames[2].frame.w == 800)
    f.keyboard = 2; f:actual(20); f:actual(999)
    f.frames, f.refuse = {}, true
    for _ = 1, 2 do
      local ok, reason = ten:_submitCommand({ type = "FocusNext" })
      assert(not ok and reason == "managed-focus-failed")
      assert(ten.cores[2]:preferredWindowId() == 20 and not ten.focusHistory:pending())
    end
    assert(#f.attempts == 2 and f.attempts[1].windowId == 21 and f.attempts[2].windowId == 21)
    for _, frame in ipairs(f.frames) do assert(frame.spaceId == 2 and frame.displayId == "external") end
    f.keyboard, f.frames = nil, {}
    assert(not ten:_submitCommand({ type = "FocusPrevious" }) and #f.frames == 0 and #f.attempts == 2)
    f.keyboard = 2; f.refuse = false; assert(ten.handleRegistry:forget(21, nil, 21))
    assert(not ten:_submitCommand({ type = "FocusNext" }))
    assert(#f.attempts == 2 and ten.cores[2]:preferredWindowId() == 20 and not ten.focusHistory:pending())
  end,
  ["ENV-004 FOCUS-005 FOCUS-006: an unknown keyboard sample does not settle a superseded focus request"] = function()
    local f, ten = setup()
    f:admit(10, 1); f:actual(10)
    f:admit(20, 2); f:admit(21, 2); f:admit(22, 2)
    f.keyboard = 2; f:actual(20)
    local core = ten.cores[2]
    local function desired() return core:state().manager.focus.desiredBySpace[2] end
    local function previous() return ten.focusHistory:previous(function(target) return ten:_targetIsManaged(target) end) end
    f.deferFocus = true
    assert(ten:_submitCommand({ type = "FocusNext" })) -- B
    assert(ten:_submitCommand({ type = "FocusNext" })) -- C supersedes B
    assert(#f.attempts == 2 and f.attempts[1].windowId == 21 and f.attempts[2].windowId == 22)
    local generation, timer = desired().generation, ten.managedFocusTimer
    f.keyboard = nil; f:actual(21)
    assert(not ten.keyboardContext and not ten:_submitCommand({ type = "FocusNext" }))
    assert(#f.attempts == 2 and desired().pending and desired().generation == generation and desired().targetId == 22)
    assert(ten.focusHistory:pending().windowId == 22 and ten.managedFocusTimer == timer and not timer.stopped)
    local history = ten.focusHistory:snapshot()
    assert(#history == 2 and history[1].windowId == 10 and history[2].windowId == 20)
    assert(core:preferredWindowId() == 20)
    f.keyboard = 2; f:actual(21)
    assert(ten.focusHistory:pending().windowId == 22 and #f.attempts == 2) -- same scope restored; no replay
    f:actual(22)
    assert(not desired().pending and core:preferredWindowId() == 22 and timer.stopped)
    assert(previous().windowId == 20)
    -- An exact actual-focus fact still updates global history when keyboard scope is unknown.
    f.keyboard = nil; f:actual(10)
    assert(previous().windowId == 22 and not ten.keyboardContext)
    -- A later positive departure, unlike an unknown sample, cancels a pending local request.
    f.keyboard = 2
    assert(ten:_submitCommand({ type = "FocusNext" }))
    assert(desired().pending)
    f.keyboard = nil; f:actual(10); assert(desired().pending)
    f.keyboard = 1; f:actual(10)
    assert(not desired().pending and not ten.focusHistory:pending())
  end,
  ["WIN-007 STACK-001: joins and layout switches settle every current frame without navigating"] = function()
    local f,ten = setup()
    f:admit(11,1); local first = ten.geometryChecks[ten.core]
    f:admit(12,1); assert(first.stopped)
    f.frames = {}; first.callback(); assert(#f.frames == 0)
    local function verifyBoth()
      f.frames = {}; local before = #f.attempts
      f:fire(.25)
      local seen = {}; for _,intent in ipairs(f.frames) do seen[intent.windowId] = true end
      assert(seen[11] and seen[12] and #f.frames == 2 and #f.attempts == before)
      assert(not ten.geometryChecks[ten.core], "one-shot, not a drift poll")
    end
    verifyBoth()
    assert(Desktop.localCommand(ten,{type="CycleLayout"}))
    verifyBoth()
    assert(Desktop.localCommand(ten,{type="CycleLayout"}))
    ten.topologyCurrent = false; f.frames = {}; f:fire(.25); assert(#f.frames == 0)
  end,
  ["SPACE-003 ENV-004: create uses the keyboard display, never the built-in anchor or an unknown scope"] = function()
    local f,ten=setup()
    f.keyboard=nil
    assert(not ten:_submitCommand({type='CreateRegularDesktop'}) and f.opens==0)
    f.keyboard=2
    assert(ten:_submitCommand({type='CreateRegularDesktop'}))
    local op=ten.workspace:state().switch.inFlight
    assert(op and op.creating and op.displayId=='external' and op.sourceId==2 and f.opens==1)
  end,
  ["ENV-004 BAR-001: removing the configured built-in migrates its Desktop to the surviving screen"] = function()
    local f,ten=setup(); f:admit(11,1); f:actual(11)
    local retained=ten.core
    assert(retained:submit({type='ActivateLayout',layoutId='columns'}))
    local screens=hs.screen.allScreens; local native=hs.spaces.data_managedDisplaySpaces
    hs.screen.allScreens=function() return {screens()[1]} end -- only external
    f.slots.external={1,2,3,4}; f.visible.external=1
    hs.spaces.data_managedDisplaySpaces=function() return {native()[1]} end
    ten.host.reconcileDisplayOwners=function() end
    f:update(); assert(ten.topologyCurrent and ten.core==retained and retained:displayId()=='external')
    assert(select(2,retained:status())=='columns' and retained:hasPlacedWindow(11))
    assert(ten.context.displayId=='external' and #ten.context.displayOrder==1)
    assert(ten.workspace:state().displayId=='external' and #ten.workspace:state().regularSpaceIds==3)
    local ok,reason=ten:_submitCommand({type='FocusRelativeRegular',delta=1})
    assert(not ok and reason=='built-in-display-disconnected' and f.opens==0)
    hs.screen.allScreens=screens; hs.spaces.data_managedDisplaySpaces=native
    f.slots.external={2,3,4}; f.visible.external=2
    f:update(); assert(ten.topologyCurrent and ten.core==retained and retained:displayId()=='builtin')
    assert(ten.workspace:state().displayId=='builtin' and #ten.context.displayOrder==2)
  end,
  ["ENV-004 LAY-001: unplug rediscovers relocated windows without a laptop Desktop switch"] = function()
    local f,ten = setup()
    f:admit(11,1); f:admit(12,2)
    local counts = { checked=0, discovered=0, observed=0 }
    ten.host.observeFocus = function()
      assert(counts.discovered==1, 'sample actual focus after joining relocated members')
      counts.observed = counts.observed + 1
    end
    ten.host.reconcileDisplayOwners = function()
      counts.checked = counts.checked + 1
      f:admit(12,1) -- confirmed same lifetime, new sole native owner
    end
    ten.windows.discover = function() counts.discovered = counts.discovered + 1 end
    local context = Context.snapshot(hs,"builtin")
    context.byDisplay.external=nil; context.displayOrder={"builtin"}
    for _,id in ipairs(f.slots.external) do context.bySpace[id]=nil end
    Desktop.change(ten,context); Desktop.change(ten,context)
    assert(counts.checked==1 and counts.discovered==1 and counts.observed==1)
    assert(not ten.cores[2]:hasPlacedWindow(12) and ten.cores[1]:hasPlacedWindow(12))
    assert(ten.handleRegistry:target(12).spaceId==1)
  end,
  ["ENV-004 LAY-001 SPACE-009: migrating visible desktop retains its Core and rejects old-display frames"] = function()
    local f, ten = setup()
    f:admit(10, 1); f:admit(20, 2); f:admit(21, 2)
    f.keyboard = 2; f:actual(20)
    assert(ten:_submitCommand({ type = "CycleLayout" }))
    assert(ten:_submitCommand({ type = "ResizeRatioDelta", delta = .05 }))
    local core = ten.cores[2]
    local before = core:state().coordinators[2].layouts.columns.ratio
    f.frames = {}
    ten:_withEffectBatch(function()
      assert(core:submit({ type = "Reflow" }))
      f.slots = { builtin = {2}, external = {1,3,4} }
      f.visible = { builtin = 2, external = 1 }
      f:update()
    end)
    assert(core == ten.cores[2] and core:displayId() == "builtin" and core:preferredWindowId() == 20)
    assert(core:state().coordinators[2].layouts.columns.ratio == before)
    assert(#f.frames > 0)
    for _, frame in ipairs(f.frames) do
      if frame.spaceId == 2 then assert(frame.displayId == "builtin" and frame.frame.x >= 0)
      else assert(frame.spaceId == 1 and frame.displayId == "external" and frame.frame.x == -800) end
    end
  end,
  ["ENV-004 SPACE-001 SPACE-005: explicit handoff and global number/zero use confirmed keyboard destinations"] = function()
    local f, ten = setup()
    f:admit(10, 1); f:admit(20, 2); f:admit(30, 3)
    assert(ten:_submitCommand({ type = "FocusNextDisplay" }))
    assert(f.keyboard == 2 and f.visible.builtin == 1 and f.visible.external == 2 and f.opens == 0)
    assert(ten:_submitCommand({ type = "FocusPreviousDesktop" }))
    assert(f.keyboard == 1 and #f.handoffs == 2 and f.opens == 0)
    assert(ten:_submitCommand({ type = "FocusRegularPosition", position = 3 }))
    local op = ten.workspace:state().switch.inFlight
    assert(op and op.destinationId == 3 and op.sourceId == 2 and op.displayId == "external")
    f:fire(.3); assert(f.pressed == 3)
    f.visible.external, f.mc = 3, nil
    f:update() -- visible, but keyboard remains on built-in.
    assert(ten.workspace:state().switch.inFlight and ten.workspace:state().keyboardConfirmedSpaceId == 1)
    f.keyboard = 3; f:actual(30)
    local state = ten.workspace:state()
    assert(not state.switch.inFlight and state.keyboardConfirmedSpaceId == 3 and state.keyboardPreviousSpaceId == 1)
    assert(ten:_submitCommand({ type = "FocusPreviousDesktop" }) and f.keyboard == 1 and f.opens == 1)
    assert(ten:_submitCommand({ type = "FocusPreviousDesktop" }) and f.keyboard == 3 and f.opens == 1)
  end,
}
