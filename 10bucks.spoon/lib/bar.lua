-- Pure bar semantics and the one current formatter. Native canvas/timer lifetime
-- is intentionally isolated in lib/macos/bar.lua.
local Bar = {}
local HEIGHT, TOP_PADDING, RIGHT_INSET = 32, 4, 25
-- Align rendered text with the privacy indicator and icons with the text centre.
local CONTENT_OFFSET, ICON_OFFSET = 5, 3.5
local TEXT_ADVANCE = 13 * 1233 / 2048 -- Menlo glyph advance at 13 pt.
local DARK = { background = { red = .08, green = .09, blue = .12, alpha = .45 }, text = { red = .9, green = .92, blue = .96, alpha = 1 }, lowBattery = { red = 1, green = .43, blue = .43, alpha = 1 } }
local LIGHT = { background = { red = .94, green = .95, blue = .97, alpha = .65 }, text = { red = .08, green = .09, blue = .12, alpha = 1 }, lowBattery = { red = .70, green = .08, blue = .12, alpha = 1 } }

-- Match the existing Space-scoped mode label. Dark variants keep light text legible.
LIGHT.modes = {
  MOVE = { .69, .94, .81 }, SWAP = { .85, .77, 1 }, RESIZE = { 1, .84, .66 },
  DESKTOP = { .67, .86, 1 }, LAYOUT = { 1, .76, .83 },
}
DARK.modes = {
  MOVE = { .13, .43, .32 }, SWAP = { .38, .25, .53 }, RESIZE = { .52, .33, .18 },
  DESKTOP = { .16, .34, .55 }, LAYOUT = { .53, .24, .33 },
}

local function background(palette, mode)
  local tint = palette.modes[mode]
  if not tint then return palette.background end
  return { red = tint[1], green = tint[2], blue = tint[3], alpha = palette.background.alpha }
end

local function frame(frame) return { x = frame.x, y = frame.y, w = frame.w, h = frame.h } end
-- BAR-004: this small pure reducer is composition-owned actual presentation,
-- not managed selection/history and never an admission path.
function Bar.reduceActual(actual, event, spaceId)
  actual = actual or {}
  if event.type == "ActualFocusChanged" then
    if event.id == nil then return {} end
    return { id = event.id, displayId = event.displayId, spaceId = spaceId, title = type(event.title) == "string" and event.title or nil,
      applicationName = type(event.applicationName) == "string" and event.applicationName or nil,
      bundleID = type(event.bundleID) == "string" and event.bundleID or nil,
      applicationPid = event.applicationPid, windowResource = event.resource,
      appResource = event.appResource, presentationResource = event.presentationResource,
      nativeFullscreen = event.nativeFullscreen == true }
  end
  local matchingWindow = event.presentationResource == nil and event.resource == actual.windowResource
  local matchingPresentation = event.presentationResource ~= nil and event.presentationResource == actual.presentationResource
  if event.type == "WindowTitleChanged" and actual.id == event.id and (matchingWindow or matchingPresentation) then
    return { id = actual.id, displayId = actual.displayId, spaceId = actual.spaceId, title = event.title, applicationName = actual.applicationName,
      bundleID = actual.bundleID, applicationPid = actual.applicationPid, windowResource = actual.windowResource,
      appResource = actual.appResource, presentationResource = actual.presentationResource,
      nativeFullscreen = actual.nativeFullscreen == true }
  end
  if event.id == actual.id and (matchingWindow or matchingPresentation)
    and (event.type == "WindowEnteredNativeFullscreen" or event.type == "WindowExitedNativeFullscreen") then
    return { id = actual.id, displayId = actual.displayId, spaceId = actual.spaceId, title = actual.title, applicationName = actual.applicationName,
      bundleID = actual.bundleID, applicationPid = actual.applicationPid, windowResource = actual.windowResource,
      appResource = actual.appResource, presentationResource = actual.presentationResource,
      nativeFullscreen = event.type == "WindowEnteredNativeFullscreen" }
  end
  if event.type == "WindowDestroyed" and actual.id == event.id and (matchingWindow or matchingPresentation) then return {} end
  if event.type == "PresentationEnded" and actual.id == event.id
    and event.presentationResource == actual.presentationResource then return {} end
  if event.type == "ApplicationTerminated" and actual.applicationPid == event.pid
    and event.resource == actual.appResource then return {} end
  return actual
