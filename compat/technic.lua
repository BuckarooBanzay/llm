-- technic: power networks are cached (technic.networks, technic.cables) and kept up to date by the
-- on_construct / on_destruct of cables, machines and switching stations. VoxelManip writes and undo run
-- neither: a removed cable or machine stays in the cache (the network keeps running machines that are
-- gone, or splits without noticing) and an added one is missed. A write hook drops the cached networks
-- around every changed node; the switching station's node timer builds them again within a second, as
-- technic itself does when a cable in the middle of a network is dug. A switching station written
-- without its on_construct gets its node timer started.
local STATION = "technic:switching_station"

local function is_power_node(name)
	return name == STATION or technic.get_cable_tier(name) ~= nil or technic.machine_tiers[name] ~= nil
end

local NEIGHBOURS = {
	vector.new(0, 0, 0),
	vector.new(1, 0, 0), vector.new(-1, 0, 0),
	vector.new(0, 1, 0), vector.new(0, -1, 0),
	vector.new(0, 0, 1), vector.new(0, 0, -1),
}

local function on_change(pos, oldnode, newnode)
	local ids = {}
	for _, d in ipairs(NEIGHBOURS) do
		local id = technic.pos2network(vector.add(pos, d))
		if id then ids[id] = true end
	end
	if oldnode.name == STATION or newnode.name == STATION then
		local id = technic.sw_pos2network(pos)
		if id then ids[id] = true end
	end
	for id in pairs(ids) do
		technic.remove_network(id)
	end
	if newnode.name == STATION then
		local timer = core.get_node_timer(pos)
		if not timer:is_started() then
			timer:start(1.0)
		end
	end
end

core.register_on_mods_loaded(function()
	local names = {}
	for name in pairs(core.registered_nodes) do
		if is_power_node(name) then
			names[#names + 1] = name
		end
	end
	if #names > 0 then
		llm.register_on_write({nodes = names, on_change = on_change})
	end
end)

llm.technic = {is_power_node = is_power_node, STATION = STATION}
dofile(core.get_modpath("llm") .. "/compat/technic_info.lua")
