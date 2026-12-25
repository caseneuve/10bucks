-- Each connected screen owns its canvas. One surviving canvas owns the clock
-- and appearance observers, even when the built-in display is disconnected.
local Canvas = require('lib.macos.bar')
local Bar = require('lib.bar')
local Bars = {}
Bars.__index = Bars
function Bars.new(hs, update)
  return setmetatable({hs=hs,update=update,canvases={}}, Bars)
end
function Bars:present(topology, cores, actual, icons, timestamp, dark, battery, charging, mode)
  for id, canvas in pairs(self.canvases) do
    if not topology.byDisplay[id] then
      canvas:stop(); self.canvases[id] = nil
      if self.observerOwner == id then self.observerOwner = nil end
    end
  end
  local offset = 0
  for _,id in ipairs(topology.displayOrder) do
    local context = topology.byDisplay[id]
    local canvas = self.canvases[id]
    if not canvas then canvas = Canvas.new(self.hs,self.update); self.canvases[id] = canvas end
    if not self.observerOwner then canvas:start(); self.observerOwner = id end
    local focus = actual.spaceId ~= nil and actual.spaceId == context.nativeSpaceId and actual or {}
    local status, layout = {}, 'stack'
    local core = cores[context.regularSpaceId]
    if core then status,layout = core:status() end
    local icon = icons[focus.bundleID] or nil -- false caches an unavailable icon
    local view = Bar.view({context=context, desktopOffset=offset, status=status, layout=layout, actual=focus,
      modeLabel=mode and mode.spaceId == context.nativeSpaceId and mode.label or nil, timestamp=timestamp, dark=dark, batteryPercentage=battery, batteryCharging=charging})
    canvas:present(Bar.format(view, icon ~= nil), icon)
    offset = offset + #context.regularPositions
  end
end
-- AppKit may reposition an existing canvas during unplug even when its
-- requested barFrame is unchanged. Reapply on the next visible publication.
function Bars:screenChanged()
  for _,canvas in pairs(self.canvases) do canvas.frame = nil end
end
function Bars:timerCount()
  local n = 0
  for _,canvas in pairs(self.canvases) do n = n + canvas:timerCount() end
  return n
end
function Bars:stop()
  self.observerOwner = nil
  for id,canvas in pairs(self.canvases) do canvas:stop(); self.canvases[id] = nil end
end
return Bars
