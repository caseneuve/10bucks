-- Bound the native focus effect, not just the layout's choice of window.
-- An explicit desktop handoff may change keyboard scope; local navigation may not.
local M, activate = {}, nil
local function exactWindow(ax, id, pid)
  if not activate then
    local root = debug.getinfo(1, 'S').source:match('^@(.*)/lib/macos/desktop_focus%.lua$')
    activate = assert(package.loadlib(root .. '/native/build/exact_focus.so', 'luaopen_exact_focus'))()
  end
  return activate(ax, id, pid)
end

function M.request(hs, window, record, target, authorized, handoff, exact)
  if not record or not record.element or not authorized or not authorized() then return false end
  -- Dock AX and generation guards may outlive the prior Space observation.
  -- Take the scope and frontmost reads after those guards, just before dispatch.
  local screen = window:screen()
  if not screen or screen:getUUID() ~= target.displayId or
    hs.spaces.activeSpaceOnScreen(target.displayId) ~= target.spaceId or
    (not handoff and hs.spaces.focusedSpace() ~= target.spaceId) then return false end
  local front = hs.application.frontmostApplication()
  local pid = front and front:pid()
  if type(pid) ~= 'number' then return false end
  -- becomeMain does not activate a background app. Never call window:focus(),
  -- which can bring a sibling window on another desktop to the foreground.
  if not handoff and pid == record.pid then return not not window:becomeMain() end
  return (exact or exactWindow)(record.element, target.windowId, record.pid)
end
return M
