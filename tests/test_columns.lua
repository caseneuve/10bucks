local Columns = require("lib.layouts.columns")

local function equal(actual, expected)
  assert(actual == expected, string.format("expected %s, got %s", tostring(expected), tostring(actual)))
end

local function deepEqual(actual, expected)
  if type(actual) ~= type(expected) then return false end
  if type(actual) ~= "table" then return actual == expected end
  for key, value in pairs(actual) do
    if not deepEqual(value, expected[key]) then return false end
  end
  for key in pairs(expected) do
    if actual[key] == nil then return false end
  end
  return true
end

local function available(...)
  local result = {}
  for _, id in ipairs({ ... }) do result[id] = true end
  return result
end

local function context(overrides)
  local value = {
    displayId = "built-in",
    spaceId = "space-1",
    availableMembers = {},
    config = { minRatio = 0.25, maxRatio = 0.75, defaultRatio = 0.5 },
  }
  for key, item in pairs(overrides or {}) do value[key] = item end
  return value
end

local function assertValid(state, memberIds, ctx)
  local valid, err = Columns.validate(state, memberIds, ctx or context())
  assert(valid, err)
end

return {
  ["COL-008 COL-011: either physical divider moves independently and retains its width across occupancy changes"] = function()
    local ctx = context({config={maxColumns=3,minRatio=.3,maxRatio=.7,defaultRatio=.5},
      actualMemberId='a',availableMembers=available('a','b','c')})
    local s=Columns.initialState({'a','b','c'},ctx)
    local function step(delta)
      s=Columns.reduce(s,{type='ResizeRatioDelta',delta=delta},ctx)
      assertValid(s,{'a','b','c'},ctx)
    end
    step(.05)
    assert(s.leftDivider==1/3+.05 and s.rightDivider==2/3)
    ctx.actualMemberId='c'; step(-.05)
    assert(s.leftDivider==1/3+.05 and s.rightDivider==2/3-.05)
    for i=1,10 do step(-.05) end
    assert(math.abs(s.rightDivider-s.leftDivider-.2)<1e-10)
    local left,right=s.leftDivider,s.rightDivider
    ctx.availableMembers.b=nil; step(.05)
    local frames=Columns.project(s,ctx.availableMembers,{x=0,y=0,w=600,h=400},ctx)
    assert(math.abs(frames[1].frame.w-330)<1e-8 and s.leftDivider==left and s.rightDivider==right)
    ctx.availableMembers.b=true
    s=Columns.reduce(s,{type='ResetRatio'},ctx)
    assert(s.leftDivider==1/3 and s.rightDivider==2/3 and s.ratio==.5)
  end,
  ["COL-008 COL-011: center resize preserves an asymmetric midpoint and stops both edges at the first bound"] = function()
    local ctx=context({config={maxColumns=3,minRatio=.3,maxRatio=.7,defaultRatio=.5},
      actualMemberId='a',availableMembers=available('a','b','c')})
    local s=Columns.initialState({'a','b','c'},ctx)
    local function step(d)
      s=Columns.reduce(s,{type='ResizeRatioDelta',delta=d},ctx)
      assertValid(s,{'a','b','c'},ctx)
    end
    step(-.05); ctx.actualMemberId='b'
    local l,r=s.leftDivider,s.rightDivider
    local function near(a,b) return math.abs(a-b)<1e-10 end
    step(.05); assert(near(s.leftDivider,l-.025) and near(s.rightDivider,r+.025))
    step(-.05); assert(near(s.leftDivider,l) and near(s.rightDivider,r))
    for _=1,16 do step(.05) end
    assert(near(s.leftDivider,.2) and near(s.leftDivider+s.rightDivider,l+r))
    for _=1,16 do step(-.05) end
    assert(near(s.rightDivider-s.leftDivider,.2) and near(s.leftDivider+s.rightDivider,l+r))
  end,
  ["COL-007 COL-011: previous actual column swaps entire stacks, follows selection and reverses"] = function()
    local ctx = context({config={maxColumns=3,minRatio=.5,maxRatio=.5,defaultRatio=.5},
      actualMemberId='d', availableMembers=available('a','b','c','d')})
    local s = Columns.initialState({'a','b','c','d'},ctx)
    local function step(type,id,confirmed)
      s = Columns.reduce(s,{type=type, memberId=id, confirmed=confirmed},ctx)
    end
    step('ManagedFocusObserved','a',true); ctx.actualMemberId='a'
    step('ManagedFocusObserved','b',true); ctx.actualMemberId='b'
    step('ManagedFocusObserved','c') -- speculative target must not replace the partner
    step('ManagedFocusObserved','b',true)
    local function swap() step('SwapGroups'); assertValid(s,{'a','b','c','d'},ctx) end
    swap(); assert(s.activeStack==3 and deepEqual(s.stacks[3].members,{'a','b'}) and s.stacks[3].selectedId=='b')
    step('ManagedFocusObserved','b',true)
    swap(); assert(s.activeStack==1 and s.stacks[3].selectedId=='d')
    s=Columns.reduce(s,{type='SwapGroups',delta=1},ctx)
    assert(s.activeStack==2 and deepEqual(s.stacks[2].members,{'a','b'}) and s.stacks[2].selectedId=='b')
    s=Columns.reduce(s,{type='SwapGroups',delta=-1},ctx)
    assert(s.activeStack==1 and deepEqual(s.stacks[1].members,{'a','b'}))
    assert(Columns.reduce(s,{type='SwapGroups',delta=-1},ctx)==s)
    ctx.availableMembers.d=nil
    swap(); assert(s.activeStack==2 and s.stacks[1].selectedId=='c')
  end,
  ["COL-011 COL-006: moves use an adjacent pair; outer edges refuse, singly occupied peers exchange"] = function()
    local ids = { 'a', 'b', 'c', 'd', 'e' }
    local ctx = context({ focusedMemberId = 'a', availableMembers = available(table.unpack(ids)),
      config = { maxColumns = 3, minRatio = .5, maxRatio = .5, defaultRatio = .5, columnGap = 2 } })
    local s = Columns.initialState(ids, ctx)
    local function step(type, id, delta) return Columns.reduce(s, {type=type, memberId=id, delta=delta}, ctx) end
    assert(step('FocusLeftGroup') == s and step('MoveFocusedToOther', 'a', -1) == s)
    s = step('MoveFocusedToOther', 'a', 1)
    assert(s.activeStack == 2 and deepEqual(s.stacks[2].members, {'d','a'}))
    s = step('MoveFocusedToOther', 'a', 1)
    assert(s.activeStack == 3 and deepEqual(s.stacks[3].members, {'e','a'}))
    s = step('FocusLeftGroup'); assert(s.activeStack == 2)
    s = step('MoveFocusedToOther', 'd', 1)
    assert(s.stacks[2].selectedId == 'e' and deepEqual(s.stacks[3].members, {'d','a'}))
    assert(step('MoveFocusedToOther', 'd', 1) == s and step('MoveFocusedToOther', 'd') == s)
    assertValid(s, ids, ctx)
    local frames = Columns.project(s, ctx.availableMembers, {x=-320,y=0,w=308,h=200},ctx)
    assert(#frames == 5 and frames[1].frame.w == 100 and frames[1].frame.x == -318 and frames[5].frame.x == -114)
    ctx.availableMembers = available('c','a')
    s = step('AvailabilityChanged'); frames = Columns.project(s,ctx.availableMembers,{x=0,y=0,w=306,h=200},ctx)
    assert(#frames == 2 and frames[1].frame.w == 150 and frames[2].frame.x == 154)
    s = step('ManagedFocusObserved','c'); s = step('FocusRightGroup'); assert(s.activeStack == 3)
    s = step('MoveFocusedToOther','a',-1)
    assert(s.activeStack == 1 and deepEqual(s.stacks[1].members, {'b','a'}) and deepEqual(s.stacks[3].members, {'d','c'}))
    s = step('MoveFocusedToOther','a',1)
    assert(s.activeStack == 3 and s.stacks[3].selectedId == 'a' and s.stacks[1].selectedId == 'c')
  end,
  ["COL-011 COL-004: admission fills three visible groups; hiding and restoring does not discard slots"] = function()
    local ctx = context({config={maxColumns=3, minRatio=.5, maxRatio=.5, defaultRatio=.5}})
    local s = Columns.initialState({}, ctx)
    for _,id in ipairs({'a','b','c','d'}) do
      ctx.availableMembers[id] = true
      s = Columns.reduce(s,{type='Admit',memberId=id},ctx)
    end
    assert(#s.stacks == 3 and deepEqual(s.stacks[3].members,{'c','d'}))
    ctx.availableMembers.a = nil
    s = Columns.reduce(s,{type='AvailabilityChanged'},ctx)
    assert(deepEqual(s.stacks[1].members,{'a','c'}) and s.stacks[1].selectedId=='c')
    ctx.availableMembers.a = true
    local nextState = Columns.reduce(s,{type='AvailabilityChanged'},ctx)
    assert(nextState == s)
    assertValid(s,{'a','b','c','d'},ctx)
  end,
  ["COL-010 COL-008 STATE-006: gaps are uniform, non-compounding and preserve asymmetric ratio and state"] = function()
    local ctx = context()
    local state = Columns.initialState({ "one", "two", "three" }, ctx)
    state = Columns.reduce(state, { type = "ResizeRatio", ratio = .7 }, ctx)
    local before = Columns.initialState({ "one", "two", "three" }, ctx)
    before = Columns.reduce(before, { type = "ResizeRatio", ratio = .7 }, ctx)
    local area = { x = 100, y = 132, w = 1030, h = 800 }
    local zero = Columns.project(state, available("one", "two", "three"), area, ctx)
    assert(deepEqual(zero[1].frame, { x = 100, y = 132, w = 1030 * .7, h = 800 }))
    assert(deepEqual(zero[3].frame, { x = 100 + 1030 * .7, y = 132, w = 1030 * (1 - .7), h = 800 }))
    ctx.config.columnGap = 10
    local frames = Columns.project(state, available("one", "two", "three"), area, ctx)
    assert(deepEqual(frames[1].frame, { x = 110, y = 142, w = 700, h = 780 }))
    assert(deepEqual(frames[1].frame, frames[2].frame))
    local right = frames[3].frame
    equal(right.x - (frames[1].frame.x + frames[1].frame.w), 10)
    assert(math.abs(right.w - 300) < .000001)
    assert(math.abs(area.x + area.w - (right.x + right.w) - 10) < .000001)
    for _, members in ipairs({ available("one", "two"), available("three") }) do
      local single = Columns.project(state, members, area, ctx)
      assert(deepEqual(single[1].frame, { x = 110, y = 142, w = 1010, h = 780 }))
    end
    local single = Columns.initialState({ "only" }, ctx)
    assert(deepEqual(Columns.project(single, available("only"), area, ctx)[1].frame,
      { x = 110, y = 142, w = 1010, h = 780 }))
    assert(deepEqual(state, before) and ctx.config.columnGap == 10)
  end,
  ["COL-010: oversized gaps clamp uniformly without changing config or ratio"] = function()
    local ctx = context(); ctx.config.columnGap = 1000
    local state = Columns.initialState({ "one", "two" }, ctx)
    state = Columns.reduce(state, { type = "ResizeRatio", ratio = .75 }, ctx)
    local area = { x = 100, y = 132, w = 12, h = 10 }
    local frames = Columns.project(state, available("one", "two"), area, ctx)
    assert(deepEqual(frames[1].frame, { x = 104, y = 136, w = 0, h = 2 }))
    assert(deepEqual(frames[2].frame, { x = 108, y = 136, w = 0, h = 2 }))
    for _, intent in ipairs(frames) do
      local frame = intent.frame
      assert(frame.x >= area.x and frame.x + frame.w <= area.x + area.w)
      assert(frame.y >= area.y and frame.y + frame.h <= area.y + area.h)
      assert(frame.w >= 0 and frame.h >= 0)
    end
    local single = Columns.project(state, available("two"), { x = 100, y = 132, w = 20, h = 5 }, ctx)
    assert(deepEqual(single[1].frame, { x = 102.5, y = 134.5, w = 15, h = 0 }))
    equal(ctx.config.columnGap, 1000); equal(state.ratio, .75)
    equal(#Columns.project(state, {}, area, ctx), 0)
    for _, gap in ipairs({ -1, math.huge, -math.huge, 0/0, "10", false, {} }) do
      ctx.config.columnGap = gap
      assert(not pcall(Columns.project, state, available("one", "two"), area, ctx))
    end
  end,
  ["COL-002 COL-003 WIN-003: admission splits a multi-member sole stack once, then appends to active column"] = function()
    local state = { stacks = { { members = { "one", "two" }, selectedId = "two" } }, activeStack = 1, ratio = 0.5 }
    assertValid(state, { "one", "two" })
    state = Columns.reduce(state, { type = "Admit", memberId = "three" }, context())
    assert(deepEqual(state.stacks[1].members, { "one", "two" }))
    assert(deepEqual(state.stacks[2].members, { "three" }))
    equal(state.activeStack, 2)
    equal(state.stacks[2].selectedId, "three")
    assert(Columns.reduce(state, { type = "Admit", memberId = "three" }, context()) == state)

    state = Columns.reduce(state, { type = "Admit", memberId = "four" }, context())
    assert(deepEqual(state.stacks[2].members, { "three", "four" }))
    equal(state.stacks[2].selectedId, "four")
    assertValid(state, { "one", "two", "three", "four" })
  end,

  ["COL-004 WIN-004 STATE-006 ENV-004: column loss normalizes available survivors and restore retains the result"] = function()
    local state = Columns.initialState({ "one", "two", "three" }, context())
    local before = { stacks = {
      { members = { "one", "two" }, selectedId = "two" },
      { members = { "three" }, selectedId = "three" },
    }, activeStack = 2, ratio = 0.5 }
    local workArea = { x = 10, y = 20, w = 1000, h = 600 }
    local ctx = context({ availableMembers = available("one", "two") })
    local normalized = Columns.reduce(state, { type = "AvailabilityChanged", sourceGroup = 2, recoverSource = true }, ctx)
    assert(deepEqual(state, before))
    assert(deepEqual(normalized.stacks[1].members, { "one" }))
    assert(deepEqual(normalized.stacks[2].members, { "three", "two" }))
    equal(normalized.activeStack, 2)
    local split = Columns.project(normalized, ctx.availableMembers, workArea, ctx)
    equal(#split, 2)
    assert(deepEqual(split[1].frame, { x = 10, y = 20, w = 500, h = 600 }))
    assert(deepEqual(split[2].frame, { x = 510, y = 20, w = 500, h = 600 }))
    ctx.availableMembers = available("one", "two", "three")
    assert(Columns.reduce(normalized, { type = "AvailabilityChanged" }, ctx) == normalized)
    equal(#Columns.project(normalized, ctx.availableMembers, workArea, ctx), 3)
  end,

  ["COL-002 COL-004: right-only visible admission normalizes left and ignores unavailable occupancy"] = function()
    local ctx = context({ availableMembers = available("two", "three") })
    local state = Columns.initialState({ "one", "two" }, context())
    state = Columns.reduce(state, { type = "AvailabilityChanged" }, ctx)
    state = Columns.reduce(state, { type = "Admit", memberId = "three" }, ctx)
    assert(deepEqual(state.stacks[1].members, { "two" }))
    assert(deepEqual(state.stacks[2].members, { "one", "three" }))
    equal(state.activeStack, 2)
    assertValid(state, { "one", "two", "three" }, ctx)
  end,

  ["COL-005 WIN-004: removal splits available survivors, not the newest minimized member"] = function()
    local state = Columns.initialState({ "one", "two", "hidden", "three" }, context())
    local ctx = context({ availableMembers = available("one", "two") })
    state = Columns.reduce(state, { type = "Remove", memberId = "three" }, ctx)
    assert(deepEqual(state.stacks[1].members, { "one", "hidden" }))
    assert(deepEqual(state.stacks[2].members, { "two" }))
    assertValid(state, { "one", "two", "hidden" }, ctx)
  end,

  ["COL-005: permanent-empty removal re-splits two or more surviving windows"] = function()
    local ctx = context({ availableMembers = available("one", "two") })
    local state = Columns.initialState({ "one", "two", "three" }, context())
    state = Columns.reduce(state, { type = "Remove", memberId = "three" }, ctx)
    equal(#state.stacks, 2)
    assert(deepEqual(state.stacks[1].members, { "one" }))
    assert(deepEqual(state.stacks[2].members, { "two" }))
    assertValid(state, { "one", "two" })

    state = Columns.reduce(state, { type = "Remove", memberId = "two" }, context())
    equal(#state.stacks, 1)
    assert(deepEqual(state.stacks[1].members, { "one" }))
    equal(state.activeStack, 1)
  end,

  ["COL-005 FOCUS-004: removing sole focused column member keeps that physical column active after re-split"] = function()
    local state = Columns.initialState({ "one", "two", "three" }, context())
    equal(state.activeStack, 2)
    state = Columns.reduce(state, { type = "Remove", memberId = "three" }, context({ availableMembers = available("one", "two") }))
    equal(#state.stacks, 2)
    equal(state.activeStack, 2)
    equal(state.stacks[2].selectedId, "two")
    assert(deepEqual(state.stacks[1].members, { "one" }))
    assert(deepEqual(state.stacks[2].members, { "two" }))
  end,

  ["COL-006 WIN-002: ordinary move preserves source order and appends/focuses destination"] = function()
    local state = Columns.initialState({ "one", "two", "three" }, context())
    state = Columns.reduce(state, { type = "ManagedFocusObserved", memberId = "two" }, context())
    state = Columns.reduce(state, { type = "MoveFocusedToOther", memberId = "two" }, context())
    assert(deepEqual(state.stacks[1].members, { "one" }))
    assert(deepEqual(state.stacks[2].members, { "three", "two" }))
    equal(state.activeStack, 2)
    equal(state.stacks[2].selectedId, "two")
    assertValid(state, { "one", "two", "three" })

    local pending = Columns.initialState({ "one", "two", "three" }, context())
    pending = Columns.reduce(pending, { type = "MoveFocusedToOther", memberId = "one" }, context())
    assert(deepEqual(pending.stacks[1].members, { "two" }))
    assert(deepEqual(pending.stacks[2].members, { "three", "one" }))
  end,

  ["COL-006 COL-001: sole move prepends atomically in both directions and preserves selected peer and order"] = function()
    for _, members in ipairs({ { "A", "B", "C" }, { "A", "B", "D", "E", "C" } }) do
      for _, selected in ipairs({ "A", members[#members - 1] }) do
        for _, reverse in ipairs({ false, true }) do
          local ctx = context({ availableMembers = available(table.unpack(members)) })
          local state = Columns.initialState(members, ctx)
          state = Columns.reduce(state, { type = "ManagedFocusObserved", memberId = selected }, ctx)
          if reverse then state = Columns.reduce(state, { type = "SwapGroups" }, ctx) end
          local source, destination = reverse and 1 or 2, reverse and 2 or 1
          local before = state
          local expected, replacement = { "C" }
          for index = #members - 1, 1, -1 do
            if members[index] ~= selected then replacement = members[index]; break end
          end
          for index = 1, #members - 1 do
            if members[index] ~= replacement then expected[#expected + 1] = members[index] end
          end
          state = Columns.reduce(state, { type = "MoveFocusedToOther", memberId = "C" }, ctx)
          assert(deepEqual(state.stacks[destination], { members = expected, selectedId = "C" }))
          assert(deepEqual(state.stacks[source], { members = { replacement }, selectedId = replacement }))
          equal(state.activeStack, destination)
          equal(state.ratio, before.ratio)
          assert(deepEqual(before.stacks[source].members, { "C" }), "input must remain unchanged")
          assertValid(state, members, ctx)
        end
      end
    end
  end,

  ["COL-006 STATE-008: unavailable slots remain ordered and no replacement rejects unchanged"] = function()
    local ctx = context({ availableMembers = available("A", "B", "C") })
    local state = Columns.initialState({ "A", "B", "D", "E", "C" }, ctx)
    state = Columns.reduce(state, { type = "ManagedFocusObserved", memberId = "A" }, ctx)
    local moved = Columns.reduce(state, { type = "MoveFocusedToOther", memberId = "C" }, ctx)
    assert(deepEqual(moved.stacks[1].members, { "C", "A", "D", "E" }))
    assert(deepEqual(moved.stacks[2].members, { "B" }))
    for _, members in ipairs({ { "A", "C" }, { "A", "B", "C" }, { "C" } }) do
      ctx = context({ availableMembers = available("A", "C") })
      state = Columns.initialState(members, ctx)
      if #members > 1 then
        state = Columns.reduce(state, { type = "ManagedFocusObserved", memberId = "A" }, ctx)
      end
      equal(Columns.reduce(state, { type = "MoveFocusedToOther", memberId = "C" }, ctx), state)
    end
  end,

  ["COL-007: swap atomically exchanges ordered stacks and selections while active content follows the opposite physical side"] = function()
    local state = Columns.initialState({ "one", "two", "three" }, context())
    state = Columns.reduce(state, { type = "ManagedFocusObserved", memberId = "one" }, context())
    state = Columns.reduce(state, { type = "SwapGroups" }, context())
    assert(deepEqual(state.stacks[1], { members = { "three" }, selectedId = "three" }))
    assert(deepEqual(state.stacks[2], { members = { "one", "two" }, selectedId = "one" }))
    equal(state.activeStack, 2)
  end,

  ["COL-008: physical ratio is bounded, retained across unrelated reductions, and changes only through resize/reset or cold initialization"] = function()
    local initial = Columns.initialState({ "one", "two" }, context({ config = { minRatio = 0.25, maxRatio = 0.75, defaultRatio = 0.6 } }))
    equal(initial.ratio, 0.6)
    local state = Columns.reduce(initial, { type = "ResizeRatio", ratio = 0.7 }, context({ config = { minRatio = 0.25, maxRatio = 0.75, defaultRatio = 0.6 } }))
    equal(state.ratio, 0.7)
    state = Columns.reduce(state, { type = "ResizeRatioDelta", delta = -0.05 }, context({ config = { minRatio = 0.25, maxRatio = 0.75, defaultRatio = 0.6 } }))
    assert(math.abs(state.ratio - 0.65) < 0.000001)
    state = Columns.reduce(state, { type = "ManagedFocusObserved", memberId = "one" }, context({ config = { minRatio = 0.25, maxRatio = 0.75, defaultRatio = 0.6 } }))
    assert(math.abs(state.ratio - 0.65) < 0.000001)
    assert(Columns.reduce(state, { type = "ResizeRatio", ratio = 0.8 }, context({ config = { minRatio = 0.25, maxRatio = 0.75, defaultRatio = 0.6 } })) == state)
    state = Columns.reduce(state, { type = "ResetRatio" }, context({ config = { minRatio = 0.25, maxRatio = 0.75, defaultRatio = 0.6 } }))
    equal(state.ratio, 0.6)
  end,

  ["COL-009: cold bootstrap preserves supplied deterministic order and focuses the column containing focused managed member"] = function()
    local state = Columns.initialState({ "one", "two", "three" }, context({ focusedMemberId = "one" }))
    assert(deepEqual(state.stacks[1].members, { "one", "two" }))
    assert(deepEqual(state.stacks[2].members, { "three" }))
    equal(state.stacks[1].selectedId, "one")
    equal(state.activeStack, 1)

    state = Columns.initialState({ "one", "two", "three" }, context({ focusedMemberId = "unknown" }))
    equal(state.activeStack, 2)
    equal(state.stacks[2].selectedId, "three")
  end,

  ["COL-001 WIN-002 WIN-004: focus observations and group/member navigation change selection only with available destinations"] = function()
    local state = Columns.initialState({ "one", "two", "three" }, context())
    state = Columns.reduce(state, { type = "ManagedFocusObserved", memberId = "one" }, context())
    equal(state.activeStack, 1)
    assert(Columns.reduce(state, { type = "ManagedFocusObserved", memberId = "unknown" }, context()) == state)
    state = Columns.reduce(state, { type = "FocusNext" }, context({ availableMembers = available("one", "three") }))
    equal(state.stacks[1].selectedId, "one")
    assert(Columns.reduce(state, { type = "FocusRightGroup" }, context({ availableMembers = available("one") })) == state)
    state = Columns.reduce(state, { type = "FocusRightGroup" }, context({ availableMembers = available("one", "three") }))
    equal(state.activeStack, 2)
    equal(state.stacks[2].selectedId, "three")
    assert(Columns.reduce(state, { type = "FocusRightGroup" }, context({ availableMembers = available("one", "three") })) == state)
    state = Columns.reduce(state, { type = "FocusLeftGroup" }, context({ availableMembers = available("one", "three") }))
    equal(state.activeStack, 1)
    equal(state.stacks[1].selectedId, "one")
    state = Columns.reduce(state, { type = "FocusRightGroup" }, context({ availableMembers = available("one", "three") }))

    state = Columns.reduce(state, { type = "Admit", memberId = "four" }, context())
    state = Columns.reduce(state, { type = "ManagedFocusObserved", memberId = "three" }, context())
    state = Columns.reduce(state, { type = "FocusNext" }, context({ availableMembers = available("three", "four") }))
    equal(state.stacks[2].selectedId, "four")
    state = Columns.reduce(state, { type = "FocusPrevious" }, context({ availableMembers = available("three", "four") }))
    equal(state.stacks[2].selectedId, "three")
    local status = Columns.status(state, available("three", "four"))
    equal(status.position, 1)
    equal(status.count, 2)
    equal(status.groupPosition, 2)
    equal(status.groupCount, 2)
  end,

  ["COL-001 STATE-006: empty columns state is valid and every structural or focus command is a safe no-op"] = function()
    local state = Columns.initialState({}, context())
    assertValid(state, {})
    for _, event in ipairs({
      { type = "FocusNext" },
      { type = "FocusPrevious" },
      { type = "FocusRightGroup" },
      { type = "FocusLeftGroup" },
      { type = "MoveFocusedToOther" },
      { type = "SwapGroups" },
    }) do
      assert(Columns.reduce(state, event, context()) == state)
    end
    equal(#Columns.project(state, available(), { x = 1, y = 2, w = 300, h = 400 }, context()), 0)
    assert(deepEqual(Columns.status(state, available()), {
      position = nil, count = 0, groupPosition = nil, groupCount = 0,
    }))
  end,

  ["COL-005 FOCUS-004: removing a selected middle member preserves order and selects the last source survivor"] = function()
    local state = Columns.initialState({ "one", "two", "three", "four" }, context())
    state = Columns.reduce(state, { type = "ManagedFocusObserved", memberId = "two" }, context())
    state = Columns.reduce(state, { type = "Remove", memberId = "two" }, context())
    assert(deepEqual(state.stacks[1].members, { "one", "three" }))
    equal(state.stacks[1].selectedId, "three")
    equal(state.activeStack, 1)
    assertValid(state, { "one", "three", "four" })
  end,

  ["COL-008 STATE-006: ratio remains physical across focus and swap, and available peers share their column frame without mutation"] = function()
    local ratioContext = context({ config = { minRatio = 0.25, maxRatio = 0.75, defaultRatio = 0.6 } })
    local state = Columns.initialState({ "one", "two", "three" }, ratioContext)
    state = Columns.reduce(state, { type = "ResizeRatio", ratio = 0.7 }, ratioContext)
    state = Columns.reduce(state, { type = "ManagedFocusObserved", memberId = "one" }, ratioContext)
    local workArea = { x = 10, y = 20, w = 1000, h = 600 }
    local before = { stacks = {
      { members = { "one", "two" }, selectedId = "one" },
      { members = { "three" }, selectedId = "three" },
    }, activeStack = 1, ratio = 0.7 }
    local intents = Columns.project(state, available("one", "two", "three"), workArea, ratioContext)
    assert(deepEqual(intents[1].frame, { x = 10, y = 20, w = 700, h = 600 }))
    assert(deepEqual(intents[2].frame, intents[1].frame))
    assert(deepEqual(intents[3].frame, { x = 10 + workArea.w * 0.7, y = 20, w = workArea.w * (1 - 0.7), h = 600 }))
    assert(deepEqual(state, before))

    state = Columns.reduce(state, { type = "SwapGroups" }, ratioContext)
    equal(state.ratio, 0.7)
    equal(state.activeStack, 2)
    intents = Columns.project(state, available("one", "two", "three"), workArea, ratioContext)
    equal(intents[1].windowId, "three")
    assert(deepEqual(intents[1].frame, { x = 10, y = 20, w = 700, h = 600 }))
    assert(deepEqual(intents[2].frame, { x = 10 + workArea.w * 0.7, y = 20, w = workArea.w * (1 - 0.7), h = 600 }))
    assert(deepEqual(intents[3].frame, intents[2].frame))
    equal(state.ratio, 0.7)
  end,

  ["LAY-003 COL-003: synchronize retains columns and ratio, removes absent IDs, appends missing by active-column admission, and aligns focus"] = function()
    local state = Columns.initialState({ "one", "two", "three" }, context())
    state = Columns.reduce(state, { type = "ManagedFocusObserved", memberId = "two" }, context())
    state = Columns.reduce(state, { type = "ResizeRatio", ratio = 0.7 }, context())
    state = Columns.reduce(state, { type = "Synchronize", memberIds = { "one", "three", "four" } }, context({ focusedMemberId = "four" }))
    assert(deepEqual(state.stacks[1].members, { "one", "four" }))
    assert(deepEqual(state.stacks[2].members, { "three" }))
    equal(state.activeStack, 1)
    equal(state.stacks[1].selectedId, "four")
    equal(state.ratio, 0.7)
    assert(Columns.reduce(state, { type = "Synchronize", memberIds = { "one", "three", "four" } }, context({ focusedMemberId = "four" })) == state)
    assertValid(state, { "one", "three", "four" })
  end,

  ["COL-001 STATE-003: validation rejects empty/extra stacks, duplicates, member disagreement, bad selections/active/ratio, malformed arrays, and non-plain state"] = function()
    local valid = Columns.initialState({ "one", "two" }, context())
    local cases = {
      { stacks = {}, activeStack = nil, ratio = 0.5 },
      { stacks = { { members = {}, selectedId = nil } }, activeStack = 1, ratio = 0.5 },
      { stacks = { { members = { "one" }, selectedId = "one" }, { members = { "two" }, selectedId = "two" }, { members = { "three" }, selectedId = "three" } }, activeStack = 1, ratio = 0.5 },
      { stacks = { { members = { "one" }, selectedId = "one" }, { members = { "one" }, selectedId = "one" } }, activeStack = 1, ratio = 0.5 },
      { stacks = { { members = { "one" }, selectedId = "unknown" } }, activeStack = 1, ratio = 0.5 },
      { stacks = { { members = { "one" }, selectedId = "one" } }, activeStack = 2, ratio = 0.5 },
      { stacks = { { members = { "one" }, selectedId = "one" } }, activeStack = 1, ratio = 0.9 },
      { stacks = { [1] = { members = { "one" }, selectedId = "one" }, [3] = { members = { "two" }, selectedId = "two" } }, activeStack = 1, ratio = 0.5 },
      setmetatable({ stacks = { { members = { "one" }, selectedId = "one" } }, activeStack = 1, ratio = 0.5 }, {}),
      valid,
    }
    local members = {
      { "one" }, { "one" }, { "one", "two", "three" }, { "one" }, { "one" }, { "one" }, { "one" }, { "one", "two" }, { "one" }, { "one", "three" },
    }
    for index, state in ipairs(cases) do
      local ok = Columns.validate(state, members[index], context())
      assert(not ok)
    end
  end,
}
