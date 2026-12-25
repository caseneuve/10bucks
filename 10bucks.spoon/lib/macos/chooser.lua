local failures = {
  ["stale-chooser-target"] = "This window is no longer available. Visit it, then reopen the chooser.",
  ["chooser-restoration-deferred"] = "Restore the fullscreen window manually, then try again.",
  ["managed-window-hidden"] = "Unhide the application, then try again.",
  ["managed-restore-failed"] = "Could not restore this window. Visit it, then try again.",
  ["desktop-switch-pending"] = "Wait for the desktop switch to finish, then choose the window again.",
  ["desktop-creation-pending"] = "Wait for desktop creation to finish, then choose the window again.",
  ["managed-focus-failed"] = "Could not focus this window. Visit it, then try again.",
}

local Adapter = {}
Adapter.__index = Adapter

local function suppressSourceFocus(module, chooser)
  local previous, hook = module.globalCallback
  hook = function(which, event)
    -- HS passes a new userdata wrapper for the same native chooser; use __eq.
    if chooser and which == chooser and (event == "willOpen" or event == "didClose") then return end
    if previous ~= nil then return previous(which, event) end
  end
  module.globalCallback = hook
  return function()
    chooser = nil -- A later hook may still delegate through this one.
    if module.globalCallback == hook then module.globalCallback = previous end
  end
end

function Adapter:_releaseFocusHook()
  local release = self.releaseFocusHook
  self.releaseFocusHook = nil
  if release then release() end
end

function Adapter.new(hs, choices, select, cancelled)
  local dynamic = type(choices) == "function"
  local self = setmetatable({ choices = dynamic and choices or function() return choices end, module = hs.chooser }, Adapter)
  self.chooser = hs.chooser.new(function(choice)
    if not self.chooser then return end -- hide during stop can complete synchronously
    -- Native hide/didClose precedes completion. On cancel observe AppKit's
    -- result without issuing a corrective focus request.
    self:_releaseFocusHook()
    if not choice and cancelled then cancelled() end
    if choice then
      local ok, reason = select(choice)
      if not ok then hs.alert.show("10bucks: " .. (failures[reason] or "Could not focus this window. Reopen the chooser and try again.")) end
    end
  end)
  -- Installed 1.1.1 query callbacks replace native substring filtering.
  if dynamic then
    self.chooser:queryChangedCallback(function(query)
      if self.chooser then self.chooser:choices(choices(query)) end
    end)
  end -- static choices use the native search field's filtering
  return self
end

function Adapter:refresh()
  if self.chooser:isVisible() then self.chooser:choices(self.choices(self.chooser:query())) end
end

function Adapter:show()
  self.chooser:query("")
  self.chooser:choices(self.choices(""))
  if not self.releaseFocusHook then self.releaseFocusHook = suppressSourceFocus(self.module, self.chooser) end
  local release = self.releaseFocusHook
  local ok, failure = pcall(self.chooser.show, self.chooser)
  if not ok then
    if self.releaseFocusHook == release then self:_releaseFocusHook() end
    error(failure, 0)
  end
end

function Adapter:stop()
  local chooser = self.chooser
  if not chooser then return end
  self.chooser = nil
  local hidden, hideError = pcall(function()
    if chooser:isVisible() then chooser:hide() end
  end)
  local deleted, deleteError = pcall(chooser.delete, chooser)
  self:_releaseFocusHook()
  if not hidden then error(hideError, 0) end
  if not deleted then error(deleteError, 0) end
end

return Adapter
