-- lay_track: plans an advtrains line from one point to another (straight runs, 45 degree turns, ramps) and
-- writes it through the build writer (protection, undo, advtrains' node database via the write hook).
local util = llm.util
local route = llm.track_route

local MAX_NODES = 512
local RAMPS = {gentle = {"vst31", "vst32", "vst33"}, steep = {"vst1", "vst2"}}

local function is_track(name)
	return core.get_item_group(name, "advtrains_track") > 0
end

local function track_conns(node)
	if not is_track(node.name) then return nil end
	return advtrains.get_track_connections(node.name, node.param2)
end

-- position a connection leads to (one higher for the top end of a ramp), as advtrains.get_adjacent_rail
local function conn_target(pos, conn)
	local p = advtrains.dirCoordSet(pos, conn.c)
	local y = conn.y or 0
	while y >= 1 do
		y = y - 1
		p.y = p.y + 1
	end
	return p, y
end

-- open connections of the track at pos: list of {c =, target =}
local function open_conns(pos)
	local conns = track_conns(core.get_node(pos))
	local res = {}
	for i, conn in ipairs(conns or {}) do
		if not advtrains.get_adjacent_rail(pos, conns, i) then
			local target, rest = conn_target(pos, conn)
			if rest == 0 then res[#res + 1] = {c = conn.c, target = target} end
		end
	end
	return res
end

-- an existing track end that leads to pos: direction from that track toward pos, and its position
local function end_leading_to(pos)
	for dy = -1, 1 do
		for dz = -2, 2 do
			for dx = -2, 2 do
				local p = vector.offset(pos, dx, dy, dz)
				if (dx ~= 0 or dz ~= 0) and is_track(core.get_node(p).name) then
					for _, o in ipairs(open_conns(p)) do
						if vector.equals(o.target, pos) then return o.c, p end
					end
				end
			end
		end
	end
end

-- track type -> lookup tables: pieces["a_b"] = node, ramps["vst31@0"] = node (rising toward 0)
local lookups = {}
local function lookup(prefix)
	if lookups[prefix] then return lookups[prefix] end
	local pieces, ramps = {}, {}
	local function add(name, fn)
		if not core.registered_nodes[name] or not is_track(name) then return end
		for p2 = 0, 3 do
			local conns = advtrains.get_track_connections(name, p2)
			if conns and #conns == 2 then fn({name = name, param2 = p2}, conns) end
		end
	end
	for _, variant in ipairs({"st", "cr"}) do
		for _, rot in ipairs({"", "_30", "_45", "_60"}) do
			add(prefix .. "_" .. variant .. rot, function(node, conns)
				local a, b = conns[1].c, conns[2].c
				pieces[math.min(a, b) .. "_" .. math.max(a, b)] = node
			end)
		end
	end
	for _, list in pairs(RAMPS) do
		for _, variant in ipairs(list) do
			add(prefix .. "_" .. variant, function(node, conns)
				local high = (conns[1].y or 0) > (conns[2].y or 0) and conns[1] or conns[2]
				if high.c % 4 == 0 then ramps[variant .. "@" .. high.c] = node end
			end)
		end
	end
	if not pieces["0_8"] then return nil end
	lookups[prefix] = {pieces = pieces, ramps = ramps}
	return lookups[prefix]
end

local function heading_arg(v, argname)
	if v == nil then return nil end
	local h = type(v) == "string" and route.HEADINGS[v:lower()]
	if not h then
		util.fail("'%s' must be one of north, northeast, east, southeast, south, southwest, west, northwest", argname)
	end
	return h
end

local function pos2(p) return {x = p.x, y = p.y, z = p.z} end

-- runs of the planned route for the result: {from =, to =, heading =, nodes =}
local function segments(nodes)
	local res, cur = {}, nil
	for _, nd in ipairs(nodes) do
		-- the heading of the run the node belongs to (the first curve node of a turn still belongs to the
		-- run before it)
		local h = nd.out % 2 == 0 and nd.out or (nd.inn + 8) % 16
		if cur and h == cur.h then
			cur.to = nd.pos
			cur.nodes = cur.nodes + 1
		else
			cur = {from = nd.pos, to = nd.pos, h = h, nodes = 1}
			res[#res + 1] = cur
		end
	end
	for _, s in ipairs(res) do
		s.heading = route.dir_name(s.h)
		s.h = nil
	end
	return res
end

local function lay_track(playername, args)
	local prefix = args.track or "advtrains:dtrack"
	if type(prefix) ~= "string" then util.fail("'track' must be a track name prefix like advtrains:dtrack") end
	local lk = lookup(prefix)
	if not lk then
		util.fail("'%s' is not a track type with straight and curve pieces (e.g. advtrains:dtrack)", prefix)
	end
	local slope = args.slope or "gentle"
	local ramp_variants = RAMPS[slope]
	if not ramp_variants then util.fail("'slope' must be gentle or steep") end
	local clearance = util.int(args.clearance, "clearance", 3, 0, 6)
	local bed = args.bed ~= nil and util.build_node(args.bed, "bed") or nil

	local from = util.pos(args.from, "from")
	local to = util.pos(args.to, "to")
	local notes = {}

	-- a track node at from/to with an open end: continue from the position next to it
	local function continue_at(p, argname)
		if not is_track(core.get_node(p).name) then return p end
		local open = open_conns(p)
		if #open == 0 then
			util.fail("%s %s is a track connected on both ends: give the free position next to a track end",
				argname, core.pos_to_string(p))
		end
		notes[#notes + 1] = ("%s %s is a track end: the new track starts next to it at %s"):format(
			argname, core.pos_to_string(p), core.pos_to_string(open[1].target))
		return open[1].target
	end
	from = continue_at(from, "from")
	to = continue_at(to, "to")

	local start_c, start_track = end_leading_to(from)
	local end_c, end_track = end_leading_to(to)
	local end_out = end_c and (end_c + 8) % 16 or heading_arg(args.end_heading, "end_heading")
	local start_heading = heading_arg(args.start_heading, "start_heading")
	if start_c and start_heading then
		notes[#notes + 1] = "start_heading ignored: the route continues the existing track at "
			.. core.pos_to_string(start_track)
	end

	local via = {}
	for i, p in ipairs(type(args.via) == "table" and args.via or {}) do
		via[i] = util.pos(p, "via[" .. i .. "]")
	end
	if #via > 8 then util.fail("at most 8 via points") end

	-- existing tracks are obstacles (except at the ends)
	local miny = math.min(from.y, to.y) - 1
	local maxy = math.max(from.y, to.y) + 2
	local margin = 16
	local minp = {x = math.min(from.x, to.x), y = miny, z = math.min(from.z, to.z)}
	local maxp = {x = math.max(from.x, to.x), y = maxy, z = math.max(from.z, to.z)}
	for _, p in ipairs(via) do
		minp.x, minp.z = math.min(minp.x, p.x), math.min(minp.z, p.z)
		maxp.x, maxp.z = math.max(maxp.x, p.x), math.max(maxp.z, p.z)
	end
	if maxp.x - minp.x > MAX_NODES or maxp.z - minp.z > MAX_NODES then
		util.fail("route too long (max %d nodes per call): lay it in parts", MAX_NODES)
	end
	local blocked = {}
	local found = core.find_nodes_in_area(vector.offset(minp, -margin, 0, -margin),
		vector.offset(maxp, margin, 0, margin), {"group:advtrains_track"})
	for _, p in ipairs(found) do blocked[p.x .. "," .. p.z] = true end
	blocked[from.x .. "," .. from.z] = nil
	blocked[to.x .. "," .. to.z] = nil

	local nodes, err = route.plan({
		from = from, to = to, via = via, margin = margin,
		start_in = start_c and (start_c + 8) % 16, start_heading = start_heading, end_out = end_out,
		blocked = function(x, z) return blocked[x .. "," .. z] end,
	})
	if not nodes then util.fail("%s", err) end
	if #nodes > MAX_NODES then
		util.fail("route too long: %d nodes (max %d per call): lay it in parts with via points", #nodes, MAX_NODES)
	end

	local ok, herr = route.heights(nodes, to.y - from.y, #ramp_variants)
	if not ok then util.fail("%s", herr) end

	-- nodes to write
	local track, at = {}, {}
	for _, nd in ipairs(nodes) do
		nd.pos = {x = nd.x, y = from.y + nd.y, z = nd.z}
		local node
		if nd.ramp then
			local up = nd.ramp.up
			local variant = ramp_variants[up and nd.ramp.index or (#ramp_variants - nd.ramp.index + 1)]
			node = lk.ramps[variant .. "@" .. (up and nd.out or nd.inn)]
		else
			node = lk.pieces[math.min(nd.inn, nd.out) .. "_" .. math.max(nd.inn, nd.out)]
		end
		if not node then
			util.fail("track type %s has no piece for %s at %s", prefix,
				nd.ramp and "this ramp" or (route.dir_name(nd.inn) .. " - " .. route.dir_name(nd.out)),
				core.pos_to_string(nd.pos))
		end
		track[#track + 1] = {pos = nd.pos, name = node.name, param2 = node.param2}
		at[core.hash_node_position(nd.pos)] = true
	end

	local res = {
		nodes = #track,
		from = pos2(from), to = pos2(to),
		segments = segments(nodes),
		ramps = 0,
	}
	for _, nd in ipairs(nodes) do
		if nd.ramp and nd.ramp.index == 1 then res.ramps = res.ramps + 1 end
	end
	if start_track then res.continues_track_at = pos2(start_track) end
	if end_track then res.joins_track_at = pos2(end_track) end
	if #notes > 0 then res.notes = notes end
	if args.dry_run then
		res.dry_run = "nothing was placed"
		return res
	end

	-- clearance, bed below, then the track (one undo step). A wagon stops at any node advtrains collides
	-- with in the 3x3 box around its track node from track level to 2 above (wagons.lua), so the profile is
	-- the track node's 8 neighbours from track level up and the column above the track. Neighbours that
	-- don't stop trains (platforms, signals, other tracks, plants) stay.
	local extra, seen = {}, {}
	local function clear(p, any)
		local h = core.hash_node_position(p)
		if at[h] or seen[h] then return end
		local node = core.get_node(p)
		if node.name == "air" or (not any and not advtrains.train_collides(node)) then return end
		seen[h] = true
		extra[#extra + 1] = {pos = p, name = "air"}
	end
	for _, t in ipairs(track) do
		for dy = 1, clearance do clear(vector.offset(t.pos, 0, dy, 0), true) end
		if clearance > 0 then
			for dx = -1, 1 do
				for dz = -1, 1 do
					if dx ~= 0 or dz ~= 0 then
						for dy = 0, clearance do clear(vector.offset(t.pos, dx, dy, dz), false) end
					end
				end
			end
		end
		if bed then
			local p = vector.offset(t.pos, 0, -1, 0)
			if not at[core.hash_node_position(p)] then extra[#extra + 1] = {pos = p, name = bed} end
		end
	end
	local entry = llm.undo.begin(playername, "lay_track")
	local tracker = llm.rotation.tracker() -- tracks need no orientation report
	local skipped = {}
	local function write(list, what)
		if #list == 0 then return end
		local r = llm.vm.set_list(playername, list, {undo = entry, tracker = tracker})
		for _, k in ipairs({"skipped_protected", "skipped_unloaded", "skipped_outside_task_area", "skipped_refused"}) do
			if r[k] then skipped[#skipped + 1] = ("%s: %d %s"):format(what, r[k], k:gsub("^skipped_", "")) end
		end
		if r.refused_because then res.refused_because = r.refused_because end
	end
	write(extra, "clearance and bed")
	write(track, "track")
	llm.undo.commit(entry)
	if #skipped > 0 then res.skipped = skipped end

	-- check the connections of every new track node
	local open = {}
	for _, t in ipairs(track) do
		local conns = track_conns(core.get_node(t.pos))
		if not conns then
			open[#open + 1] = {pos = pos2(t.pos), missing = true}
		else
			for i, conn in ipairs(conns) do
				if not advtrains.get_adjacent_rail(t.pos, conns, i) then
					open[#open + 1] = {pos = pos2(t.pos), toward = route.dir_name(conn.c)}
				end
			end
		end
	end
	res.open_ends = open
	local expected = (start_track and 0 or 1) + (end_track and 0 or 1)
	if #open > expected then
		res.warning = "the track is not connected everywhere: check the positions in open_ends (skipped nodes, " ..
			"or a neighbouring track in the way)"
	end
	return res
end

local POS = {
	type = "object",
	properties = {x = {type = "integer"}, y = {type = "integer"}, z = {type = "integer"}},
	required = {"x", "y", "z"},
}
local HEADING = {
	type = "string",
	enum = {"north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"},
}

llm.register_tool("lay_track", {
	description = "Lay an advtrains railway line from 'from' to 'to': straight runs (north/south/east/west and "
		.. "diagonal), 45 degree curves and ramps for a height difference, all connected. from/to are the "
		.. "first and last track node; when one is next to the open end of an existing track (or is that end), "
		.. "the line connects to it. Existing tracks are avoided. Max " .. MAX_NODES .. " nodes per call. "
		.. "Returns the segments, the ramps and the open ends of the new line.",
	privs = {track_builder = true},
	parameters = {
		type = "object",
		properties = {
			from = POS,
			to = POS,
			via = {
				type = "array", items = POS,
				description = "points the line passes through, in order (their y is ignored), max 8",
			},
			start_heading = HEADING,
			end_heading = HEADING,
			slope = {
				type = "string", enum = {"gentle", "steep"},
				description = "ramps for the height difference: gentle = 3 nodes per height (default), "
					.. "steep = 2. Ramps go on straight north/south/east/west runs",
			},
			bed = {type = "string", description = "node put under every track node, e.g. default:gravel"},
			clearance = {
				type = "integer",
				description = "height of the 3 wide profile kept free for trains: nodes above the track and "
					.. "blocking nodes beside it (from track level up) become air (0-6, default 3; 0 only "
					.. "when the space is known to be free)",
			},
			track = {type = "string", description = "track type, default advtrains:dtrack"},
			dry_run = {type = "boolean", description = "only plan and return the route, place nothing"},
		},
		required = {"from", "to"},
	},
	func = lay_track,
})
