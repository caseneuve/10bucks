-- Deletion proof is independent of the process-pinned startup discovery worker.
local M, offscreenMembers = {}, nil
function M.spaceEmpty(hs, spaceId, prior)
  if not offscreenMembers then
    local source = debug.getinfo(1, "S").source:sub(2)
    local root = assert(source:match("^(.*)/lib/macos/space_empty%.lua$"))
    offscreenMembers = assert(package.loadlib(root .. "/native/build/space_empty.so", "luaopen_space_empty"))()
  end
  local ids = hs.spaces.windowsForSpace(spaceId, true)
  local members = type(ids) == 'table' and offscreenMembers(ids)
  if type(members) ~= 'table' then return nil end
  local exemptions = {}
  for id,pid in pairs(members) do
    local saved = prior and prior[id]
    -- After switching away, *every* source window might look off screen.
    -- Never grant a new exemption then; reconfirm the original one instead.
    if prior and (not saved or saved.pid ~= pid) then return nil end
    local owners = hs.spaces.windowSpaces(id)
    local source, survivor
    for _,space in ipairs(owners or {}) do
      if space == spaceId then source = true
      elseif (not saved or space == saved.survivor) and hs.spaces.spaceType(space) == 'user' then survivor = space end
    end
    if not source or not survivor then return nil end
    exemptions[id] = {pid=pid, survivor=survivor}
  end
  return exemptions
end
return M
