-- Read-only tools
local util = llm.util
local S = llm.schema

local MAX_AREA = 16384
local MAX_HEIGHTMAP = 128

local function node_info(pos)
	local node = core.get_node(pos)
	local info = {pos = util.pos_table(pos), name = node.name, param2 = node.param2}
	info.orientation = llm.rotation.describe(node.name, node.param2)
	info.color = llm.color.name(node.name, node.param2)
	if node.name ~= "ignore" then
		info.light = core.get_node_light(pos)
		local meta = core.get_meta(pos):to_table()
		if meta then
			local fields = {}
			for k, v in pairs(meta.fields or {}) do
				-- skip bulky formspec strings
				if k ~= "formspec" then
					fields[k] = util.truncate(tostring(v), 200)
				end
			end
			if next(fields) then info.meta = fields end
			local inv = {}
			for listname, list in pairs(meta.inventory or {}) do
				local items = {}
				for _, stack in ipairs(list) do
					stack = ItemStack(stack)
					if not stack:is_empty() then items[#items + 1] = stack:to_string() end
				end
				if #items > 0 then inv[listname] = items end
			end
			if next(inv) then info.inventory = inv end
		end
	end
	return info
end

llm.register_tool("get_player_info", {
	description = "Get the calling player's position (feet), look direction, health, wielded item and time of day.",
	func = function(playername)
		local player = util.get_player(playername)
		local pos = player:get_pos()
		local dir = player:get_look_dir()
		local below = vector.round(pos)
		below.y = below.y - 1
		return {
			name = playername,
			pos = util.round_pos(pos),
			exact_pos = {x = math.floor(pos.x * 100) / 100, y = math.floor(pos.y * 100) / 100, z = math.floor(pos.z * 100) / 100},
			standing_on = core.get_node(below).name,
			look_dir = {x = math.floor(dir.x * 100) / 100, y = math.floor(dir.y * 100) / 100, z = math.floor(dir.z * 100) / 100},
			facing = util.cardinal(dir),
			yaw_degrees = math.floor(math.deg(player:get_look_horizontal())),
			hp = player:get_hp(),
			wielded_item = player:get_wielded_item():to_string(),
			time_of_day = math.floor(core.get_timeofday() * 24000),
		}
	end,
})

llm.register_tool("get_pointed_node", {
	description = "Get the node the player is currently looking at (raycast up to 'range' nodes, default 20).",
	parameters = {
		type = "object",
		properties = {range = {type = "integer", description = "max distance, default 20"}},
	},
	func = function(playername, args)
		local player = util.get_player(playername)
		local range = util.int(args.range, "range", 20, 1, 200)
		local eye = player:get_pos()
		eye.y = eye.y + (player:get_properties().eye_height or 1.625)
		local offset = player:get_eye_offset()
		if offset then
			eye = vector.add(eye, vector.divide(offset, 10))
		end
		local target = vector.add(eye, vector.multiply(player:get_look_dir(), range))
		for pointed in core.raycast(eye, target, false, false) do
			if pointed.type == "node" then
				local info = node_info(pointed.under)
				info.above = util.pos_table(pointed.above)
				info.distance = math.floor(vector.distance(eye, pointed.under) * 10) / 10
				local def = core.registered_nodes[info.name]
				info.description = def and def.description
				return info
			end
		end
		return "nothing pointed within " .. range .. " nodes"
	end,
})

if core.get_modpath("worldedit") then
	llm.register_tool("get_worldedit_region", {
		description = "Get the WorldEdit region (//pos1, //pos2) the player has marked.",
		func = function(playername)
			local p1 = worldedit.pos1 and worldedit.pos1[playername]
			local p2 = worldedit.pos2 and worldedit.pos2[playername]
			if not p1 and not p2 then
				return "no region marked"
			end
			local res = {pos1 = p1 and util.pos_table(p1), pos2 = p2 and util.pos_table(p2)}
			if p1 and p2 then
				local minp, maxp = vector.sort(p1, p2)
				res.minp, res.maxp = util.pos_table(minp), util.pos_table(maxp)
				res.size = util.pos_table(vector.add(vector.subtract(maxp, minp), 1))
				res.volume = util.volume(minp, maxp)
			end
			return res
		end,
	})
end

llm.register_tool("get_node", {
	description = "Get the node at a position: name, param2, orientation (facing/climbs/along/axis/attach), color, "
		.. "light, metadata fields and inventory.",
	parameters = {
		type = "object",
		properties = {pos = S.pos()},
		required = {"pos"},
	},
	func = function(playername, args)
		local pos = util.pos(args.pos)
		core.load_area(pos)
		return node_info(pos)
	end,
})

llm.register_tool("get_area", {
	description = "Read all nodes in a box (max " .. MAX_AREA .. " nodes). Returns a palette (oriented nodes get one "
		.. "entry per orientation, e.g. 'stairs:stair_wood climbs=north') and, per y layer, "
		.. "one row per z from minp.z (south edge) to maxp.z (north edge), labelled 'z=<value>:'; "
		.. "each row lists x from minp.x to maxp.x as run-length 'paletteIndex*count' entries separated by spaces.",
	parameters = {
		type = "object",
		properties = {pos1 = S.pos("corner 1"), pos2 = S.pos("corner 2")},
		required = {"pos1", "pos2"},
	},
	func = function(playername, args)
		local minp, maxp = vector.sort(util.pos(args.pos1, "pos1"), util.pos(args.pos2, "pos2"))
		local volume = util.volume(minp, maxp)
		if volume > MAX_AREA then
			util.fail("area too large: %d nodes (max %d)", volume, MAX_AREA)
		end
		local manip = core.get_voxel_manip()
		local e1, e2 = manip:read_from_map(minp, maxp)
		local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
		local data = manip:get_data()
		local p2data = manip:get_param2_data()

		-- one palette entry per node and orientation ("stairs:stair_wood climbs=north")
		local palette, index, labels = {}, {}, {}
		local label = llm.rotation.label
		local function pal(cid, param2)
			local by_p2 = labels[cid]
			if not by_p2 then
				by_p2 = {name = core.get_name_from_content_id(cid)}
				labels[cid] = by_p2
			end
			local key = by_p2[param2]
			if key == nil then
				local l = label(by_p2.name, param2)
				key = l and (by_p2.name .. " " .. l) or by_p2.name
				local c = llm.color.name(by_p2.name, param2)
				if c then key = key .. " color=" .. c end
				by_p2[param2] = key
			end
			local i = index[key]
			if not i then
				palette[#palette + 1] = key
				i = #palette - 1
				index[key] = i
			end
			return i
		end

		local layers = {}
		for y = minp.y, maxp.y do
			local rows = {}
			for z = minp.z, maxp.z do
				local runs = {}
				local last, count = nil, 0
				for x = minp.x, maxp.x do
					local vi = area:index(x, y, z)
					local p = pal(data[vi], p2data[vi])
					if p == last then
						count = count + 1
					else
						if last then runs[#runs + 1] = last .. "*" .. count end
						last, count = p, 1
					end
				end
				runs[#runs + 1] = last .. "*" .. count
				local side = z == minp.z and z ~= maxp.z and " (south edge)"
					or z == maxp.z and z ~= minp.z and " (north edge)" or ""
				rows[#rows + 1] = "z=" .. z .. side .. ": " .. table.concat(runs, " ")
			end
			layers[#layers + 1] = {y = y, rows = rows}
		end
		return {minp = util.pos_table(minp), maxp = util.pos_table(maxp), palette = palette, layers = layers}
	end,
})

-- top-most walkable (or liquid) node in a column of voxelmanip data
local surface_cache = {} -- cid -> name if solid/liquid, false otherwise
local function column_top(data, area, x, z, ymin, ymax)
	for y = ymax, ymin, -1 do
		local cid = data[area:index(x, y, z)]
		local name = surface_cache[cid]
		if name == nil then
			name = core.get_name_from_content_id(cid)
			local def = core.registered_nodes[name]
			if not (def and (def.walkable or def.liquidtype ~= "none")) then
				name = false
			end
			surface_cache[cid] = name
		end
		if name then
			return y, name
		end
	end
end

local function default_y_range(playername, args)
	local player = core.get_player_by_name(playername)
	local py = player and math.floor(player:get_pos().y + 0.5) or 0
	local ymin = util.int(args.y_min, "y_min", py - 48)
	local ymax = util.int(args.y_max, "y_max", py + 48)
	if ymax < ymin then ymin, ymax = ymax, ymin end
	if ymax - ymin > 256 then util.fail("y range too large (max 256)") end
	return ymin, ymax
end

llm.register_tool("get_surface_height", {
	description = "Find the highest solid (walkable) or liquid node in the column x,z. "
		.. "Searches y_min..y_max (default player y +-48). Build on top at y+1.",
	parameters = {
		type = "object",
		properties = {
			x = {type = "integer"}, z = {type = "integer"},
			y_min = {type = "integer"}, y_max = {type = "integer"},
		},
		required = {"x", "z"},
	},
	func = function(playername, args)
		local x, z = util.int(args.x, "x"), util.int(args.z, "z")
		local ymin, ymax = default_y_range(playername, args)
		local manip = core.get_voxel_manip()
		local e1, e2 = manip:read_from_map({x = x, y = ymin, z = z}, {x = x, y = ymax, z = z})
		local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
		local y, name = column_top(manip:get_data(), area, x, z, ymin, ymax)
		if not y then
			return "no solid node found between y=" .. ymin .. " and y=" .. ymax
		end
		return {x = x, y = y, z = z, name = name}
	end,
})

llm.register_tool("get_heightmap", {
	description = "Terrain overview: for every x,z column in the rectangle (max " .. MAX_HEIGHTMAP .. "x"
		.. MAX_HEIGHTMAP .. ") the y of the highest solid or liquid node and its palette index. "
		.. "One row per z, labelled 'z=<value>:', from the south edge (lowest z) to the north edge (highest z). "
		.. "Each row lists runs of equal columns with their x range: 'x500-503:4/0' = columns x=500 to 503 "
		.. "have their top node at y=4, palette entry 0; 'x504:-' = nothing found. Build on top at y+1. "
		.. "y_lowest/y_highest give the range of the whole rectangle.",
	parameters = {
		type = "object",
		properties = {
			x1 = {type = "integer"}, z1 = {type = "integer"},
			x2 = {type = "integer"}, z2 = {type = "integer"},
			y_min = {type = "integer", description = "default player y - 48"},
			y_max = {type = "integer", description = "default player y + 48"},
		},
		required = {"x1", "z1", "x2", "z2"},
	},
	func = function(playername, args)
		local x1, x2 = util.int(args.x1, "x1"), util.int(args.x2, "x2")
		local z1, z2 = util.int(args.z1, "z1"), util.int(args.z2, "z2")
		if x2 < x1 then x1, x2 = x2, x1 end
		if z2 < z1 then z1, z2 = z2, z1 end
		if x2 - x1 + 1 > MAX_HEIGHTMAP or z2 - z1 + 1 > MAX_HEIGHTMAP then
			util.fail("rectangle too large (max %dx%d)", MAX_HEIGHTMAP, MAX_HEIGHTMAP)
		end
		local ymin, ymax = default_y_range(playername, args)
		local manip = core.get_voxel_manip()
		local e1, e2 = manip:read_from_map({x = x1, y = ymin, z = z1}, {x = x2, y = ymax, z = z2})
		local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
		local data = manip:get_data()

		local palette, index = {}, {}
		local rows, lowest, highest = {}, nil, nil
		for z = z1, z2 do
			-- runs of columns with the same top y and node, written with their x range
			local runs = {}
			local run_x, run_key
			local function flush(last_x)
				if run_key then
					local xs = run_x == last_x and ("x" .. run_x) or ("x" .. run_x .. "-" .. last_x)
					runs[#runs + 1] = xs .. ":" .. run_key
				end
			end
			for x = x1, x2 do
				local y, name = column_top(data, area, x, z, ymin, ymax)
				local key = "-"
				if y then
					local i = index[name]
					if not i then
						palette[#palette + 1] = name
						i = #palette - 1
						index[name] = i
					end
					key = y .. "/" .. i
					if not lowest or y < lowest then lowest = y end
					if not highest or y > highest then highest = y end
				end
				if key ~= run_key then
					flush(x - 1)
					run_x, run_key = x, key
				end
			end
			flush(x2)
			local side = z == z1 and z ~= z2 and " (south edge)" or z == z2 and z ~= z1 and " (north edge)" or ""
			rows[#rows + 1] = "z=" .. z .. side .. ": " .. table.concat(runs, " ")
		end
		return {x1 = x1, z1 = z1, x2 = x2, z2 = z2, y_lowest = lowest, y_highest = highest, palette = palette,
			rows = rows}
	end,
})

llm.register_tool("find_nodes", {
	description = "Find positions of given node names (or groups like 'group:wood') inside a box. "
		.. "Returns counts and up to 'limit' positions (default 100).",
	parameters = {
		type = "object",
		properties = {
			pos1 = S.pos("corner 1"), pos2 = S.pos("corner 2"),
			nodenames = {type = "array", items = {type = "string"}},
			limit = {type = "integer"},
		},
		required = {"pos1", "pos2", "nodenames"},
	},
	func = function(playername, args)
		local minp, maxp = vector.sort(util.pos(args.pos1, "pos1"), util.pos(args.pos2, "pos2"))
		if util.volume(minp, maxp) > 4000000 then util.fail("area too large (max 4000000 nodes)") end
		local names = args.nodenames
		if type(names) == "string" then names = {names} end
		if type(names) ~= "table" or #names == 0 then util.fail("'nodenames' must be a non-empty list") end
		local limit = util.int(args.limit, "limit", 100, 0, 1000)
		core.load_area(minp, maxp)
		local positions, counts = core.find_nodes_in_area(minp, maxp, names)
		local list = {}
		for i = 1, math.min(limit, #positions) do
			list[i] = util.pos_table(positions[i])
		end
		return {total = #positions, counts = counts, positions = list}
	end,
})

local function list_registered(registry, args, with_type)
	local filter = type(args.filter) == "string" and args.filter:lower() or nil
	local mod = type(args.mod) == "string" and args.mod or nil
	local limit = util.int(args.limit, "limit", 100, 1, 500)
	local offset = util.int(args.offset, "offset", 0, 0)
	local names = {}
	for name, def in pairs(registry) do
		local ok = name ~= "" and name ~= "air" and name ~= "ignore"
			and not (def.groups and def.groups.not_in_creative_inventory and not args.include_hidden)
		if ok and mod and name:sub(1, #mod + 1) ~= mod .. ":" then ok = false end
		if ok and filter then
			local desc = (def.description or ""):lower()
			ok = name:lower():find(filter, 1, true) or desc:find(filter, 1, true)
		end
		if ok then names[#names + 1] = name end
	end
	table.sort(names)
	local res = {}
	for i = offset + 1, math.min(#names, offset + limit) do
		local def = registry[names[i]]
		local desc = (def.description or ""):gsub("\n.*", "")
		desc = core.strip_colors and core.strip_colors(desc) or desc
		res[#res + 1] = names[i] .. (with_type and (" [" .. def.type .. "]") or "") .. " - " .. desc
	end
	return {total = #names, offset = offset, items = res}
end

local list_params = {
	type = "object",
	properties = {
		filter = {type = "string", description = "case-insensitive substring of name or description"},
		mod = {type = "string", description = "only nodes from this mod, e.g. default"},
		limit = {type = "integer", description = "default 100, max 500"},
		offset = {type = "integer", description = "for paging"},
		include_hidden = {type = "boolean", description = "include nodes hidden from the creative inventory"},
	},
}

llm.register_tool("list_nodes", {
	description = "List registered nodes (blocks) as 'name - description', sorted, with paging and filters.",
	parameters = list_params,
	func = function(playername, args)
		return list_registered(core.registered_nodes, args, false)
	end,
})

llm.register_tool("search_items", {
	description = "Search all registered items (nodes, craftitems, tools) by name or description.",
	parameters = list_params,
	func = function(playername, args)
		return list_registered(core.registered_items, args, true)
	end,
})

llm.register_tool("list_mods", {
	description = "List all loaded mods and the current game.",
	func = function()
		local mods = core.get_modnames()
		table.sort(mods)
		local game = core.get_game_info and core.get_game_info()
		return {game = game and game.id, mods = mods}
	end,
})

llm.register_tool("get_node_def", {
	description = "Get the definition of a node: description, drawtype, walkable, groups, light, paramtype2, "
		.. "how to orient it, whether it can be colored (color), and its footprint: the nodes its shape reaches into besides its own position "
		.. "(sofas, beds, tall lamps; per orientation), which must stay free.",
	parameters = {
		type = "object",
		properties = {name = S.node()},
		required = {"name"},
	},
	func = function(playername, args)
		local name = util.node_name(args.name)
		local def = core.registered_nodes[name]
		return {
			name = name,
			description = def.description,
			drawtype = def.drawtype,
			walkable = def.walkable,
			climbable = def.climbable or nil,
			buildable_to = def.buildable_to or nil,
			liquidtype = def.liquidtype ~= "none" and def.liquidtype or nil,
			light_source = (def.light_source or 0) > 0 and def.light_source or nil,
			sunlight_propagates = def.sunlight_propagates or nil,
			paramtype2 = def.paramtype2,
			orientation = llm.rotation.hint(name),
			color = llm.color.hint(name),
			footprint = llm.footprint.describe(name),
			groups = def.groups,
			has_on_construct = def.on_construct and true or nil,
		}
	end,
})
