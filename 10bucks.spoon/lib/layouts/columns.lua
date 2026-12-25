-- Pure two- and three-column layouts. `stacks` is ordered left to right. Unavailable members stay managed; visible-column loss rebalances
-- available survivors in the reducer, never in projection.
local Columns = { id = "columns" }

function Columns.supports(eventType)
  return eventType == "Admit" or eventType == "Remove" or eventType == "ManagedFocusObserved"
    or eventType == "FocusNext" or eventType == "FocusPrevious" or eventType == "FocusLeftGroup"
    or eventType == "FocusRightGroup" or eventType == "RecoverSource" or eventType == "MoveFocusedToOther" or eventType == "SwapGroups"
    or eventType == "ResizeRatio" or eventType == "ResizeRatioDelta" or eventType == "ResetRatio" or eventType == "Synchronize"
    or eventType == "AvailabilityChanged"
end

local function validId(value)
  if type(value) == "string" then return value ~= "" end
  return type(value) == "number" and value == value
end

local function arrayLength(value)
  if type(value) ~= "table" or getmetatable(value) ~= nil then return nil end
  local maximum = 0
  for key in pairs(value) do
    if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return nil end
    if key > maximum then maximum = key end
  end
  for index = 1, maximum do
    if value[index] == nil then return nil end
  end
  return maximum
end

local function plain(value, seen)
  local kind = type(value)
  if kind == "nil" or kind == "boolean" or kind == "string" then return true end
  if kind == "number" then return value == value end
  if kind ~= "table" or getmetatable(value) ~= nil then return false end
  seen = seen or {}
  if seen[value] then return false end
  seen[value] = true
  for key, item in pairs(value) do
    if not plain(key, seen) or not plain(item, seen) then
      seen[value] = nil
      return false
    end
  end
  seen[value] = nil
  return true
end

local function memberSet(memberIds)
  local length = arrayLength(memberIds)
  if length == nil then return nil, "member IDs must be a plain dense array" end
  local members = {}
  for index = 1, length do
    local id = memberIds[index]
    if not validId(id) or members[id] then return nil, "member IDs must be unique valid identities" end
    members[id] = true
  end
  return members
end

local function ratioConfig(context)
  local config = context and context.config
  if type(config) ~= "table" or getmetatable(config) ~= nil then return nil, "columns requires plain ratio config" end
  local minimum, maximum, default = config.minRatio, config.maxRatio, config.defaultRatio
  if type(minimum) ~= "number" or type(maximum) ~= "number" or type(default) ~= "number"
    or minimum ~= minimum or maximum ~= maximum or default ~= default
    or minimum <= 0 or maximum >= 1 or minimum > maximum or default < minimum or default > maximum then
    return nil, "columns ratio config is invalid"
  end
  return { min = minimum, max = maximum, default = default }
end

local function copyMembers(members)
  local result = {}
  for index, memberId in ipairs(members) do result[index] = memberId end
  return result
end

local function copyStack(stack)
  return { members = copyMembers(stack.members), selectedId = stack.selectedId }
end

local function copyStacks(stacks)
  local result = {}
  for index, stack in ipairs(stacks) do result[index] = copyStack(stack) end
  return result
end

local function copyState(state, stacks, activeStack, ratio)
  return {
    stacks = stacks or copyStacks(state.stacks),
    activeStack = activeStack, confirmedGroup = state.confirmedGroup, previousGroup = state.previousGroup,
    ratio = ratio == nil and state.ratio or ratio,
    leftDivider = state.leftDivider, rightDivider = state.rightDivider,
  }
end

local function isAvailable(availability, memberId)
  return type(availability) == "table" and availability[memberId] == true
end

local function stackIndexForMember(state, memberId)
  for stackIndex, stack in ipairs(state.stacks) do
    for _, id in ipairs(stack.members) do
      if id == memberId then return stackIndex end
    end
  end
end

