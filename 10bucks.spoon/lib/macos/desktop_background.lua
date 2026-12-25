-- Used only for an explicitly requested handoff to an already-visible empty
-- Desktop. A verified Finder backdrop is not a fallback for window navigation.
local M = {}
local function finite(n) return type(n) == 'number' and math.abs(n) < math.huge end
local function rect(x,y,w,h) return finite(x) and finite(y) and finite(w) and finite(h) and w > 0 and h > 0 end
local function inside(p,x,y,w,h) return p.x >= x and p.x < x+w and p.y >= y and p.y < y+h end
local function finderBackdrop(hs, p)
  local g = hs.axuielement.systemWideElement():elementAtPosition(p)
  local scroll = g:attributeValue('AXParent'); local root = scroll:attributeValue('AXParent')
  local pid = g:pid(); local app = hs.application.applicationForPID(pid)
  if not app or app:bundleID() ~= 'com.apple.finder' or scroll:pid() ~= pid or root:pid() ~= pid
    or g:attributeValue('AXRole') ~= 'AXGroup' or scroll:attributeValue('AXRole') ~= 'AXScrollArea'
    or root:attributeValue('AXRole') ~= 'AXApplication' then return false end
  local actions = g:actionNames(); local children = g:attributeValue('AXChildren')
  if type(children) ~= 'table' or #actions ~= 1 or actions[1] ~= 'AXShowMenu'
    or next(scroll:actionNames()) or next(root:actionNames()) then return false end
  for _,item in pairs(children) do
    local f = item:attributeValue('AXFrame')
    if not f or not rect(f.x,f.y,f.w,f.h) or inside(p,f.x,f.y,f.w,f.h) then return false end
  end
  return true
end
local function prepare(hs, target, authorized)
  if not target.regularSpaceId or not authorized() then return end
  local screen = hs.screen.find(target.displayId)
  if not screen or screen:getUUID() ~= target.displayId then return end
  local full, usable = screen:fullFrame(), screen:frame()
  local p = { x=math.floor(usable.x+usable.w/2), y=math.floor(usable.y+usable.h/2) }
  for _,row in ipairs(hs.window.list(false)) do
    if row.kCGWindowIsOnscreen ~= false then
      local b = row.kCGWindowBounds
      if not b or not rect(b.X,b.Y,b.Width,b.Height) or not finite(row.kCGWindowLayer) then return end
      if inside(p,b.X,b.Y,b.Width,b.Height) or (row.kCGWindowLayer == 0 and b.X < full.x+full.w
        and b.X+b.Width > full.x and b.Y < full.y+full.h and b.Y+b.Height > full.y) then return end
    end
  end
  if not finderBackdrop(hs,p) then return end
  for _,held in pairs(hs.eventtap.checkMouseButtons()) do if held == true then return end end
  local pointer = hs.mouse.absolutePosition()
  if not pointer or not finite(pointer.x) or not finite(pointer.y) then return end
  local event = hs.eventtap.event
  local down = event.newMouseEvent(event.types.leftMouseDown,p):setFlags({})
  local up = event.newMouseEvent(event.types.leftMouseUp,p):setFlags({})
  if hs.spaces.activeSpaceOnScreen(screen) ~= target.regularSpaceId or not authorized() then return end
  return down, up, pointer
end
function M.request(hs, target, authorized)
  local ok, down, up, pointer = pcall(prepare,hs,target,authorized)
  if not ok or not down then return false end
  local pressed = pcall(down.post,down); local released = pcall(up.post,up)
  hs.mouse.absolutePosition(pointer)
  return pressed and released -- receipt only; keyboard authority comes from native Space focus
end
return M