end

local function title(actual)
  if actual and type(actual.title) == "string" and actual.title ~= "" then return actual.title end
  if actual and type(actual.applicationName) == "string" and actual.applicationName ~= "" then return actual.applicationName end
  return "No focused window"
end
local function truncate(text, maximum)
  local length = utf8.len(text)
  if not length or length <= maximum then return text end
  -- Preserve legacy's 90-character total: 89 Unicode characters + ellipsis.
  return text:sub(1, utf8.offset(text, maximum) - 1) .. "…"
end

-- BAR-003/BAR-004: only committed/cached primitive facts enter this projection.
function Bar.view(input)
  local context, positions, status = input.context, input.context.regularPositions or {}, input.status or {}
  return { displayId = context.displayId, frame = frame(context.barFrame), visible = context.regularSpaceId ~= nil and input.actual.nativeFullscreen ~= true,
    modeLabel = input.modeLabel, layout = input.layout or "stack", regularPositions = positions, desktopOffset = input.desktopOffset or 0, activeSpaceId = context.regularSpaceId,
    actual = input.actual or {}, position = status.position, count = status.count or 0,
    timestamp = input.timestamp, dark = input.dark == true, batteryPercentage = input.batteryPercentage, batteryCharging = input.batteryCharging }
end

local function icon(layout, color)
  local y = ICON_OFFSET + math.max(0, TOP_PADDING + math.max(0, ((HEIGHT - TOP_PADDING) - 11) / 2) - 5)
  local function outline(value) return { type = "rectangle", action = "stroke", frame = value, strokeColor = color, strokeWidth = 1.5 } end
  if layout == "threeColumns" then
    local icon = { outline({ x = 12, y = y, w = 13, h = 11 }) }
    for _, x in ipairs({ 16, 20 }) do
      icon[#icon + 1] = { type = "rectangle", action = "fill", frame = { x = x, y = y + 1, w = 1, h = 9 }, fillColor = color }
    end
    return icon
  end
  if layout == "columns" then return { outline({ x = 12, y = y, w = 13, h = 11 }), { type = "rectangle", action = "fill", frame = { x = 18, y = y + 1, w = 1, h = 9 }, fillColor = color } } end
  return { outline({ x = 12, y = y, w = 9, h = 8 }), outline({ x = 15, y = y + 3, w = 9, h = 8 }) }
end

-- The practical future-formatter seam: semantic view in, plain canvas
-- presentation out. No native handle, clock, or query enters this function.
function Bar.format(view, hasAppIcon)
  local palette, contentHeight = view.dark and DARK or LIGHT, HEIGHT - TOP_PADDING - CONTENT_OFFSET
  local clockText = os.date("%a, %d %b, %H:%M", math.floor(view.timestamp))
  local clockWidth, battery = 168, view.batteryPercentage
  local hasBattery = type(battery) == "number" and battery >= 0 and battery <= 100
  local charging = hasBattery and view.batteryCharging == true
  local clockX = math.max(0, view.frame.w - RIGHT_INSET - clockWidth)
  local statusX, percentText, percentRight, percentAdvance, batteryColor = clockX
  if hasBattery then
    local low = battery < 10
    local rounded = math.floor(battery + 0.5)
    percentText = (low and math.min(9, rounded) or rounded) .. "%"
    batteryColor = low and palette.lowBattery or palette.text
    clockText = " · " .. clockText
    -- Both runs are right-aligned so equal canvas text insets cancel. Their
    -- frames may overlap; the percent ends where the clock's leading space starts.
    percentRight = clockX + clockWidth - utf8.len(clockText) * TEXT_ADVANCE
    percentAdvance = #percentText * TEXT_ADVANCE
    statusX = percentRight - percentAdvance - 22 -- 14 pt icon + gap, allowing for text inset.
  end
  local function statusText(x, width, text, color)
    return { type = "text", frame = { x = x, y = TOP_PADDING + CONTENT_OFFSET, w = width, h = contentHeight },
      text = text, textColor = color, textFont = "Menlo", textSize = 13, textAlignment = "right" }
  end
  local elements = { { type = "rectangle", action = "fill", frame = { x = 0, y = 0, w = view.frame.w, h = HEIGHT }, fillColor = background(palette, view.modeLabel) } }
  for _, item in ipairs(icon(view.layout, palette.text)) do elements[#elements + 1] = item end
  local function leftText(x, width, text)
    return { type = "text", frame = { x = x, y = TOP_PADDING + CONTENT_OFFSET, w = width, h = contentHeight },
      text = text, textColor = palette.text, textFont = "Menlo", textSize = 13, textLineBreak = "truncateTail" }
  end
  local left, right = 34, statusX - 12 - (charging and 8 or 0)
  if view.modeLabel then
    local mode = view.modeLabel .. " · "
    elements[#elements + 1] = leftText(left, math.max(0, right - left), mode)
    left = left + utf8.len(mode) * TEXT_ADVANCE
  end
  for index, spaceId in ipairs(view.regularPositions) do
    local number = tostring(index + (view.desktopOffset or 0))
    local x, width = left + TEXT_ADVANCE, #number * TEXT_ADVANCE
    -- Paint behind the number without changing its advance or text frame.
    if x + width + 4 <= right then
      local digit = leftText(x, width + 10, number)
      if spaceId == view.activeSpaceId then
        elements[#elements + 1] = { type = "rectangle", action = "fill", fillColor = palette.text,
          frame = { x = x - 4, y = 7, w = width + 8, h = 19 }, roundedRectRadii = { xRadius = 4, yRadius = 4 } }
        digit.textColor = view.dark and LIGHT.text or DARK.text
      end
      elements[#elements + 1] = digit
    end
    left = left + width + 1.5 * TEXT_ADVANCE
  end
  local prefix = (#view.regularPositions > 0 and " · " or "") .. "(" .. (view.position or 0) .. "/" .. view.count .. ")"
  local windowTitle = truncate(title(view.actual), 90)
  local appIconFrame
  local iconX = left + utf8.len(prefix) * TEXT_ADVANCE + 10 -- Canvas text inset + gap.
  local iconSize, titleGap = 16, 6
  local titleX = iconX + iconSize + titleGap
  if hasAppIcon and titleX + 20 <= right then
    elements[#elements + 1] = leftText(left, iconX - left, prefix)
    appIconFrame = { x = iconX, y = 8.5, w = iconSize, h = iconSize }
    elements[#elements + 1] = leftText(titleX, right - titleX, windowTitle)
  else
    elements[#elements + 1] = leftText(left, math.max(0, right - left), prefix .. " " .. windowTitle)
  end
  elements[#elements + 1] = statusText(clockX, clockWidth, clockText, palette.text)
  if hasBattery then
    local color = batteryColor
    local percentWidth = percentAdvance + 12 -- Leave room for text insets without moving the right edge.
    elements[#elements + 1] = statusText(percentRight - percentWidth, percentWidth, percentText, color)
    elements[#elements + 1] = { type = "rectangle", action = "stroke", frame = { x = statusX, y = 13, w = 11, h = 7 }, strokeColor = color, strokeWidth = 1.5 }
    elements[#elements + 1] = { type = "rectangle", action = "fill", frame = { x = statusX + 12, y = 15, w = 2, h = 3 }, fillColor = color }
    if battery > 0 then
      elements[#elements + 1] = { type = "rectangle", action = "fill", frame = { x = statusX + 2, y = 15, w = 7 * battery / 100, h = 3 }, fillColor = color }
    end
    if charging then
      elements[#elements + 1] = { type = "segments", action = "stroke", strokeColor = color, strokeWidth = 1.5,
        coordinates = { { x = statusX - 4, y = 12 }, { x = statusX - 8, y = 17 },
          { x = statusX - 4, y = 17 }, { x = statusX - 8, y = 21 } } }
    end
  end
  return { displayId = view.displayId, spaceId = view.activeSpaceId, frame = frame(view.frame), visible = view.visible, elements = elements, appIconFrame = appIconFrame }
end
return Bar
