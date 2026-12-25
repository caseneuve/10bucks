local Bar = require("lib.bar")
local NativeBar = require("lib.macos.bar")

local function fake()
  local f = { replaces = 0, shows = 0, hides = 0, frames = 0, deleted = 0, timers = {} }
  local function timer() local t = { stop = function(self) self.stopped = true end }; f.timers[#f.timers + 1] = t; return t end
  local canvas = { level = function(self) return self end, behavior = function(self) return self end, clickActivating = function(self) return self end,
    canvasMouseEvents = function(self) f.mouseEvents = true; return self end, mouseCallback = function(self, cb) f.mouse = cb; return self end,
    frame = function(self) f.frames = f.frames + 1; return self end, replaceElements = function(self) f.replaces = f.replaces + 1; return self end,
    isShowing = function() return f.showing == true end, isOccluded = function() return f.occluded == true end,
    show = function(self) f.shows = f.shows + 1; f.showing = true; return self end, hide = function(self) f.hides = f.hides + 1; f.showing = false; return self end,
    delete = function() f.deleted = f.deleted + 1 end }
  f.canvas, f.now, f.pointer = canvas, 1, { x = 40, y = 40 }
  return f, { canvas = { new = function() return canvas end }, mouse = { absolutePosition = function() f.pointerReads = (f.pointerReads or 0) + 1; return f.pointer end },
    timer = { secondsSinceEpoch = function() return f.now end, doAfter = function(delay, fn) if delay == .5 then f.participation = fn else f.deadline = fn end; return timer() end, doEvery = function(_, fn) f.every = fn; return timer() end },
    distributednotifications = { new = function(callback) f.appearance = { callback = callback, start = function() end, stop = function() f.appearanceStopped = true end }; return f.appearance end } }
end
return {
  ["BAR-003 BAR-008: the inverted tile follows focus without shifting digits or the app icon"] = function()
    local view = { frame = { w = 1024 }, regularPositions = { 21, 22, 23, 24 }, count = 0, timestamp = 0 }
    local iconX
    for i, active in ipairs(view.regularPositions) do
      view.activeSpaceId, view.dark = active, i % 2 == 0
      local bar = Bar.format(view, true)
      local tile = bar.elements[3 + i]
      assert(tile.type == "rectangle" and tile.fillColor.alpha == 1)
      for j = 1, 4 do
        local item = bar.elements[3 + j + (j >= i and 1 or 0)]
        assert(item.text == tostring(j))
        assert(math.abs(item.frame.x - 41.827 - (j - 1) * 19.567) < .01)
        assert((item.textColor == tile.fillColor) == (j ~= i))
        if i == j then assert(tile.frame.x == item.frame.x - 4) end
      end
      iconX = iconX or bar.appIconFrame.x
      assert(bar.appIconFrame.x == iconX)
    end
    view.desktopOffset = 6
    local wide = Bar.format(view, true)
    assert(wide.elements[8].text == "10" and wide.elements[7].frame.w > 23 and wide.appIconFrame.x > iconX)
  end,
  ["BAR-007: modes have distinct tints, retain opacity and leave the normal palette intact"] = function()
    for _, dark in ipairs({ false, true }) do
      local view = { frame = { w = 1024 }, regularPositions = {}, count = 0, timestamp = 0, dark = dark }
      local function color(mode)
        view.modeLabel = mode
        local c = Bar.format(view).elements[1].fillColor
        assert(c.alpha == (dark and .45 or .65))
        return table.concat({ c.red, c.green, c.blue }, ":")
      end
      local normal = color(nil)
      local seen = { [normal] = true }
      for _, mode in ipairs({ "MOVE", "SWAP", "RESIZE", "DESKTOP", "LAYOUT" }) do
        local tint = color(mode)
        assert(not seen[tint], mode)
        seen[tint] = true
        assert(color(nil) == normal)
      end
    end
  end,
  ["BAR-008: text and both layout icons align vertically within the unchanged 32-point bar"] = function()
    for _, layout in ipairs({ "stack", "columns" }) do
      local presentation = Bar.format({ displayId = "built-in", frame = { x = 0, y = 0, w = 400, h = 32 },
        visible = true, layout = layout, regularPositions = {}, actual = {}, count = 0, timestamp = 0 })
      assert(presentation.frame.h == 32 and presentation.elements[1].frame.h == 32)
      assert(presentation.elements[5].frame.x + presentation.elements[5].frame.w == 375)
      assert(presentation.elements[2].frame.y == 11)
      assert(presentation.elements[3].frame.y == (layout == "columns" and 12 or 14))
      for index = 4, 5 do
        local frame = presentation.elements[index].frame
        assert(frame.y == 9 and frame.h == 23 and frame.y + frame.h == 32)
      end
    end
  end,
  ["BAR-006 BAR-008: battery icon precedes usable percentages without shifting the clock"] = function()
    local view = { frame = { x = 0, y = 0, w = 400, h = 32 }, regularPositions = {}, count = 0, timestamp = 0 }
    local baseline = Bar.format(view).elements
    local plain = baseline[5]
    assert(#baseline == 5)
    for _, value in ipairs({ -1, 101, "50", math.huge, 0/0 }) do
      view.batteryPercentage, view.batteryCharging = value, true
      local elements = Bar.format(view).elements
      assert(#elements == 5 and elements[5].text == plain.text and elements[5].frame.x == plain.frame.x)
    end
    view.batteryCharging = false
    local lowColors = {}
    for _, dark in ipairs({ false, true }) do
      view.dark = dark
      for _, case in ipairs({ { 0, 0 }, { 9.9, 9 }, { 10, 10 }, { 50.5, 51 }, { 79, 79 }, { 100, 100 } }) do
        local raw, displayed = case[1], case[2]
        view.batteryPercentage = raw
        local elements = Bar.format(view).elements
        local title, clock, percent, body, terminal, fill = table.unpack(elements, 4, 9)
        local color = percent.textColor
        assert(clock.text == " · " .. plain.text and clock.textAlignment == "right")
        assert(clock.frame.x == plain.frame.x and clock.frame.w == plain.frame.w)
        assert(clock.frame.y == plain.frame.y and clock.frame.h == plain.frame.h)
        assert(clock.textColor == title.textColor and percent.text == displayed .. "%")
        assert(percent.frame.y == clock.frame.y and percent.frame.h == clock.frame.h)
        -- Compare text edges, not frame adjacency: matching right insets cancel.
        assert(percent.textAlignment == "right" and percent.textFont == clock.textFont and percent.textSize == clock.textSize)
        local advance = 13 * 1233 / 2048
        local percentRight = percent.frame.x + percent.frame.w
        local clockStart = clock.frame.x + clock.frame.w - utf8.len(clock.text) * advance
        assert(math.abs(percentRight - clockStart) < 1e-9)
        if raw < 10 then
          assert(color.red > color.green and color.red > color.blue and color ~= clock.textColor)
          lowColors[tostring(dark)] = color
        else
          assert(color == clock.textColor)
        end
        assert(body.action == "stroke" and body.strokeColor == color)
        assert(terminal.action == "fill" and terminal.fillColor == color)
        assert(title.frame.x + title.frame.w < body.frame.x)
        local percentStart = percentRight - #percent.text * advance
        assert(math.abs(percentStart - (terminal.frame.x + terminal.frame.w) - 8) < 1e-9)
        if raw == 0 then
          assert(fill == nil)
        else
          assert(fill.action == "fill" and fill.fillColor == color)
          assert(fill.frame.x == body.frame.x + 2 and fill.frame.y == body.frame.y + 2)
          assert(fill.frame.h == body.frame.h - 4)
          assert(math.abs(fill.frame.w - (body.frame.w - 4) * raw / 100) < 1e-9)
        end
        view.batteryCharging = true
        local charging = Bar.format(view).elements
        view.batteryCharging = false
        assert(#charging == #elements + 1 and charging[4].frame.w == title.frame.w - 8)
        for i = 5, #elements do
          for key, value in pairs(elements[i].frame) do assert(charging[i].frame[key] == value) end
        end
        local bolt = charging[#charging]
        assert(bolt.type == "segments" and bolt.action == "stroke" and bolt.strokeColor == color)
        assert(#bolt.coordinates == 4)
        for _, point in ipairs(bolt.coordinates) do
          assert(point.x > charging[4].frame.x + charging[4].frame.w and point.x < body.frame.x)
        end
      end
    end
    assert(lowColors["true"].red > lowColors["false"].red and lowColors["true"].green > lowColors["false"].green)
  end,
  ["BAR-004 BAR-006: app icon has a six-point title gap and long title stays clear of the battery"] = function()
    local view = { frame = { x = 0, y = 0, w = 400, h = 32 }, regularPositions = {}, position = 1, count = 1,
      actual = { title = ("Long title "):rep(12) }, timestamp = 0, batteryPercentage = 75 }
    local wide = Bar.format(view, true)
    local icon, title, battery = wide.appIconFrame, wide.elements[5], wide.elements[8]
    assert(icon and wide.elements[4].text == "(1/1)")
    assert(icon.w == 16 and title.frame.x - (icon.x + icon.w) == 6)
    assert(title.frame.x + title.frame.w < battery.frame.x)
    assert(title.textLineBreak == "truncateTail")

    view.frame.w = 320
    local narrow = Bar.format(view, true)
    title, battery = narrow.elements[4], narrow.elements[7]
    assert(not narrow.appIconFrame and title.text:find("(1/1) Long title", 1, true) == 1)
    assert(title.frame.x == wide.elements[4].frame.x and title.frame.w > 0)
    assert(title.frame.x + title.frame.w < battery.frame.x and title.textLineBreak == "truncateTail")
  end,
  ["BAR-001 BAR-006: event publication restores an externally hidden canvas without rerendering unchanged content"] = function()
    local f, hs = fake(); local owner = NativeBar.new(hs, function() end):start()
    local presentation = { displayId = "built-in", frame = { x = 0, y = 0, w = 100, h = 32 }, visible = true, elements = {} }
    owner:present(presentation); assert(f.shows == 1)
    f.showing = false -- Native visibility changed independently of cached intent.
    owner:present(presentation)
    assert(f.shows == 2 and f.replaces == 1)
    owner:present(presentation); assert(f.shows == 2)
    owner:stop()
  end,
  ["BAR-003 BAR-004 BAR-005: semantic view formats actual unmanaged/no-focus presentation and coordinator status"] = function()
    local context = { displayId = "built-in", barFrame = { x = 0, y = 0, w = 400, h = 32 }, regularSpaceId = "b", regularPositions = { "a", "b" } }
    local view = Bar.view({ context = context, layout = "columns", status = { position = 2, count = 3 }, actual = { id = "popup", title = "Popup" }, timestamp = 0.25 })
    assert(Bar.format(view).elements[7].text == " · (2/3) Popup")
    view.actual.title = ("é"):rep(100)
    assert(Bar.format(view).elements[7].text == " · (2/3) " .. ("é"):rep(89) .. "…")
    view.actual.title, view.actual.applicationName = "", "Window app"
    assert(Bar.format(view).elements[7].text == " · (2/3) Window app")
    view.actual.applicationPid = 7
    local retained = Bar.reduceActual(view.actual, { type = "ApplicationTerminated", pid = 8 })
    assert(retained.id == "popup")
    assert(Bar.reduceActual(view.actual, { type = "ApplicationTerminated", pid = 7 }).id == nil)
    local entered = Bar.reduceActual(view.actual, { type = "WindowEnteredNativeFullscreen", id = "popup" })
    assert(not Bar.view({ context = context, actual = entered, timestamp = 0 }).visible)
    local exited = Bar.reduceActual(entered, { type = "WindowExitedNativeFullscreen", id = "popup" })
    assert(Bar.view({ context = context, actual = exited, timestamp = 0 }).visible)
    local noFocus = Bar.reduceActual(view.actual, { type = "ActualFocusChanged" })
    assert(Bar.format(Bar.view({ context = context, actual = noFocus, timestamp = 0 })).elements[7].text == " · (0/0) No focused window")
  end,
  ["BAR-004 LIFE-001: stale window, presentation, and app resources cannot replace actual presentation"] = function()
    local actual = Bar.reduceActual({}, { type = "ActualFocusChanged", id = 9, title = "Current", applicationPid = 7,
      resource = 10, appResource = 20, presentationResource = 30 })
    assert(Bar.reduceActual(actual, { type = "WindowTitleChanged", id = 9, title = "stale", resource = 11 }).title == "Current")
    assert(Bar.reduceActual(actual, { type = "WindowTitleChanged", id = 9, title = "missing token" }).title == "Current")
    assert(Bar.reduceActual(actual, { type = "WindowTitleChanged", id = 9, title = "stale popup", presentationResource = 31 }).title == "Current")
    assert(Bar.reduceActual(actual, { type = "ApplicationTerminated", pid = 7 }).id == 9)
    assert(Bar.reduceActual(actual, { type = "ApplicationTerminated", pid = 7, resource = 21 }).id == 9)
    assert(Bar.reduceActual(actual, { type = "WindowTitleChanged", id = 9, title = "fresh popup", presentationResource = 30 }).title == "fresh popup")
    assert(Bar.reduceActual(actual, { type = "ApplicationTerminated", pid = 7, resource = 20 }).id == nil)
  end,
  ["BAR-002: handoff callback waits grace and stop clears its temporary tracker"] = function()
    local f, hs = fake(); local owner = NativeBar.new(hs, function() end):start()
    owner:present({ displayId = "built-in", frame = { x = 0, y = 0, w = 100, h = 32 }, visible = true, elements = {} })
    f.mouse(f.canvas, "mouseEnter"); assert(f.hides == 1 and f.every)
    f.pointer = { x = 40, y = 40 }; f.every(); f.now = 1.25; f.every()
    assert(f.shows == 2); owner:stop(); assert(f.timers[#f.timers].stopped and f.appearanceStopped)
  end,
  ["BAR-002: initially-inside pointer hands off without showing"] = function()
    local f, hs = fake(); f.pointer = { x = 40, y = 10 }
    local owner = NativeBar.new(hs, function() end):start()
    owner:present({ displayId = "built-in", frame = { x = 0, y = 0, w = 100, h = 32 }, visible = true, elements = {} })
    assert(f.shows == 0 and f.hides == 0 and f.every)
    owner:stop()
  end,
  ["BAR-006: notification-start failure cleans partial clock allocation"] = function()
    local f, hs = fake(); hs.distributednotifications.new = function() return { start = function() error("fail") end, stop = function() f.appearanceStopped = true end } end
    assert(not pcall(function() NativeBar.new(hs, function() end):start() end))
    assert(f.timers[1].stopped and f.appearanceStopped)
  end,
  ["BAR-006 BAR-001 BAR-002: native owner deduplicates presentation and releases timer/canvas resources"] = function()
    local f, hs = fake(); local updates = 0; local owner = NativeBar.new(hs, function() updates = updates + 1 end):start()
    local p = { displayId = "built-in", frame = { x = 0, y = 0, w = 100, h = 32 }, visible = true, elements = { { type = "text", frame = { x = 0, y = 0, w = 1, h = 1 }, text = "x", textFont = "Menlo" } } }
    owner:present(p):present(p)
    assert(f.replaces == 1 and f.shows == 1 and f.mouseEvents and f.pointerReads == 1)
    f.deadline(); assert(updates == 1 and f.every)
    owner:stop(); assert(f.deleted == 1 and f.timers[2].stopped)
  end,
  ["BAR-001: settled occluded canvas on a regular-Space arrival is replaced once, never polled"] = function()
    local f, hs = fake(); local owner = NativeBar.new(hs, function() end):start()
    local function on(space) return { displayId = "built-in", spaceId = space, frame = { x = 0, y = 0, w = 100, h = 32 }, visible = true, elements = {} } end
    owner:present(on(1)); assert(f.shows == 1 and f.participation and owner:timerCount() == 2)
    local check = f.participation; f.participation = nil; check()
    assert(f.deleted == 0 and owner:timerCount() == 1, "participating canvas is retained")
    owner:present(on(1)); assert(not f.participation, "same-Space publication does not schedule another check")
    owner:present(on(2)); f.occluded = true; check = f.participation; f.participation = nil; check()
    assert(f.deleted == 1 and f.shows == 2 and f.replaces == 2 and f.frames == 2, "pinned canvas is replaced and shown")
    assert(not f.participation, "replacement does not loop on the same arrival")
    owner:present(on(3)); check = f.participation; owner:present({ displayId = "built-in", spaceId = nil, frame = on(3).frame, visible = false, elements = {} })
    check(); assert(f.deleted == 1, "fullscreen hide cancels the pending check")
    owner:present(on(3)); assert(f.participation, "return from fullscreen checks again")
    owner:stop(); assert(owner:timerCount() == 0)
  end,
}
