-- Trains: list the wagon types, place a train of wagons on a track and remove one again. Trains are entities
-- with their own state in advtrains, not nodes: undo does not cover them, remove_train does.
local util = llm.util
local route = llm.track_route

local MAX_WAGONS = 16
local PLACEHOLDER = "advtrains:wagon_placeholder"

local function first_line(s)
	return type(s) == "string" and (s:match("^[^\n]*") or s) or ""
end

local function wagon_info(name, proto)
	local seats, stand = 0, false
	for _, seat in ipairs(proto.seats or {}) do
		seats = seats + 1
		local group = proto.seat_groups and seat.group and proto.seat_groups[seat.group]
		if seat.driving_ctrl_access or (group and group.driving_ctrl_access) then stand = true end
	end
	local drives_on = {}
	for k in pairs(proto.drives_on or {}) do drives_on[#drives_on + 1] = k end
	table.sort(drives_on)
	local item = core.registered_items[name]
	return {
		name = name,
		description = first_line(item and item.description or proto.description),
		locomotive = proto.is_locomotive or nil,
		driver_stand = stand or nil,
		seats = seats > 0 and seats or nil,
		freight = proto.has_inventory or nil,
		length = proto.wagon_span or 1,
		max_speed = proto.max_speed,
		drives_on = #drives_on > 0 and drives_on or nil,
	}
end

local function wagon_types()
	local res = {}
	for name, proto in pairs(advtrains.wagon_prototypes) do
		if name ~= PLACEHOLDER then res[#res + 1] = wagon_info(name, proto) end
	end
	table.sort(res, function(a, b) return a.name < b.name end)
	return res
end

llm.register_tool("list_wagons", {
	description = "List the advtrains wagon types (locomotives, passenger and freight wagons) for place_train: name, "
		.. "description, whether it is a locomotive / has a driver stand, seats, freight inventory, length (in track "
		.. "nodes), max speed.",
	parameters = {
		type = "object",
		properties = {
			filter = {type = "string", description = "only wagons whose name or description contains this text"},
		},
	},
	func = function(_, args)
		local filter = type(args.filter) == "string" and args.filter:lower() or nil
		local res = {}
		for _, w in ipairs(wagon_types()) do
			if not filter or w.name:lower():find(filter, 1, true) or w.description:lower():find(filter, 1, true) then
				res[#res + 1] = w
			end
		end
		if #res == 0 then
			return filter and ("no wagon matches '%s'"):format(args.filter) or "no wagons registered (no train mod?)"
		end
		return {wagons = res}
	end,
})

-- walk 'count' track nodes from pos through connection index connid; returns the positions (without pos)
local function walk(pos, conns, connid, count, drives_on)
	local res = {}
	local p, cs, cid = pos, conns, connid
	for _ = 1, count do
		local adj, adj_connid, _, _, next_conns = advtrains.get_adjacent_rail(p, cs, cid, drives_on)
		if not adj then break end
		res[#res + 1] = adj
		p, cs = adj, next_conns
		cid = advtrains.get_matching_conn(adj_connid, #next_conns)
	end
	return res
end

local function angle_diff(a, b)
	local d = math.abs(a - b) % (2 * math.pi)
	return d > math.pi and 2 * math.pi - d or d
end

local function trains_at(pos)
	local res = {}
	for id in pairs(advtrains.occ.get_trains_at(pos) or {}) do res[id] = true end
	-- a train placed in this server step has not filled in its occupation yet
	for id, train in pairs(advtrains.trains) do
		if train.last_pos and vector.equals(advtrains.round_vector_floor_y(train.last_pos), pos) then res[id] = true end
	end
	return res
end

local function place_train(playername, args)
	local pos = util.pos(args.pos, "pos")
	if type(args.wagons) ~= "table" or #args.wagons == 0 then
		util.fail("'wagons' must be a non-empty list of wagon names (list_wagons), front first")
	end
	if #args.wagons > MAX_WAGONS then util.fail("at most %d wagons", MAX_WAGONS) end
	local protos, length = {}, 0
	for i, name in ipairs(args.wagons) do
		local proto = type(name) == "string" and advtrains.wagon_prototypes[name]
		if not proto or name == PLACEHOLDER then
			util.fail("wagons[%d]: unknown wagon '%s' (use list_wagons)", i, tostring(name))
		end
		protos[i] = proto
		length = length + (proto.wagon_span or 1)
	end

	local node = core.get_node(pos)
	if node.name == "ignore" then util.fail("the area at %s is not loaded", core.pos_to_string(pos)) end
	for i, proto in ipairs(protos) do
		if not advtrains.is_track_and_drives_on(node.name, proto.drives_on) then
			util.fail("%s at %s is no track %s drives on", node.name, core.pos_to_string(pos), args.wagons[i])
		end
	end
	if not core.check_player_privs(playername, {train_admin = true}) and core.is_protected(pos, playername) then
		util.fail("position %s is protected", core.pos_to_string(pos))
	end
	local ok, conns = advtrains.get_rail_info_at(pos)
	if not ok then util.fail("the track at %s is not in advtrains' track database", core.pos_to_string(pos)) end

	-- the front of the train is at pos, its wagons follow behind on the track: pick the direction with room
	-- behind (and the requested heading, if any)
	local need = math.ceil(length)
	local heading = args.facing ~= nil and route.HEADINGS[tostring(args.facing):lower()]
	if args.facing ~= nil and not heading then
		util.fail("'facing' must be one of north, northeast, east, southeast, south, southwest, west, northwest")
	end
	local best
	for connid, conn in ipairs(conns) do
		local back = advtrains.get_matching_conn(connid, #conns)
		if back ~= connid then
			local behind = walk(pos, conns, back, need)
			local ahead = walk(pos, conns, connid, 64)
			local cand = {connid = connid, behind = behind, ahead = #ahead, c = conn.c}
			if heading then
				cand.diff = angle_diff(advtrains.dir_to_angle(conn.c), advtrains.dir_to_angle(heading))
			end
			local better = not best
				or (heading and cand.diff < best.diff - 1e-6)
				or (not heading and #cand.behind >= need and (#best.behind < need or cand.ahead > best.ahead))
			if better then best = cand end
		end
	end
	if not best then util.fail("can't place a train on %s", node.name) end
	if #best.behind < need then
		util.fail("the train is %d nodes long but the track behind %s (facing %s) has only %d nodes: place it further "
			.. "along the track or turn it (facing)", need, core.pos_to_string(pos), route.dir_name(best.c), #best.behind)
	end
	local occupied = {pos}
	for _, p in ipairs(best.behind) do occupied[#occupied + 1] = p end
	for _, p in ipairs(occupied) do
		if next(trains_at(p)) then
			util.fail("there is already a train at %s", core.pos_to_string(p))
		end
	end

	local ids = {}
	for i, name in ipairs(args.wagons) do ids[i] = advtrains.create_wagon(name, playername) end
	local train_id = advtrains.create_new_train_at(pos, best.connid, 0, ids)
	if not train_id then
		for _, wid in ipairs(ids) do advtrains.wagons[wid] = nil end
		util.fail("advtrains could not create the train at %s", core.pos_to_string(pos))
	end
	return {
		train_id = train_id,
		wagons = #ids,
		front = {x = pos.x, y = pos.y, z = pos.z},
		facing = route.dir_name(best.c),
		rear = occupied[#occupied] and vector.copy(occupied[#occupied]),
		note = "trains are not undone by undo: use remove_train. The train stands still until a player drives it "
			.. "(or ATC starts it).",
	}
end

local POS = {
	type = "object",
	properties = {x = {type = "integer"}, y = {type = "integer"}, z = {type = "integer"}},
	required = {"x", "y", "z"},
}

llm.register_tool("place_train", {
	description = "Place an advtrains train on a track: wagons (names from list_wagons) in order from the front, "
		.. "e.g. a locomotive first. pos is the track node of the front; the other wagons follow behind on the "
		.. "track, which must be long enough (each wagon takes its length in track nodes). Not undoable: use "
		.. "remove_train.",
	privs = {train_operator = true},
	parameters = {
		type = "object",
		properties = {
			pos = POS,
			wagons = {type = "array", items = {type = "string"}, description = "wagon names, front first"},
			facing = {
				type = "string",
				enum = {"north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"},
				description = "direction the front points (along the track); default: the direction with room "
					.. "behind and the longer track ahead",
			},
		},
		required = {"pos", "wagons"},
	},
	func = place_train,
})

llm.register_tool("remove_train", {
	description = "Remove an advtrains train with all its wagons: by train_id (from place_train) or a track "
		.. "position it stands on. Only your own trains (all trains with train_admin), not with players aboard.",
	privs = {train_operator = true},
	parameters = {
		type = "object",
		properties = {
			train_id = {type = "string"},
			pos = POS,
		},
	},
	func = function(playername, args)
		local id = args.train_id
		if id == nil then
			local pos = util.pos(args.pos, "pos")
			id = next(trains_at(advtrains.round_vector_floor_y(pos)))
			if not id then util.fail("no train at %s", core.pos_to_string(pos)) end
		end
		local train = advtrains.trains[id]
		if not train then util.fail("no train with id '%s'", tostring(id)) end
		local admin = core.check_player_privs(playername, {train_admin = true})
		for _, wid in ipairs(train.trainparts or {}) do
			local data = advtrains.wagons[wid]
			if data then
				if not admin and data.owner ~= playername then
					util.fail("train %s has a wagon of %s: only its owners (or train_admin) may remove it", id,
						tostring(data.owner))
				end
				for _, pname in pairs(data.seatp or {}) do
					util.fail("%s is aboard train %s", tostring(pname), id)
				end
			end
		end
		local parts = advtrains.remove_train(id) or train.trainparts or {}
		for _, wid in ipairs(parts) do
			local obj = advtrains.wagon_objects[wid]
			if obj and obj:get_pos() then obj:remove() end
			advtrains.wagon_objects[wid] = nil
			advtrains.wagons[wid] = nil
		end
		return {removed_train = id, wagons = #parts}
	end,
})
