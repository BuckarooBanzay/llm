-- mtt tests of the undo stack with several chats (run with mtt_enable = true, mtt_filter = llm)
local NAME = "llm_spec_undo"
local ORIGIN = {x = 300, y = 10, z = -300}
mtt.emerge_area(vector.offset(ORIGIN, -5, -5, -5), vector.offset(ORIGIN, 20, 10, 20))

local function at(dx, dy, dz) return vector.offset(ORIGIN, dx, dy, dz) end
local function name_at(dx, dy, dz) return core.get_node(at(dx, dy, dz)).name end

local function setup()
	local manip = core.get_voxel_manip()
	local e1, e2 = manip:read_from_map(at(-5, -5, -5), at(20, 10, 20))
	local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
	local data = manip:get_data()
	local stone, air = core.get_content_id("default:stone"), core.CONTENT_AIR
	for i in area:iterp(at(-5, -5, -5), at(20, 10, 20)) do
		data[i] = area:position(i).y < ORIGIN.y and stone or air
	end
	manip:set_data(data)
	manip:write_to_map()
	llm.undo.undo(NAME, math.huge) -- empty stack (also reverts the steps of earlier tests)
	setup = function() end
end

-- runs fn as a tool of chat session s
local function as(s, fn)
	local prev = llm.tool_ctx
	llm.tool_ctx = {session = s}
	local ok, err = pcall(fn)
	llm.tool_ctx = prev
	assert(ok, err)
end

-- a row of nodes along +x (one undo step of chat s)
local function row(s, name, x1, x2, z)
	as(s, function()
		llm.vm.write(NAME, at(x1, 0, z), at(x2, 0, z), function() return name, 0 end)
	end)
end

local function undo_in(s, steps)
	return llm.tools.undo.func(NAME, {steps = steps or 1}, {session = s})
end

mtt.register("undo: a chat reverts only its own steps", function(callback)
	setup()
	local a, b = {uid = "spec_undo_a"}, {uid = "spec_undo_b"}
	row(a, "default:wood", 0, 2, 0)
	row(b, "default:brick", 0, 2, 1)
	-- the newest step belongs to b: a must still revert its own
	local res = undo_in(a)
	assert(type(res) == "table" and #res.reverted == 1, dump(res))
	assert(name_at(0, 0, 0) == "air" and name_at(2, 0, 0) == "air", name_at(0, 0, 0))
	assert(name_at(0, 0, 1) == "default:brick")
	assert(undo_in(a) == "nothing to undo")
	undo_in(b)
	assert(name_at(1, 0, 1) == "air")
	callback()
end)

mtt.register("undo: nodes a later step of another chat changed are kept and handed on", function(callback)
	setup()
	local a, b = {uid = "spec_undo_a"}, {uid = "spec_undo_b"}
	row(a, "default:wood", 0, 2, 2)
	row(b, "default:brick", 1, 1, 2)
	local res = undo_in(a)
	assert(res.kept_later_changes == 1, dump(res))
	assert(name_at(0, 0, 2) == "air" and name_at(2, 0, 2) == "air")
	assert(name_at(1, 0, 2) == "default:brick", name_at(1, 0, 2))
	-- b's undo now goes back to the state before a's step
	undo_in(b)
	assert(name_at(1, 0, 2) == "air", name_at(1, 0, 2))
	callback()
end)

mtt.register("undo: a box snapshot only covers the nodes that changed", function(callback)
	setup()
	local a, b = {uid = "spec_undo_a"}, {uid = "spec_undo_b"}
	-- b writes a 5 node box, a changes one node of it, b changes it again
	row(b, "air", 0, 4, 3) -- only air: nothing changes, no step
	assert(llm.undo.count_session(NAME, b.uid) == 0)
	row(a, "default:wood", 2, 2, 3)
	row(b, "default:brick", 0, 4, 3)
	-- reverting a's step leaves b's brick, b's revert restores the air from before a's step
	local res = undo_in(a)
	assert(res.kept_later_changes == 1, dump(res))
	assert(name_at(2, 0, 3) == "default:brick")
	undo_in(b)
	for x = 0, 4 do assert(name_at(x, 0, 3) == "air", x .. ": " .. name_at(x, 0, 3)) end
	callback()
end)

mtt.register("undo: a node written twice in one step goes back to its first state", function(callback)
	setup()
	local a = {uid = "spec_undo_a"}
	as(a, function()
		local entry = llm.undo.begin(NAME, "twice")
		llm.vm.write(NAME, at(0, 0, 4), at(0, 0, 4), function() return "default:wood", 0 end, {undo = entry})
		llm.vm.set_list(NAME, {{pos = at(0, 0, 4), name = "default:brick"}}, {undo = entry})
		llm.vm.write(NAME, at(0, 0, 4), at(1, 0, 4), function() return "default:dirt", 0 end, {undo = entry})
		llm.undo.commit(entry)
		assert(entry.size == 2, entry.size)
	end)
	undo_in(a)
	assert(name_at(0, 0, 4) == "air" and name_at(1, 0, 4) == "air", name_at(0, 0, 4))

	-- written and removed again in one step: no change, no step
	as(a, function()
		local entry = llm.undo.begin(NAME, "noop")
		llm.vm.write(NAME, at(0, 0, 4), at(0, 0, 4), function() return "default:wood", 0 end, {undo = entry})
		llm.vm.write(NAME, at(0, 0, 4), at(0, 0, 4), function() return "air", 0 end, {undo = entry})
		llm.undo.commit(entry)
	end)
	assert(llm.undo.count_session(NAME, a.uid) == 0)
	callback()
end)

mtt.register("undo: a top-level chat reverts its finished subtasks, not running ones", function(callback)
	setup()
	local by_uid = llm.session.by_uid
	local running = {uid = "spec_undo_running", task = {}, busy = true}
	local finished = {uid = "spec_undo_finished", task = {}}
	local parent = {uid = "spec_undo_parent", subtasks = {{id = 1, uid = finished.uid}, {id = 2, uid = running.uid}}}
	llm.session.by_uid = function(_, uid)
		return (uid == running.uid and running) or (uid == finished.uid and finished) or nil
	end
	local ok, err = pcall(function()
		row(finished, "default:wood", 0, 0, 5)
		llm.undo.merge_session(NAME, finished.uid, "subtask 1")
		row(running, "default:wood", 1, 1, 5)
		-- a subtask reverts only its own steps
		assert(undo_in(running, 5).reverted[1] == "change")
		assert(name_at(1, 0, 5) == "air" and name_at(0, 0, 5) == "default:wood")
		row(running, "default:wood", 1, 1, 5)
		local res = undo_in(parent, 5)
		assert(#res.reverted == 1 and res.reverted[1] == "subtask 1", dump(res))
		assert(name_at(0, 0, 5) == "air" and name_at(1, 0, 5) == "default:wood")
		llm.undo.undo_session(NAME, running.uid)
		assert(name_at(1, 0, 5) == "air")
	end)
	llm.session.by_uid = by_uid
	assert(ok, err)
	callback()
end)

mtt.register("undo: without a chat session the newest step of any chat is reverted", function(callback)
	setup()
	local a, b = {uid = "spec_undo_a"}, {uid = "spec_undo_b"}
	row(a, "default:wood", 0, 0, 6)
	row(b, "default:wood", 1, 1, 6)
	llm.undo.undo(NAME, 1)
	assert(name_at(1, 0, 6) == "air" and name_at(0, 0, 6) == "default:wood")
	llm.undo.undo(NAME, 1)
	assert(name_at(0, 0, 6) == "air")
	callback()
end)
