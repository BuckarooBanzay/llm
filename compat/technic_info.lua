-- technic_network_info: the state of a power network. The cables, switching stations and machines are read
-- from the world (so a network that does not run yet can be diagnosed), supply, demand and battery charge
-- from technic's network cache.
local util = llm.util
local S = llm.schema
local STATION = llm.technic.STATION

local MAX_CABLES = 20000
local MAX_LISTED = 24

local DIRS = {
	vector.new(1, 0, 0), vector.new(-1, 0, 0),
	vector.new(0, 1, 0), vector.new(0, -1, 0),
	vector.new(0, 0, 1), vector.new(0, 0, -1),
}

local ROLES = {PR = "producer", RE = "consumer", BA = "battery", PR_RE = "converter"}

local hash = core.hash_node_position

local function status(pos)
	local text = core.get_meta(pos):get_string("infotext")
	text = core.get_translated_string("en", text):gsub("\n.*", "")
	return text ~= "" and util.truncate(text, 80) or nil
end

-- cables of the node's network(s) to start from: list of {pos =, tier =}, or nil and why
local function start_cables(pos, name)
	local tier = technic.get_cable_tier(name)
	if tier then
		return {{pos = pos, tier = tier}}
	end
	if name == STATION then
		local below = vector.offset(pos, 0, -1, 0)
		tier = technic.get_cable_tier(core.get_node(below).name)
		if not tier then
			return nil, "the switching station has no cable directly below it: it only connects to the cable under it"
		end
		return {{pos = below, tier = tier}}
	end
	local tiers = technic.machine_tiers[name]
	if not tiers then
		return nil, ("%s is no technic cable, machine or switching station"):format(name)
	end
	local res = {}
	for _, d in ipairs(DIRS) do
		local p = vector.add(pos, d)
		tier = technic.get_cable_tier(core.get_node(p).name)
		if tier and table.indexof(tiers, tier) > 0 then
			res[#res + 1] = {pos = p, tier = tier}
		end
	end
	if #res == 0 then
		return nil, ("%s touches no %s cable"):format(name, table.concat(tiers, "/"))
	end
	return res
end

-- walk the cables of one tier from start like technic does: machines of the tier next to a cable belong to
-- the network, a switching station on top of a cable runs it
local function scan(start, tier, seen)
	local machines = technic.machines[tier]
	local net = {tier = tier, cables = 0, stations = {}, machines = {}, unloaded = 0}
	local mseen = {}
	local queue, head = {start}, 1
	seen[hash(start)] = true
	while queue[head] do
		local p = queue[head]
		head = head + 1
		net.cables = net.cables + 1
		if net.cables >= MAX_CABLES then
			net.truncated = true
			break
		end
		for _, d in ipairs(DIRS) do
			local q = vector.add(p, d)
			local h = hash(q)
			if not seen[h] and not mseen[h] then
				local node = core.get_node_or_nil(q)
				if not node or node.name == "ignore" then
					seen[h] = true
					net.unloaded = net.unloaded + 1
				elseif technic.get_cable_tier(node.name) == tier then
					seen[h] = true
					queue[#queue + 1] = q
				elseif machines[node.name] then
					mseen[h] = true
					net.machines[#net.machines + 1] = {pos = q, name = node.name, role = ROLES[machines[node.name]]}
				elseif node.name == STATION and d.y == 1 then
					mseen[h] = true
					net.stations[#net.stations + 1] = q
				end
			end
		end
	end
	return net
end

local function report(start, net)
	local res = {tier = net.tier, cables = net.cables, switching_stations = {}, problems = {}}
	for _, p in ipairs(net.stations) do
		res.switching_stations[#res.switching_stations + 1] = util.pos_table(p)
	end
	local counts = {producer = 0, consumer = 0, battery = 0, converter = 0}
	res.machines = {}
	for _, m in ipairs(net.machines) do
		counts[m.role] = counts[m.role] + 1
		if #res.machines < MAX_LISTED then
			res.machines[#res.machines + 1] = {pos = util.pos_table(m.pos), name = m.name, role = m.role,
				status = status(m.pos)}
		end
	end
	if #net.machines > #res.machines then
		res.machines_not_listed = #net.machines - #res.machines
	end
	res.producers, res.consumers, res.batteries, res.converters =
		counts.producer, counts.consumer, counts.battery, counts.converter

	local problems = res.problems
	local id = technic.pos2network(start)
	local network = id and technic.networks[id]
	if #net.stations == 0 then
		res.state = "no switching station"
		problems[#problems + 1] = "no switching station: put technic:switching_station directly on top of one of "
			.. "this network's cables"
	elseif id and technic.is_overloaded(id) then
		res.state = "overloaded"
		problems[#problems + 1] = "overloaded: a machine touches cables of two different " .. net.tier
			.. " networks (or two networks were joined). Separate them; it restarts by itself a few seconds later"
	elseif not network or network.queue then
		res.state = "starting"
		problems[#problems + 1] = "the network is (re)starting: check again in a second or two"
	else
		res.state = technic.active_networks[id] and "running" or "stopped"
		res.supply, res.demand = network.supply, network.demand
		res.battery_charge, res.battery_capacity = network.battery_charge, network.battery_charge_max
		if counts.producer + counts.converter == 0 then
			problems[#problems + 1] = "no producer (generator, solar, water mill...) on this network"
		elseif network.demand > network.supply and network.battery_charge <= 0 then
			problems[#problems + 1] = "demand is higher than supply and the batteries are empty: add producers"
		end
	end
	if net.unloaded > 0 then
		problems[#problems + 1] = "parts of the network are in unloaded areas"
	end
	if net.truncated then
		problems[#problems + 1] = ("only the first %d cables were scanned"):format(MAX_CABLES)
	end
	if #problems == 0 then res.problems = nil end
	return res
end

llm.register_tool("technic_network_info", {
	description = "State of a technic power network: give the position of a cable, machine or switching "
		.. "station. Returns the tier, cable count, switching stations, machines (role and status text), "
		.. "supply, demand, battery charge and the problems found (no station, overloaded, no producer, a "
		.. "machine not touching a cable). Networks need about a second after a change to run again.",
	parameters = {
		type = "object",
		properties = {pos = S.pos()},
		required = {"pos"},
	},
	func = function(_, args)
		local pos = util.pos(args.pos)
		core.load_area(vector.subtract(pos, 1), vector.add(pos, 1))
		local name = core.get_node(pos).name
		local starts, why = start_cables(pos, name)
		if not starts then
			return {node = name, problems = {why}}
		end
		local seen, nets = {}, {}
		for _, s in ipairs(starts) do
			if not seen[hash(s.pos)] then
				nets[#nets + 1] = report(s.pos, scan(s.pos, s.tier, seen))
			end
		end
		if #nets == 1 then
			nets[1].node = name
			return nets[1]
		end
		return {node = name, networks = nets}
	end,
})