local function stackHasAvailable(stack, availability)
  for _, memberId in ipairs(stack.members) do
    if isAvailable(availability, memberId) then return true end
  end
  return false
end

-- Refill a visually empty side with the newest available survivor. Unavailable
-- members keep their assignments; they must not prevent a visible split.
local function rebalanceAvailable(state, context, recoverSource)
  if #state.stacks == 0 then return state end
  local availability = context.availableMembers
  if #state.stacks == 1 then
    local count, newest = 0, nil
    for index, id in ipairs(state.stacks[1].members) do
      if isAvailable(availability, id) then count = count + 1; newest = index end
    end
    if count < 2 then return state end
    local stacks = copyStacks(state.stacks)
    local id = table.remove(stacks[1].members, newest)
    local active = stacks[1].selectedId == id and 2 or 1
    if active == 2 then
      for index = #stacks[1].members, 1, -1 do
        if isAvailable(availability, stacks[1].members[index]) then stacks[1].selectedId = stacks[1].members[index]; break end
      end
    end
    stacks[2] = { members = { id }, selectedId = id }
    return copyState(state, stacks, recoverSource or active)
  end
  local left, right = stackHasAvailable(state.stacks[1], availability), stackHasAvailable(state.stacks[2], availability)
  if left == right then return state end
  local source, destination = left and 1 or 2, left and 2 or 1
  local count, newest = 0, nil
  for index, id in ipairs(state.stacks[source].members) do
    if isAvailable(availability, id) then count = count + 1; newest = index end
  end
  if count < 2 then
    if state.activeStack == source then return state end
    return copyState(state, nil, source)
  end
  local stacks = copyStacks(state.stacks)
  -- Normalization is physical: all but the newest available member go left.
  local moved = {}
  for index = #stacks[source].members, 1, -1 do
    local id = stacks[source].members[index]
    if isAvailable(availability, id) and ((source == 1 and index == newest) or (source == 2 and index ~= newest)) then
      table.insert(moved, 1, table.remove(stacks[source].members, index))
    end
  end
  local selected = stacks[source].selectedId
  for _, id in ipairs(moved) do stacks[destination].members[#stacks[destination].members + 1] = id end
  stacks[destination].selectedId = moved[#moved]
  if stackIndexForMember({ stacks = stacks }, selected) ~= source then
    for index = #stacks[source].members, 1, -1 do
      local id = stacks[source].members[index]
      if isAvailable(availability, id) then stacks[source].selectedId = id; break end
    end
  end
  local active = recoverSource or stackIndexForMember({ stacks = stacks }, state.stacks[state.activeStack].selectedId)
  return copyState(state, stacks, active or source)
end

-- Three-column mode fills holes without changing the order of unaffected stacks.
local function fillThree(state, context, recover)
  local stacks = copyStacks(state.stacks)
  local available = context.availableMembers or {}
  local activeId = state.activeStack and state.stacks[state.activeStack].selectedId
  local changed = false
  for dest = 1, 3 do
    if not stacks[dest] or not stackHasAvailable(stacks[dest], available) then
      for _, donor in ipairs(stacks) do
        local count, at = 0, nil
        for i, id in ipairs(donor.members) do
          if available[id] then
            count = count + 1
            if id ~= donor.selectedId then at = i end
          end
        end
        if count > 1 then
          local id = table.remove(donor.members, at)
          local target = stacks[dest] or { members = {} }
          stacks[dest] = target
          target.members[#target.members + 1], target.selectedId = id, id
          changed = true
          break
        end
      end
    end
  end
  local active = recover and stacks[recover] and stackHasAvailable(stacks[recover], available) and recover
    or stackIndexForMember({ stacks = stacks }, activeId)
  if active and not stackHasAvailable(stacks[active], available) then
    for i, stack in ipairs(stacks) do if stackHasAvailable(stack, available) then active = i; break end end
  end
  if not changed and active == state.activeStack then return state end
  return copyState(state, stacks, active)
end

local function normalize(state, context, recover)
  if context.config.maxColumns == 3 then return fillThree(state, context, recover) end
  return rebalanceAvailable(state, context, recover)
end

function Columns.neighbor(state, delta, availability, from)
  local i = from or state.activeStack
  if not i then return end
  repeat
    i = i + delta
    if not state.stacks[i] then return end
  until stackHasAvailable(state.stacks[i], availability)
  return i
end

local function requireValid(state, memberIds, context, level)
  local valid, err = Columns.validate(state, memberIds, context)
  if not valid then error(err, level or 3) end
end

function Columns.validate(state, memberIds, context)
  if not plain(state) then return false, "columns state must contain plain, acyclic Lua values" end
  if type(state) ~= "table" or type(state.stacks) ~= "table" then return false, "columns state is malformed" end
  for key in pairs(state) do
    if key ~= "stacks" and key ~= "activeStack" and key ~= "ratio"
      and not (context and context.config and context.config.maxColumns == 3 and (key == "confirmedGroup" or key == "previousGroup" or key == "leftDivider" or key == "rightDivider")) then return false, "columns state is malformed" end
  end
  local expected, memberError = memberSet(memberIds)
  if not expected then return false, memberError end
  local config, configError = ratioConfig(context)
  if not config then return false, configError end
  if type(state.ratio) ~= "number" or state.ratio ~= state.ratio or state.ratio < config.min or state.ratio > config.max then
    return false, "columns ratio is outside configured bounds"
  end

  if context.config.maxColumns == 3 then
    local l, r = state.leftDivider, state.rightDivider
    if type(l) ~= "number" or type(r) ~= "number" or not (l >= .2 and r <= .8 and r - l >= .2 - 1e-12) then
      return false, "invalid three-column dividers"
    end
  end
  local count = arrayLength(state.stacks)
  if count == nil or count > (context.config.maxColumns or 2) then return false, "invalid column stack count" end
  for _, key in ipairs({ "confirmedGroup", "previousGroup" }) do
    local i = state[key]
    if i ~= nil and (type(i) ~= "number" or i % 1 ~= 0 or i < 1 or i > count) then return false, "invalid swap history" end
  end
  if count == 0 then
    if next(expected) ~= nil or state.activeStack ~= nil then return false, "empty columns state has invalid members or active stack" end
    return true
  end
  if type(state.activeStack) ~= "number" or state.activeStack % 1 ~= 0 or state.activeStack < 1 or state.activeStack > count then
    return false, "columns active stack is invalid"
  end

  local seen = {}
  for _, stack in ipairs(state.stacks) do
    if type(stack) ~= "table" or getmetatable(stack) ~= nil or type(stack.members) ~= "table" then
      return false, "columns stack is malformed"
    end
    for key in pairs(stack) do
      if key ~= "members" and key ~= "selectedId" then return false, "columns stack is malformed" end
    end
    local length = arrayLength(stack.members)
    if length == nil or length == 0 then return false, "columns durable stacks must be non-empty dense arrays" end
    local selected = false
    for index = 1, length do
      local memberId = stack.members[index]
      if not validId(memberId) or seen[memberId] or not expected[memberId] then
        return false, "columns members must be unique known identities"
      end
      seen[memberId] = true
      if memberId == stack.selectedId then selected = true end
    end
    if not selected then return false, "columns stack selection must be a member" end
  end
  for memberId in pairs(expected) do
    if not seen[memberId] then return false, "columns and member IDs disagree" end
  end
  return true
end

local function lastFocusedMember(stack, context)
  local history = context and context.managedFocusHistory or {}
  for i = #history, 1, -1 do
    local id = history[i]
    if isAvailable(context.availableMembers, id) then
      for _, member in ipairs(stack.members) do if member == id then return id end end
    end
  end
end

function Columns.initialState(memberIds, context)
  memberIds = memberIds or {}
  local expected, err = memberSet(memberIds)
  if not expected then error(err, 2) end
  local config, configError = ratioConfig(context)
  if not config then error(configError, 2) end

  local stacks = {}
  local count = #memberIds
  if count == 1 then
    stacks[1] = { members = { memberIds[1] }, selectedId = memberIds[1] }
  elseif count >= 2 then
    local left = {}
    local groups = math.min(count, context.config.maxColumns or 2)
    for index = 1, count - groups + 1 do left[index] = memberIds[index] end
    stacks[1] = { members = left, selectedId = left[#left] }
    for i = 2, groups do
      local id = memberIds[count - groups + i]
      stacks[i] = { members = { id }, selectedId = id }
    end
  end
  -- New groups inherit their most recent available managed focus, not z-order
  -- or a reordering of admission membership. Existing layout states retain their
  -- own selections on later activations.
  for _, stack in ipairs(stacks) do
    stack.selectedId = lastFocusedMember(stack, context) or stack.selectedId
  end
  local activeStack = #stacks > 0 and #stacks or nil
  if validId(context and context.focusedMemberId) then
    local focusedStack = stackIndexForMember({ stacks = stacks }, context.focusedMemberId)
    if focusedStack then
      activeStack = focusedStack
      stacks[focusedStack].selectedId = context.focusedMemberId
    end
  end
  local state = { stacks = stacks, activeStack = activeStack, ratio = config.default }
  if context.config.maxColumns == 3 then
    state.leftDivider, state.rightDivider = 1/3, 2/3
    state = fillThree(state, context)
    state.confirmedGroup = stackIndexForMember(state, context.actualMemberId)
  end
  requireValid(state, memberIds, context, 2)
  return state
end

function Columns.memberIds(state)
  if type(state) ~= "table" or type(state.stacks) ~= "table" then return {} end
  local members = {}
  for _, stack in ipairs(state.stacks) do
    if type(stack) == "table" and type(stack.members) == "table" then
      for _, memberId in ipairs(stack.members) do members[#members + 1] = memberId end
    end
  end
  return members
end

function Columns.reduce(state, event, context)
  requireValid(state, (function()
    local members = {}
    for _, stack in ipairs(state.stacks) do for _, id in ipairs(stack.members) do members[#members + 1] = id end end
    return members
  end)(), context, 2)
  if not plain(event) or type(event) ~= "table" or type(event.type) ~= "string" then
    error("columns event must be plain data with a type", 2)
  end
  local config, configError = ratioConfig(context)
  if not config then error(configError, 2) end

  if event.type == "AvailabilityChanged" then
    return normalize(state, context, event.recoverSource and event.sourceGroup or nil)
  end

  if event.type == "Synchronize" then
    local expected, err = memberSet(event.memberIds)
    if not expected then error(err, 2) end
    local nextState = state
    local existing = Columns.memberIds(nextState)
    for _, memberId in ipairs(existing) do
      if not expected[memberId] then nextState = Columns.reduce(nextState, { type = "Remove", memberId = memberId }, context) end
    end
    for _, memberId in ipairs(event.memberIds) do
      if not stackIndexForMember(nextState, memberId) then
        nextState = Columns.reduce(nextState, { type = "Admit", memberId = memberId }, context)
      end
    end
    if context and validId(context.focusedMemberId) and stackIndexForMember(nextState, context.focusedMemberId) then
      nextState = Columns.reduce(nextState, { type = "ManagedFocusObserved", memberId = context.focusedMemberId }, context)
    end
    return normalize(nextState, context)
  end

  if event.type == "Admit" then
    if not validId(event.memberId) then error("Admit requires a memberId", 2) end
    if stackIndexForMember(state, event.memberId) then return state end
    local stacks = copyStacks(state.stacks)
    if #stacks == 0 then
      stacks[1] = { members = { event.memberId }, selectedId = event.memberId }
      return copyState(state, stacks, 1)
    end
    if context.config.maxColumns == 3 then
      local dest = state.activeStack
      if isAvailable(context.availableMembers, event.memberId) then
        for i = 1, 3 do
          if not stacks[i] or not stackHasAvailable(stacks[i], context.availableMembers) then dest = i; break end
        end
      end
      local stack = stacks[dest] or { members = {} }
      stacks[dest] = stack
      stack.members[#stack.members + 1], stack.selectedId = event.memberId, event.memberId
      return copyState(state, stacks, dest)
    end
    if #stacks == 1 then
      stacks[2] = { members = { event.memberId }, selectedId = event.memberId }
      return copyState(state, stacks, 2)
    end
    local left, right = stackHasAvailable(stacks[1], context.availableMembers), stackHasAvailable(stacks[2], context.availableMembers)
    -- Admission uses visible occupancy, excluding the new member itself.
    local active = state.activeStack
    if left ~= right and isAvailable(context.availableMembers, event.memberId) then
      if right then stacks[1], stacks[2] = stacks[2], stacks[1] end
      active = 2
    elseif not left and not right and isAvailable(context.availableMembers, event.memberId) then
      active = 1
    end
    local target = stacks[active]
    target.members[#target.members + 1] = event.memberId
    target.selectedId = event.memberId
    return copyState(state, stacks, active)
  end

  if event.type == "Remove" then
    if not validId(event.memberId) then error("Remove requires a memberId", 2) end
    local stackIndex = stackIndexForMember(state, event.memberId)
    if not stackIndex then return state end
    local stacks = copyStacks(state.stacks)
    local stack = stacks[stackIndex]
    local removedIndex
    for index, memberId in ipairs(stack.members) do if memberId == event.memberId then removedIndex = index; break end end
    table.remove(stack.members, removedIndex)
    local active = state.activeStack
    local removedActiveStack = active == stackIndex or event.recoverSource == true
    if #stack.members == 0 then
      table.remove(stacks, stackIndex)
      if #stacks == 0 then
        active = nil
      else
        active = math.min(active - (active > stackIndex and 1 or 0), #stacks)
      end
    else
      if stack.selectedId == event.memberId then stack.selectedId = stack.members[#stack.members] end
      if event.recoverSource == true then active = stackIndex end
    end
    local nextState = copyState(state, stacks, active)
    if #stack.members == 0 then
      for _, key in ipairs({ "confirmedGroup", "previousGroup" }) do
        local i = state[key]
        if i and i >= stackIndex then nextState[key] = i > stackIndex and i - 1 or nil end
      end
    end
    return normalize(nextState, context, removedActiveStack and stackIndex or nil)
  end

  if event.type == "RecoverSource" then
    local source = event.sourceGroup
    if type(source) ~= "number" or source < 1 or source > #state.stacks then return state end
    local stack, target = state.stacks[source]
    for index = #(context.managedFocusHistory or {}), 1, -1 do
      local candidate = context.managedFocusHistory[index]
      if stackIndexForMember(state, candidate) == source and isAvailable(context.availableMembers, candidate) then
        target = candidate; break
      end
    end
    if not target then
      for index = #stack.members, 1, -1 do
        if isAvailable(context.availableMembers, stack.members[index]) then target = stack.members[index]; break end
      end
    end
    if not target then return state end
    local stacks = copyStacks(state.stacks)
    stacks[source].selectedId = target
    return copyState(state, stacks, source)
  end

  if event.type == "ManagedFocusObserved" then
    if not validId(event.memberId) then error("ManagedFocusObserved requires a memberId", 2) end
    local stackIndex = stackIndexForMember(state, event.memberId)
    if not stackIndex then return state end
    local stack = state.stacks[stackIndex]
    local visit = context.config.maxColumns == 3 and event.confirmed and stackIndex ~= state.confirmedGroup
    if not visit and state.activeStack == stackIndex and stack.selectedId == event.memberId then return state end
    local stacks = copyStacks(state.stacks)
    stacks[stackIndex].selectedId = event.memberId
    local result = copyState(state, stacks, stackIndex)
    if visit then result.previousGroup, result.confirmedGroup = state.confirmedGroup, stackIndex end
    return result
  end

  if event.type == "FocusNext" or event.type == "FocusPrevious" then
    if #state.stacks == 0 then return state end
    local stack = state.stacks[state.activeStack]
    local fromMemberId = event.fromMemberId or stack.selectedId
    local startIndex
    for index, memberId in ipairs(stack.members) do
      if memberId == fromMemberId then startIndex = index; break end
      if memberId == stack.selectedId then startIndex = index end
    end
    local delta = event.type == "FocusNext" and 1 or -1
    local target
    for offset = 1, #stack.members do
      local index = ((startIndex - 1 + delta * offset) % #stack.members) + 1
      if isAvailable(context.availableMembers, stack.members[index]) then target = stack.members[index]; break end
    end
    if not target or target == stack.selectedId then return state end
    local stacks = copyStacks(state.stacks)
    stacks[state.activeStack].selectedId = target
    return copyState(state, stacks, state.activeStack)
  end

  if event.type == "FocusLeftGroup" or event.type == "FocusRightGroup" then
    local destination = Columns.neighbor(state, event.type == "FocusLeftGroup" and -1 or 1, context.availableMembers)
    if not destination then return state end
    local stack = state.stacks[destination]
    -- Direction is physical and idempotent. The focus request does not
    -- overwrite retained selection; matching actual focus updates it.
    if not stackHasAvailable(stack, context.availableMembers) then return state end
    if state.activeStack == destination then return state end
    return copyState(state, nil, destination)
  end

  if event.type == "MoveFocusedToOther" then
    if not event.delta and (context.config.maxColumns == 3 or #state.stacks ~= 2) then return state, "requires-two-columns" end
    -- COL-006/FOCUS-002: composition supplies the actual authorized member.
    local sourceIndex = event.memberId and stackIndexForMember(state, event.memberId)
    if not sourceIndex then return state, "unknown-member" end
    local destinationIndex
    if event.delta == nil then destinationIndex = sourceIndex == 1 and 2 or 1
    elseif event.delta == -1 or event.delta == 1 then destinationIndex = Columns.neighbor(state, event.delta, context.availableMembers, sourceIndex) end
    if not destinationIndex then return state, "no-adjacent-column" end
    local source = state.stacks[sourceIndex]
    local sole = #source.members == 1
    if context.config.maxColumns == 3 then
      sole = true
      for _, id in ipairs(source.members) do
        if id ~= event.memberId and isAvailable(context.availableMembers, id) then sole = false; break end
      end
    end
    if sole then
      local destination = state.stacks[destinationIndex]
      local replacementIndex, selectedPeerIndex
      for index = #destination.members, 1, -1 do
        local memberId = destination.members[index]
        if isAvailable(context.availableMembers, memberId) then
          if memberId ~= destination.selectedId then replacementIndex = index; break end
          selectedPeerIndex = index
        end
      end
      -- Directional moves in three-column mode can exchange the only two
      -- visible members. Keep unavailable members in their physical slots.
      local exchange = not replacementIndex and context.config.maxColumns == 3 and selectedPeerIndex
      replacementIndex = replacementIndex or exchange
      if not replacementIndex then return state, "no-eligible-replacement" end
      local stacks = copyStacks(state.stacks)
      local replacementId = table.remove(stacks[destinationIndex].members, replacementIndex)
      for i, id in ipairs(source.members) do
        if id == event.memberId then stacks[sourceIndex].members[i] = replacementId; break end
      end
      stacks[sourceIndex].selectedId = replacementId
      table.insert(stacks[destinationIndex].members, exchange or 1, event.memberId)
      stacks[destinationIndex].selectedId = event.memberId
      return copyState(state, stacks, destinationIndex)
    end
    local selectedId = event.memberId
    local selectedIndex
    for index, memberId in ipairs(source.members) do if memberId == selectedId then selectedIndex = index; break end end
    local stacks = copyStacks(state.stacks)
    local newSource, destination = stacks[sourceIndex], stacks[destinationIndex]
    table.remove(newSource.members, selectedIndex)
    if newSource.selectedId == selectedId then
      newSource.selectedId = lastFocusedMember(newSource, context) or newSource.members[math.min(selectedIndex, #newSource.members)]
    end
    destination.members[#destination.members + 1] = selectedId
    destination.selectedId = selectedId
    return copyState(state, stacks, destinationIndex)
  end

  if event.type == "SwapGroups" then
    if context.config.maxColumns == 3 then
      local from = stackIndexForMember(state, context.actualMemberId) or state.activeStack
      if not from or not stackHasAvailable(state.stacks[from], context.availableMembers) then return state, "no-visible-source" end
      local to
      if event.delta ~= nil then
        if event.delta ~= -1 and event.delta ~= 1 then return state, "invalid-direction" end
        to = Columns.neighbor(state, event.delta, context.availableMembers, from)
      else
        to = state.previousGroup
        if not to or to == from or not stackHasAvailable(state.stacks[to], context.availableMembers) then
          to = Columns.neighbor(state, 1, context.availableMembers, from) or Columns.neighbor(state, -1, context.availableMembers, from)
        end
      end
      if not to then return state, "no-visible-partner" end
      local stacks = copyStacks(state.stacks)
      stacks[from], stacks[to] = stacks[to], stacks[from]
      local result = copyState(state, stacks, to)
      result.previousGroup, result.confirmedGroup = from, to
      return result
    end
    if #state.stacks ~= 2 then return state end
    local stacks = { copyStack(state.stacks[2]), copyStack(state.stacks[1]) }
    return copyState(state, stacks, state.activeStack == 1 and 2 or 1)
  end

  if event.type == "ResizeRatio" or event.type == "ResizeRatioDelta" then
    local field, low, high = "ratio", config.min, config.max
    if context.config.maxColumns == 3 then
      local count = 0
      for _, stack in ipairs(state.stacks) do if stackHasAvailable(stack, context.availableMembers) then count = count + 1 end end
      if count < 2 then return state end
      if count == 3 then
        local active = stackIndexForMember(state, context.actualMemberId) or state.activeStack
        if active == 2 and event.type == "ResizeRatioDelta" then
          local delta = event.delta
          if type(delta) ~= "number" or delta ~= delta then error("ResizeRatioDelta requires a numeric delta", 2) end
          -- Keep the midpoint fixed, including when either outer column hits its minimum.
          local left, right = state.leftDivider, state.rightDivider
          local step = math.max(math.min(0, (.2 - (right - left)) / 2),
            math.min(delta / 2, left - .2, .8 - right))
          if math.abs(step) < 1e-12 then return state end
          local nextState = copyState(state, nil, state.activeStack)
          nextState.leftDivider, nextState.rightDivider = left - step, right + step
          return nextState
        end
        if active == 1 then field, low, high = "leftDivider", .2, state.rightDivider - .2
        else field, low, high = "rightDivider", state.leftDivider + .2, .8 end
      end
    end
    local ratio = event.ratio
    if event.type == "ResizeRatioDelta" then
      if type(event.delta) ~= "number" or event.delta ~= event.delta then error("ResizeRatioDelta requires a numeric delta", 2) end
      ratio = math.max(low, math.min(high, state[field] + event.delta))
    end
    if type(ratio) ~= "number" or ratio ~= ratio then error("ResizeRatio requires a numeric ratio", 2) end
    if ratio < low or ratio > high or ratio == state[field] then return state end
    local nextState = copyState(state, nil, state.activeStack)
    nextState[field] = ratio
    return nextState
  end

  if event.type == "ResetRatio" then
    local three = context.config.maxColumns == 3
    if state.ratio == config.default and (not three or (state.leftDivider == 1/3 and state.rightDivider == 2/3)) then return state end
    local nextState = copyState(state, nil, state.activeStack, config.default)
    if three then nextState.leftDivider, nextState.rightDivider = 1/3, 2/3 end
    return nextState
  end

  error("unsupported columns event: " .. event.type, 2)
end

function Columns.project(state, availability, workArea, context)
  local members = {}
  for _, stack in ipairs(state.stacks) do for _, id in ipairs(stack.members) do members[#members + 1] = id end end
  requireValid(state, members, context, 2)
  if type(workArea) ~= "table" or type(workArea.x) ~= "number" or type(workArea.y) ~= "number"
    or type(workArea.w) ~= "number" or type(workArea.h) ~= "number" then
    error("columns projection requires a numeric work area", 2)
  end
  if type(context) ~= "table" or not validId(context.displayId) or not validId(context.spaceId) then
    error("columns projection requires explicit displayId and spaceId", 2)
  end
  local availableStacks = {}
  for index, stack in ipairs(state.stacks) do availableStacks[index] = stackHasAvailable(stack, availability) end
  local availableCount = 0
  for _, present in pairs(availableStacks) do if present then availableCount = availableCount + 1 end end
  -- COL-010: one uniform gap, with ratio applied to the remaining column width.
  local gap = context.config.columnGap
  if gap == nil then gap = 0 end
  if type(gap) ~= "number" or not (gap >= 0 and gap < math.huge) then
    error("columns columnGap must be finite nonnegative points", 2)
  end
  local gutters = math.max(2, availableCount + 1)
  gap = math.min(gap, math.max(0, workArea.w / gutters),
    math.max(0, workArea.h / 2))
  local x, y, height = workArea.x + gap, workArea.y + gap, math.max(0, workArea.h - 2 * gap)
  local width = math.max(0, workArea.w - gutters * gap)
  local intents, visibleIndex = {}, 0
  for index, stack in ipairs(state.stacks) do
    if availableStacks[index] then
      local frame
      if context.config.maxColumns == 3 then
        visibleIndex = visibleIndex + 1
        local w = width
        if availableCount == 2 then w = visibleIndex == 1 and width * state.ratio or width - width * state.ratio
        elseif availableCount == 3 then
          local a, b = width * state.leftDivider, width * state.rightDivider
          w = index == 1 and a or (index == 2 and b - a or width - b)
        end
        frame = { x = x, y = y, w = w, h = height }
        x = x + w + gap
      elseif availableCount == 1 then frame = { x = x, y = y, w = width, h = height }
      elseif index == 1 then frame = { x = x, y = y, w = width * state.ratio, h = height }
      else frame = { x = x + width * state.ratio + gap, y = y, w = width * (1 - state.ratio), h = height } end
      for _, memberId in ipairs(stack.members) do
        if isAvailable(availability, memberId) then
          intents[#intents + 1] = { windowId = memberId, displayId = context.displayId, spaceId = context.spaceId,
            frame = { x = frame.x, y = frame.y, w = frame.w, h = frame.h } }
        end
      end
    end
  end
  return intents
end

function Columns.status(state, availability, context)
  local members = {}
  for _, stack in ipairs(state.stacks) do for _, id in ipairs(stack.members) do members[#members + 1] = id end end
  -- Status has no layout context in the minimal interface. When callers do
  -- supply one, validate its configured bounds; otherwise still reject a
  -- structurally invalid physical ratio.
  local validationContext = context or { config = { minRatio = 0.000001, maxRatio = 0.999999, defaultRatio = 0.5 } }
  requireValid(state, members, validationContext, 2)
  if not state.activeStack then return { position = nil, count = 0, groupPosition = nil, groupCount = 0 } end
  local stack, available = state.stacks[state.activeStack], {}
  for _, memberId in ipairs(stack.members) do if isAvailable(availability, memberId) then available[#available + 1] = memberId end end
  local position
  for index, memberId in ipairs(available) do if memberId == stack.selectedId then position = index; break end end
  return { position = position, count = #available, groupPosition = state.activeStack, groupCount = #state.stacks }
end

return Columns
