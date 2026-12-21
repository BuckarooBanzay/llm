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
