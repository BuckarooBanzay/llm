-- mtt tests of the technic integration (run with mtt_enable = true, mtt_filter = llm)
local NAME = "llm_spec_technic"
local ORIGIN = {x = 200, y = 10, z = -200}
mtt.emerge_area(vector.offset(ORIGIN, -10, -5, -10), vector.offset(ORIGIN, 40, 20, 40))

local function at(dx, dy, dz) return vector.offset(ORIGIN, dx, dy, dz) end
local function info(dx, dy, dz) return llm.tools.technic_network_info.func(NAME, {pos = at(dx, dy, dz)}) end

local function setup()
	local auth = core.get_auth_handler()
	if not auth.get_auth(NAME) then auth.create_auth(NAME, "") end
	core.set_player_privs(NAME, {llm = true, interact = true})
	local manip = core.get_voxel_manip()
	local e1, e2 = manip:read_from_map(at(-10, -5, -10), at(40, 20, 40))
	local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
	local data = manip:get_data()
	local stone, air = core.get_content_id("default:stone"), core.CONTENT_AIR
	for i in area:iterp(at(-10, -5, -10), at(40, 20, 40)) do
		data[i] = area:position(i).y < ORIGIN.y and stone or air
	end
	manip:set_data(data)
	manip:write_to_map()
	core.fix_light(at(-10, -5, -10), at(40, 20, 40))
	-- switching stations run on node timers, which need active blocks
	for x = 0, 16, 16 do
		for z = 0, 16, 16 do
			core.forceload_block(at(x, 0, z), true)
		end
	end
	core.set_timeofday(0.5)
end

-- check() every second until it returns true
local function wait_for(what, check, callback, tries)
	tries = tries or 8
	core.after(1, function()
		local ok, msg = check()
		if ok then return callback() end
		if tries <= 1 then error(what .. ": " .. tostring(msg)) end
		wait_for(what, check, callback, tries - 1)
	end)
end

-- an LV line along +x at z: station on the cable at x=0, solar panels on the cable at x=1..2, a lamp at the
-- end of the cable
local LINE = [[
	for x = 0, 8 do set(x, 0, 0, "technic:lv_cable") end
	set(0, 1, 0, "technic:switching_station")
	set(1, 1, 0, "technic:solar_panel")
	set(2, 1, 0, "technic:solar_panel")
	set(9, 0, 0, "technic:lv_lamp")
]]

mtt.register("technic: a network built with build_script runs", {timeout = 20, func = function(callback)
	setup()
	local res = llm.tools.build_script.func(NAME, {origin = at(0, 0, 0), code = LINE})
	assert(res.changed == 13, dump(res))
	wait_for("network runs", function()
		local r = info(4, 0, 0)
		return r.state == "running" and r.supply > 0, dump(r)
	end, function()
		local r = info(9, 0, 0)
		assert(r.tier == "LV" and r.cables == 9 and #r.switching_stations == 1, dump(r))
		assert(r.producers == 2 and r.consumers == 1 and not r.problems, dump(r))
		callback()
	end)
end})

mtt.register("technic: cutting the cable with the VoxelManip and undo", {timeout = 20, func = function(callback)
	llm.vm.write(NAME, at(5, 0, 0), at(5, 0, 0), function() return "air" end)
	wait_for("network runs without the lamp", function()
		local r = info(0, 1, 0)
		local net = technic.networks[technic.sw_pos2network(at(0, 1, 0))]
		return r.state == "running" and net and #net.RE_nodes == 0 and r.consumers == 0, dump(r)
	end, function()
		-- the cut-off part has no station
		local r = info(9, 0, 0)
		assert(r.state == "no switching station" and r.cables == 3, dump(r))
		llm.undo.undo(NAME, 1)
		wait_for("lamp back on the network", function()
			local net = technic.networks[technic.sw_pos2network(at(0, 1, 0))]
			return net and not net.queue and #net.RE_nodes == 1, net and dump(net.RE_nodes)
		end, callback)
	end)
end})

mtt.register("technic: a switching station written with the VoxelManip starts", {timeout = 20, func = function(callback)
	llm.vm.write(NAME, at(0, 0, 4), at(4, 0, 4), function() return "technic:lv_cable" end)
	llm.vm.write(NAME, at(1, 1, 4), at(1, 1, 4), function() return "technic:solar_panel" end)
	llm.vm.write(NAME, at(0, 1, 4), at(0, 1, 4), function() return "technic:switching_station" end)
	assert(core.get_node_timer(at(0, 1, 4)):is_started())
	wait_for("network runs", function()
		local r = info(4, 0, 4)
		return r.state == "running" and r.producers == 1, dump(r)
	end, callback)
end})

mtt.register("technic_network_info: diagnoses", function(callback)
	-- a machine without a cable, a station without a cable, something else
	llm.tools.set_node.func(NAME, {pos = at(0, 0, 8), name = "technic:lv_grinder"})
	local r = info(0, 0, 8)
	assert(r.problems[1]:find("touches no LV cable"), dump(r))
	llm.tools.set_node.func(NAME, {pos = at(2, 0, 8), name = "technic:switching_station"})
	r = info(2, 0, 8)
	assert(r.problems[1]:find("no cable directly below"), dump(r))
	r = info(4, -1, 8)
	assert(r.problems[1]:find("no technic"), dump(r))
	callback()
end)

mtt.register("configure_device: technic quarry", function(callback)
	mtt.join_player(NAME)
	core.set_player_privs(NAME, {llm = true, interact = true})
	local pos = at(6, 0, 8)
	llm.tools.set_node.func(NAME, {pos = pos, name = "technic:quarry"})
	local d = llm.tools.configure_device.func(NAME, {pos = pos})
	local names = {}
	for _, b in ipairs(d.buttons or {}) do names[b.name] = true end
	assert(names.enable, dump(d))
	d = llm.tools.configure_device.func(NAME, {pos = pos, fields = {enable = "", size = "2"}})
	assert(d.settings.enabled == "1" and d.settings.size == "2", dump(d.settings))
	mtt.leave_player(NAME)
	callback()
end)

mtt.register("technic: the skill loads and matches", function(callback)
	assert(llm.skills.technic, "skill not loaded")
	assert(table.indexof(llm.match_skills(NAME, "build a solar power plant with batteries"), "technic") > 0)
	callback()
end)
