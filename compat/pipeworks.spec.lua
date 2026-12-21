-- mtt tests of the pipeworks integration (run with mtt_enable = true, mtt_filter = llm)
local NAME = "llm_spec_pipes"
local ORIGIN = {x = -200, y = 10, z = 200}
mtt.emerge_area(vector.offset(ORIGIN, -10, -5, -10), vector.offset(ORIGIN, 40, 10, 40))

local function at(dx, dy, dz) return vector.offset(ORIGIN, dx, dy, dz) end
local function name_at(dx, dy, dz) return core.get_node(at(dx, dy, dz)).name end
local function adjlist(dx, dy, dz)
	return core.deserialize(core.get_meta(at(dx, dy, dz)):get_string("adjlist")) or {}
end

local function setup()
	local auth = core.get_auth_handler()
	if not auth.get_auth(NAME) then auth.create_auth(NAME, "") end
	core.set_player_privs(NAME, {llm = true, interact = true})
	local manip = core.get_voxel_manip()
	local e1, e2 = manip:read_from_map(at(-10, -5, -10), at(40, 10, 40))
	local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
	local data = manip:get_data()
	local stone, air = core.get_content_id("default:stone"), core.CONTENT_AIR
	for i in area:iterp(at(-10, -5, -10), at(40, 10, 40)) do
		data[i] = area:position(i).y < ORIGIN.y and stone or air
	end
	manip:set_data(data)
	manip:write_to_map()
end

-- a row of nodes along +x through the VoxelManip writer
local function vm_row(name, x1, x2, z)
	return llm.vm.write(NAME, at(x1, 0, z), at(x2, 0, z), function() return name, 0 end)
end

