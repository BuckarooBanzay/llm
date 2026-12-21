-- mtt tests of the advtrains integration (run with mtt_enable = true, mtt_filter = llm)
local route = llm.track_route
local D = route.D
local NAME = "llm_spec_tracks"

-- every node is a valid piece and the next node lies in its out direction
local function assert_valid(nodes, label)
	for i, nd in ipairs(nodes) do
		assert(route.valid_piece(nd.inn, nd.out), ("%s: node %d (%d,%d) in %d out %d is no piece"):format(
			label, i, nd.x, nd.z, nd.inn, nd.out))
		local nx = nodes[i + 1]
		if nx then
			assert(nx.x == nd.x + D[nd.out][1] and nx.z == nd.z + D[nd.out][2],
				("%s: node %d does not follow node %d"):format(label, i + 1, i))
			assert(nx.inn == (nd.out + 8) % 16, ("%s: node %d does not connect back"):format(label, i + 1))
		end
	end
end

mtt.register("lay_track route: straight line", function(callback)
	local nodes = assert(route.plan({from = {x = 0, z = 0}, to = {x = 0, z = 10}}))
	assert(#nodes == 11)
	for _, nd in ipairs(nodes) do assert(nd.inn == 8 and nd.out == 0) end
	callback()
end)

mtt.register("lay_track route: every target around the start", function(callback)
	for dx = -14, 14 do
		for dz = -14, 14 do
			if dx ~= 0 or dz ~= 0 then
				local label = ("to (%d,%d)"):format(dx, dz)
				local nodes, err = route.plan({from = {x = 0, z = 0}, to = {x = dx, z = dz}})
				assert(nodes, label .. ": " .. tostring(err))
				assert_valid(nodes, label)
				local last = nodes[#nodes]
				assert(last.x == dx and last.z == dz, label .. ": does not end at the target")
			end
		end
	end
	callback()
end)

mtt.register("lay_track route: fixed headings, via points, knight start", function(callback)
	-- north then east: a 90 degree turn of two 45 degree turns
	local nodes = assert(route.plan({from = {x = 0, z = 0}, to = {x = 20, z = 20}, start_heading = 0, end_out = 4}))
	assert_valid(nodes, "90 degrees")
	assert(nodes[1].inn == 8 and nodes[#nodes].out == 4)
	-- through a via point
	nodes = assert(route.plan({from = {x = 0, z = 0}, to = {x = 0, z = 30}, via = {{x = 10, z = 15}}}))
	assert_valid(nodes, "via")
	local passed = false
	for _, nd in ipairs(nodes) do passed = passed or (nd.x == 10 and nd.z == 15) end
	assert(passed, "via point not passed")
	-- continuing a switch branch (an existing track whose end points in a knight direction)
	nodes = assert(route.plan({from = {x = 0, z = 0}, to = {x = 10, z = -10}, start_in = (7 + 8) % 16}))
	assert_valid(nodes, "knight start")
	assert(nodes[1].inn == 15)
	-- blocked positions are avoided
	nodes = assert(route.plan({from = {x = 0, z = 0}, to = {x = 0, z = 20}, start_heading = 0,
		blocked = function(x, z) return x == 0 and z == 10 end}))
	assert_valid(nodes, "blocked")
	for _, nd in ipairs(nodes) do assert(not (nd.x == 0 and nd.z == 10), "blocked position used") end
	callback()
end)

mtt.register("lay_track route: ramps", function(callback)
	local nodes = assert(route.plan({from = {x = 0, z = 0}, to = {x = 0, z = 20}}))
	assert(route.heights(nodes, 2, 3))
	assert(nodes[1].y == 0 and nodes[#nodes].y == 2)
	nodes = assert(route.plan({from = {x = 0, z = 0}, to = {x = 0, z = 20}}))
	assert(route.heights(nodes, -3, 3))
	assert(nodes[#nodes].y == -3)
	nodes = assert(route.plan({from = {x = 0, z = 0}, to = {x = 0, z = 5}}))
	assert(not route.heights(nodes, 3, 3), "too short for 3 ramps")
	callback()
end)

---------------------------------------------------------------------------------------------------
-- in the world

local ORIGIN = {x = 200, y = 10, z = 200}
mtt.emerge_area(vector.offset(ORIGIN, -40, -5, -40), vector.offset(ORIGIN, 120, 20, 120))

local function at(dx, dy, dz) return vector.offset(ORIGIN, dx, dy, dz) end

local function setup()
	local auth = core.get_auth_handler()
	if not auth.get_auth(NAME) then auth.create_auth(NAME, "") end
	core.set_player_privs(NAME, {llm = true, track_builder = true})
	local manip = core.get_voxel_manip()
	local e1, e2 = manip:read_from_map(at(-40, -5, -40), at(120, 20, 120))
	local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
	local data = manip:get_data()
	local stone, air = core.get_content_id("default:stone"), core.CONTENT_AIR
	for i in area:iterp(at(-40, -5, -40), at(120, 20, 120)) do
		data[i] = area:position(i).y < ORIGIN.y and stone or air
	end
	manip:set_data(data)
	manip:write_to_map()
end

local function lay(args)
	return llm.tools.lay_track.func(NAME, args)
end

-- test wagons (registered only while testing)
advtrains.register_wagon("llm:spec_loco", {
	mesh = "advtrains_subway_wagon.b3d", textures = {"advtrains_wagon_placeholder.png"},
	drives_on = {default = true}, max_speed = 10, wagon_span = 2, is_locomotive = true,
	seats = {{name = "1", attach_offset = {x = 0, y = 0, z = 0}, view_offset = {x = 0, y = 0, z = 0}, group = "dstand"}},
	seat_groups = {dstand = {name = "Driver Stand", driving_ctrl_access = true}},
	assign_to_seat_group = {"dstand"},
}, "Spec locomotive", "advtrains_wagon_placeholder.png", true)
advtrains.register_wagon("llm:spec_wagon", {
	mesh = "advtrains_subway_wagon.b3d", textures = {"advtrains_wagon_placeholder.png"},
	drives_on = {default = true}, max_speed = 10, wagon_span = 2.5, has_inventory = true,
}, "Spec freight wagon", "advtrains_wagon_placeholder.png", true)

local function in_ndb(pos)
	return advtrains.ndb.get_node_raw(pos) ~= nil
end

mtt.register("lay_track: a connected line with a turn", function(callback)
	setup()
	local res = lay({from = at(0, 0, 0), to = at(20, 0, 25), start_heading = "north", bed = "default:gravel"})
	assert(res.nodes > 20 and #res.open_ends == 2, dump(res))
	assert(in_ndb(at(0, 0, 0)) and in_ndb(at(20, 0, 25)))
	assert(core.get_node(at(0, -1, 0)).name == "default:gravel")
	-- dry run places nothing
	res = lay({from = at(40, 0, 0), to = at(40, 0, 10), dry_run = true})
	assert(res.dry_run and res.nodes == 11)
	assert(core.get_node(at(40, 0, 5)).name == "air")
	callback()
end)

mtt.register("lay_track: joining two existing track ends", function(callback)
	local a = lay({from = at(60, 0, 0), to = at(60, 0, 10), start_heading = "north"})
	local b = lay({from = at(80, 0, 30), to = at(90, 0, 30), start_heading = "east"})
	assert(#a.open_ends == 2 and #b.open_ends == 2)
	-- from the end of a to the start of b (given as the track ends themselves)
	local res = lay({from = at(60, 0, 10), to = at(80, 0, 30)})
	assert(res.continues_track_at and res.joins_track_at, dump(res))
	assert(#res.open_ends == 0, dump(res.open_ends))
	callback()
end)

mtt.register("lay_track: height difference with ramps", function(callback)
	local res = lay({from = at(0, 0, 40), to = at(0, 2, 70), clearance = 3})
	assert(res.ramps == 2, dump(res))
	assert(#res.open_ends == 2, dump(res.open_ends))
	res = lay({from = at(10, 2, 40), to = at(10, 0, 60), slope = "steep"})
	assert(res.ramps == 2 and #res.open_ends == 2, dump(res))
	callback()
end)

mtt.register("lay_track: clearance cuts the 3x3 profile through a hill", function(callback)
	-- a stone hill over the line and a platform edge beside it (advtrains registers its platforms only when
	-- default loaded first)
	local platform
	for name, def in pairs(core.registered_nodes) do
		if (def.groups.platform or 0) > 0 then platform = name break end
	end
	local nodes = {}
	for dx = -33, -27 do
		for dy = 0, 5 do
			for dz = 0, 10 do nodes[#nodes + 1] = {pos = at(dx, dy, dz), name = "default:stone"} end
		end
	end
	if platform then nodes[#nodes + 1] = {pos = at(-31, 0, 5), name = platform, param2 = 1} end
	llm.vm.set_list(NAME, nodes)
	local res = lay({from = at(-30, 0, -2), to = at(-30, 0, 12)})
	assert(#res.open_ends == 2, dump(res))
	for dz = 0, 10 do
		for dx = -1, 1 do
			for dy = 0, 3 do
				local p = at(-30 + dx, dy, dz)
				local name = core.get_node(p).name
				if dx == 0 and dy == 0 then
					assert(name:find("^advtrains:dtrack"), core.pos_to_string(p) .. " " .. name)
				elseif platform and dx == -1 and dy == 0 and dz == 5 then
					assert(name == platform, "platform removed: " .. name)
				else
					assert(name == "air", ("%s not cleared: %s"):format(core.pos_to_string(p), name))
				end
			end
		end
		-- outside the profile the hill stays
		assert(core.get_node(at(-32, 1, dz)).name == "default:stone")
		assert(core.get_node(at(-30, 4, dz)).name == "default:stone")
	end
	-- clearance = 0 leaves everything
	llm.undo.undo(NAME, 1)
	lay({from = at(-30, 0, -2), to = at(-30, 0, 12), clearance = 0})
	assert(core.get_node(at(-29, 0, 5)).name == "default:stone")
	callback()
end)

mtt.register("platform edges face the track on every side", function(callback)
	-- platform_high is a half-depth box on one side: it needs facing, not along
	local want = {south = 0, west = 1, north = 2, east = 3}
	for name, def in pairs(core.registered_nodes) do
		if (def.groups.platform or 0) > 0 and def.paramtype2 == "facedir" then
			assert(not llm.rotation.thin_axis(name), name .. " is treated as thin")
			for facing, p2 in pairs(want) do
				local got = llm.rotation.param2(name, {facing = facing})
				assert(got == p2, ("%s facing %s: param2 %d, want %d"):format(name, facing, got, p2))
				assert(llm.rotation.label(name, p2) == "facing=" .. facing, llm.rotation.label(name, p2))
			end
		end
	end
	callback()
end)

mtt.register("lay_track: branch from a switch", function(callback)
	local nodes = {}
	for dz = 0, 10 do
		nodes[#nodes + 1] = {pos = at(30, 0, 80 + dz),
			name = dz == 5 and "advtrains:dtrack_swrst" or "advtrains:dtrack_st", param2 = dz == 5 and 2 or 0}
	end
	llm.vm.set_list(NAME, nodes)
	-- swrst param2=2 branches toward +x/+z: first branch node at (x+1, z+2)
	local res = lay({from = at(31, 0, 87), to = at(45, 0, 100)})
	assert(res.continues_track_at, dump(res))
	assert(#res.open_ends == 1, dump(res.open_ends))
	-- the switch itself as from: the line starts at its free branch end
	llm.undo.undo(NAME, 1)
	res = lay({from = at(30, 0, 85), to = at(45, 0, 100)})
	assert(res.continues_track_at and vector.equals(res.from, at(31, 0, 87)), dump(res))
	assert(#res.open_ends == 1, dump(res.open_ends))
	callback()
end)

mtt.register("lay_track: undo removes it from the track database", function(callback)
	local res = lay({from = at(50, 0, 60), to = at(50, 0, 70)})
	assert(#res.open_ends == 2 and in_ndb(at(50, 0, 65)))
	llm.undo.undo(NAME, 1)
	assert(core.get_node(at(50, 0, 65)).name == "air" and not in_ndb(at(50, 0, 65)))
	callback()
end)

mtt.register("list_wagons", function(callback)
	local res = llm.tools.list_wagons.func(NAME, {filter = "spec"})
	assert(#res.wagons == 2, dump(res))
	local loco = res.wagons[1]
	assert(loco.name == "llm:spec_loco" and loco.locomotive and loco.driver_stand and loco.length == 2, dump(loco))
	assert(res.wagons[2].freight and res.wagons[2].length == 2.5)
	callback()
end)

mtt.register("place_train and remove_train", function(callback)
	core.set_player_privs(NAME, {llm = true, track_builder = true, train_operator = true})
	local line = lay({from = at(70, 0, 50), to = at(70, 0, 65), start_heading = "north"})
	assert(#line.open_ends == 2)
	local place = llm.tools.place_train.func
	-- 2 + 2.5 + 2.5 = 7 nodes: does not fit behind z=53 when facing north
	local ok, err = pcall(place, NAME, {pos = at(70, 0, 53), wagons = {"llm:spec_loco", "llm:spec_wagon",
		"llm:spec_wagon"}, facing = "north"})
	assert(not ok and tostring(err):find("only 3 nodes"), tostring(err))
	-- without facing it picks the direction with room behind
	local res = place(NAME, {pos = at(70, 0, 53), wagons = {"llm:spec_loco", "llm:spec_wagon", "llm:spec_wagon"}})
	assert(res.train_id and res.facing == "south" and res.wagons == 3, dump(res))
	assert(vector.equals(res.rear, at(70, 0, 60)), dump(res.rear))
	local train = advtrains.trains[res.train_id]
	assert(train and #train.trainparts == 3)
	-- no second train on the same track
	ok, err = pcall(place, NAME, {pos = at(70, 0, 55), wagons = {"llm:spec_loco"}})
	assert(not ok and tostring(err):find("already a train"), tostring(err))
	-- unknown wagon, no track
	assert(not pcall(place, NAME, {pos = at(70, 0, 62), wagons = {"llm:nope"}}))
	assert(not pcall(place, NAME, {pos = at(75, 0, 55), wagons = {"llm:spec_loco"}}))

	-- someone else's train can't be removed
	local wid = advtrains.trains[res.train_id].trainparts[1]
	advtrains.wagons[wid].owner = "someone"
	ok, err = pcall(llm.tools.remove_train.func, NAME, {train_id = res.train_id})
	assert(not ok and tostring(err):find("only its owners"), tostring(err))
	advtrains.wagons[wid].owner = NAME

	-- after some server steps the train is initialized and occupies the track up to its rear
	core.after(1, function()
		local t = advtrains.trains[res.train_id]
		assert(t and not t.no_step, "train disabled")
		assert(advtrains.occ.get_trains_at(at(70, 0, 59))[res.train_id], "rear not occupied")
		local removed = llm.tools.remove_train.func(NAME, {pos = at(70, 0, 59)})
		assert(removed.removed_train == res.train_id and removed.wagons == 3, dump(removed))
		assert(not advtrains.trains[res.train_id] and not advtrains.wagons[wid])
		callback()
	end)
end)

mtt.register("a train drives along a lay_track line (curves and ramps)", {
	timeout = 40,
	func = function(callback)
		local line = lay({from = at(100, 0, 0), to = at(130, 2, 40), start_heading = "north", end_heading = "east"})
		assert(#line.open_ends == 2 and line.ramps == 2, dump(line))
		local res = llm.tools.place_train.func(NAME, {pos = at(100, 0, 4), wagons = {"llm:spec_loco"}, facing = "north"})
		local train = advtrains.trains[res.train_id]
		advtrains.atc.train_set_command(train, "S10", true)
		local tries = 0
		local function check()
			tries = tries + 1
			local t = advtrains.trains[res.train_id]
			local front = advtrains.round_vector_floor_y(advtrains.path_get(t, math.floor(t.index)))
			if vector.distance(front, at(130, 2, 40)) <= 2 and t.velocity == 0 then
				llm.tools.remove_train.func(NAME, {train_id = res.train_id})
				return callback()
			end
			if tries > 30 then
				error(("the train stopped at %s (velocity %s), the line ends at %s"):format(core.pos_to_string(front),
					tostring(t.velocity), core.pos_to_string(at(130, 2, 40))))
			end
			core.after(1, check)
		end
		core.after(1, check)
	end,
})