mtt.register("pipeworks: tubes written with the VoxelManip connect, also after removal and undo", function(callback)
	setup()
	vm_row("pipeworks:tube_1", 0, 4, 0)
	-- ends connect on one side, the middle on two
	assert(name_at(0, 0, 0) == "pipeworks:tube_2" and #adjlist(0, 0, 0) == 1, name_at(0, 0, 0))
	for x = 1, 3 do
		assert(name_at(x, 0, 0) == "pipeworks:tube_3" and #adjlist(x, 0, 0) == 2, name_at(x, 0, 0))
	end
	-- cut the line: the neighbours become ends
	vm_row("air", 2, 2, 0)
	assert(#adjlist(1, 0, 0) == 1 and #adjlist(3, 0, 0) == 1)
	llm.undo.undo(NAME, 1)
	assert(name_at(2, 0, 0) == "pipeworks:tube_3")
	assert(#adjlist(1, 0, 0) == 2 and #adjlist(3, 0, 0) == 2)
	callback()
end)

mtt.register("pipeworks: set_nodes tubes connect to a chest", function(callback)
	llm.tools.set_node.func(NAME, {pos = at(0, 0, 2), name = "default:chest", facing = "west"})
	llm.tools.set_nodes.func(NAME, {nodes = {
		{x = ORIGIN.x + 1, y = ORIGIN.y, z = ORIGIN.z + 2, name = "pipeworks:tube_1"},
		{x = ORIGIN.x + 2, y = ORIGIN.y, z = ORIGIN.z + 2, name = "pipeworks:tube_1"},
	}})
	local adj = adjlist(1, 0, 2)
	assert(#adj == 2, dump(adj))
	callback()
end)

mtt.register("pipeworks: pipes written with the VoxelManip connect", function(callback)
	vm_row("pipeworks:pipe_1_empty", 0, 4, 4)
	assert(name_at(0, 0, 4) == "pipeworks:pipe_2_empty" and name_at(4, 0, 4) == "pipeworks:pipe_2_empty")
	for x = 1, 3 do assert(name_at(x, 0, 4) == "pipeworks:pipe_3_empty", name_at(x, 0, 4)) end
	callback()
end)

mtt.register("pipeworks: build_script runs on_construct of the connected sorting tube", function(callback)
	local res = llm.tools.build_script.func(NAME, {origin = at(0, 0, 6), code = [[
		for x = 0, 2 do set(x, 0, 0, x == 1 and "pipeworks:mese_tube_000000" or "pipeworks:tube_1") end
	]]})
	assert(res.changed == 3, dump(res))
	local name = name_at(1, 0, 6)
	assert(name:find("^pipeworks:mese_tube_") and name ~= "pipeworks:mese_tube_000000", name)
	local inv = core.get_meta(at(1, 0, 6)):get_inventory()
	assert(inv:get_size("line1") == 6, "sorting tube has no inventory")
	callback()
end)

mtt.register("pipeworks: filter injectors and node breakers go through place_item", function(callback)
	mtt.join_player(NAME)
	core.set_player_privs(NAME, {llm = true, interact = true})
	core.get_player_by_name(NAME):set_pos(at(10, 0, 10))
	-- the direction items move for each facing (the facing is the flow turned 90 degrees clockwise)
	local flow = {north = "west", east = "north", south = "east", west = "south"}
	for i, facing in ipairs({"north", "east", "south", "west"}) do
		local pos = at(10 + i * 3, 0, 20)
		local r = llm.tools.set_node.func(NAME, {pos = pos, name = "pipeworks:filter", facing = facing})
		assert(not r.error, dump(r))
		local n = core.get_node(pos)
		assert(n.name == "pipeworks:filter")
		local right = pipeworks.facedir_to_right_dir(n.param2)
		assert(vector.equals(right, llm.rotation.DIRS[flow[facing]]), facing .. ": " .. core.pos_to_string(right))
		assert(core.get_meta(pos):get_string("owner") == NAME)

		pos = at(10 + i * 3, 0, 25)
		r = llm.tools.set_node.func(NAME, {pos = pos, name = "pipeworks:nodebreaker_off", facing = facing})
		assert(not r.error, dump(r))
		-- it works on the node at pos - facedir_to_dir: the facing side
		local works_on = vector.subtract(pos, core.facedir_to_dir(core.get_node(pos).param2))
		assert(vector.equals(works_on, vector.add(pos, llm.rotation.DIRS[facing])), facing)
	end
	-- a one-way tube written directly with the same facing points the same way as the filter
	local pos = at(13, 0, 30)
	llm.tools.set_node.func(NAME, {pos = pos, name = "pipeworks:one_way_tube", facing = "south"})
	local right = pipeworks.facedir_to_right_dir(core.get_node(pos).param2)
	assert(vector.equals(right, llm.rotation.DIRS.east), core.pos_to_string(right))
	-- build_script set() refuses them with a hint to place()
	local res = llm.tools.build_script.func(NAME, {code = "set(0, 0, 0, 'pipeworks:filter')"})
	assert(res.error and res.error:find("sets itself up") and res.error:find("place%("), dump(res))
	mtt.leave_player(NAME)
	callback()
end)

mtt.register("pipeworks: the skill loads and matches", function(callback)
	assert(llm.skills.pipeworks, "skill not loaded")
	assert(table.indexof(llm.match_skills(NAME, "build a sorting machine with tubes"), "pipeworks") > 0)
	callback()
end)

mtt.register("configure_device: pipeworks devices", function(callback)
	mtt.join_player(NAME)
	core.set_player_privs(NAME, {llm = true, interact = true})
	local configure = function(args) return llm.tools.configure_device.func(NAME, args) end

	-- sorting tube: describe, fill the east row, switch the south row off
	local tube = at(20, 0, 0)
	llm.tools.set_node.func(NAME, {pos = tube, name = "pipeworks:mese_tube_000000"})
	local d = configure({pos = tube})
	assert(d.lists and d.lists.line5 and d.lists.line5.size == 6, dump(d))
	d = configure({pos = tube, lists = {line5 = {"default:cobble", "default:dirt"}},
		fields = {["fs_helpers_cycling:0:l2s"] = ""}})
	assert(not d.errors, dump(d.errors))
	local inv = core.get_meta(tube):get_inventory()
	assert(inv:get_stack("line5", 1):get_name() == "default:cobble" and inv:get_stack("line5", 2):get_name() == "default:dirt")
	assert(core.get_meta(tube):get_int("l2s") == 0 and core.get_meta(tube):get_int("l1s") == 1)
	-- clearing
	configure({pos = tube, lists = {line5 = {"default:dirt"}}})
	assert(inv:get_stack("line5", 1):get_name() == "default:dirt" and inv:get_stack("line5", 2):is_empty())

	-- filter injector: filter list with a count, exact match on
	local filter = at(20, 0, 2)
	llm.tools.set_node.func(NAME, {pos = filter, name = "pipeworks:filter", facing = "south"})
	d = configure({pos = filter, lists = {main = {"default:cobble 5"}}, fields = {["fs_helpers_cycling:1:exmatch_mode"] = ""}})
	assert(not d.errors, dump(d.errors))
	assert(core.get_meta(filter):get_inventory():get_stack("main", 1):to_string() == "default:cobble 5")
	assert(core.get_meta(filter):get_int("exmatch_mode") == 1)

	-- autocrafter: recipe, then switch it on with the button the description lists
	local crafter = at(20, 0, 4)
	llm.tools.set_node.func(NAME, {pos = crafter, name = "pipeworks:autocrafter"})
	d = configure({pos = crafter, lists = {recipe = {"default:tree"}}})
	assert(not d.errors, dump(d.errors))
	assert(core.get_meta(crafter):get_inventory():get_stack("output", 1):get_name() == "default:wood", dump(d))
	local on
	for _, b in ipairs(d.buttons or {}) do
		if b.name == "off" then on = b.name end
	end
	assert(on, dump(d.buttons))
	configure({pos = crafter, fields = {[on] = ""}})
	assert(core.get_meta(crafter):get_int("enabled") == 1)

	-- teleport tube: a channel set through its text field
	local tp = at(20, 0, 6)
	llm.tools.set_node.func(NAME, {pos = tp, name = "pipeworks:teleport_tube_1"})
	configure({pos = tp, fields = {channel = "llmspec"}})
	assert(core.get_meta(tp):get_string("channel") == "llmspec")

	-- a chest holds real items: refused, nothing created
	local chest = at(20, 0, 8)
	llm.tools.set_node.func(NAME, {pos = chest, name = "default:chest"})
	d = configure({pos = chest, lists = {main = {"default:diamond 99"}}})
	assert(d.errors and d.errors[1]:find("real items"), dump(d))
	assert(core.get_meta(chest):get_inventory():is_empty("main"))
	mtt.leave_player(NAME)
	callback()
end)
