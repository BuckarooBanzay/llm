-- World-modifying tools (all respect protection and are undoable)
local util = llm.util
local S = llm.schema

local MAX_LIST = 4096

local rotation = llm.rotation

-- write a list via set_list after completing torch/sign/ladder attachments; world lookups for neighbours
-- see the nodes of the same list first
local function set_list_attached(playername, list, notes, label)
	local planned = {}
	for _, n in ipairs(list) do planned[core.hash_node_position(n.pos)] = n.name end
	local warnings = rotation.fix_attachments(list, function(pos)
		local name = planned[core.hash_node_position(pos)]
		if name then return name end
		local node = core.get_node_or_nil(pos)
		return node and node.name
	end)
	local res = llm.vm.set_list(playername, list, {label = label})
	if warnings then
		res.warnings = rotation.add_warnings({warnings = warnings}, res.warnings).warnings
	end
	res.notes = rotation.notes_list(notes)
	if #list == 1 and list[1].name then
		res.placed = list[1].name
		res.orientation = rotation.describe(list[1].name, list[1].param2)
		res.occupies = llm.footprint.area(list[1].name, list[1].param2, list[1].pos)
		res.oriented = nil
	end
	return res
end

local ROUTED_NOTE = "doors, beds and similar items were placed with place_item (only facing is used)"

local function with_notes(res, notes)
	if type(res) == "table" then res.notes = rotation.notes_list(notes) end
	return res
end

local function box_args(args)
	return util.pos(args.pos1, "pos1"), util.pos(args.pos2, "pos2")
end

llm.register_tool("set_node", {
	description = "Place a single node (runs the node's on_construct, e.g. for chests or furnaces). Torches, "
		.. "signs and ladders without attach hang on a neighbouring solid node automatically. Doors, beds and "
		.. "similar items (e.g. doors:door_wood) go through place_item automatically.",
	parameters = {
		type = "object",
		properties = llm.rotation.schema_props({
			pos = S.pos(),
			name = S.node(),
			param2 = {type = "integer", description = "raw param2, default 0 (prefer facing/climbs/along/axis/attach)"},
		}),
		required = {"pos", "name"},
	},
	func = function(playername, args)
		local pos = util.pos(args.pos)
		local item = llm.place.routed(args.name)
		if item then
			local results = llm.place.place_list(playername, {
				llm.place.entry(util.get_player(playername), pos, item, args.facing, nil, args.color),
			})
			results[1].note = ROUTED_NOTE
			return results[1]
		end
		local notes = {}
		local name, param2, auto = rotation.resolve(util.build_node(args.name), args, notes)
		core.load_area(vector.subtract(pos, 1), vector.add(pos, 1))
		return set_list_attached(playername, {
			{pos = pos, name = name, param2 = param2, auto = auto},
		}, notes, "set_node")
	end,
})

llm.register_tool("set_nodes", {
	description = "Place many individual nodes at once (max " .. MAX_LIST .. "). Prefer fill_area, "
		.. "build_layers or the shape tools for regular structures. Doors, beds and similar items are placed "
		.. "with place_item after the other nodes.",
	parameters = {
		type = "object",
		properties = {
			nodes = {
				type = "array",
				items = {
					type = "object",
					properties = llm.rotation.schema_props({
						x = {type = "integer"}, y = {type = "integer"}, z = {type = "integer"},
						name = S.node(),
						param2 = {type = "integer"},
					}),
					required = {"x", "y", "z", "name"},
				},
			},
		},
		required = {"nodes"},
	},
	func = function(playername, args)
		if type(args.nodes) ~= "table" then util.fail("'nodes' must be a list") end
		if #args.nodes > MAX_LIST then util.fail("too many nodes (max %d)", MAX_LIST) end
		local list, items, notes = {}, {}, {}
		for i, n in ipairs(args.nodes) do
			local argname = "nodes[" .. i .. "]"
			local pos = util.pos(n.pos or n, argname)
			local item = llm.place.routed(n.name)
			if item then
				items[#items + 1] = llm.place.entry(util.get_player(playername), pos, item, n.facing, argname, n.color)
			else
				local name, param2, auto = rotation.resolve(util.build_node(n.name, argname .. ".name"), n, notes)
				list[#list + 1] = {pos = pos, name = name, param2 = param2, auto = auto}
			end
		end
		local res = #list > 0 and set_list_attached(playername, list, notes, "set_nodes") or {changed = 0}
		-- items after the nodes: doors and beds need their walls and floors
		if #items > 0 then
			res.items = llm.place.place_list(playername, items)
			res.items_note = ROUTED_NOTE
		end
		return res
	end,
})

llm.register_tool("fill_area", {
	description = "Fill a box (inclusive corners) with one node. With hollow=true only the outer shell "
		.. "(floor, ceiling and walls) is placed and the inside is left untouched.",
	parameters = {
		type = "object",
		properties = llm.rotation.schema_props({
			pos1 = S.pos("corner 1"), pos2 = S.pos("corner 2"),
			name = S.node(),
			param2 = {type = "integer"},
			hollow = {type = "boolean"},
		}),
		required = {"pos1", "pos2", "name"},
	},
	func = function(playername, args)
		local p1, p2 = box_args(args)
		local notes = {}
		local name, param2 = rotation.resolve(util.build_node(args.name), args, notes)
		local minp, maxp = vector.sort(p1, p2)
		local hollow = args.hollow == true
		return with_notes(llm.vm.write(playername, minp, maxp, function(x, y, z)
			if hollow and x > minp.x and x < maxp.x and y > minp.y and y < maxp.y and z > minp.z and z < maxp.z then
				return nil
			end
			return name, param2
		end, {label = "fill_area"}), notes)
	end,
})

llm.register_tool("remove_area", {
	description = "Replace everything in a box with air.",
	parameters = {
		type = "object",
		properties = {pos1 = S.pos("corner 1"), pos2 = S.pos("corner 2")},
		required = {"pos1", "pos2"},
	},
	func = function(playername, args)
		local p1, p2 = box_args(args)
		return llm.vm.write(playername, p1, p2, function() return "air" end, {label = "remove_area"})
	end,
})

llm.register_tool("replace_in_area", {
	description = "Replace all nodes of one type with another inside a box (rotation is kept).",
	parameters = {
		type = "object",
		properties = {
			pos1 = S.pos("corner 1"), pos2 = S.pos("corner 2"),
			from = S.node("node to replace"),
			to = S.node("replacement node"),
		},
		required = {"pos1", "pos2", "from", "to"},
	},
	func = function(playername, args)
		local p1, p2 = box_args(args)
		local from_cid = llm.vm.get_cid(util.node_name(args.from, "from"))
		local to = util.build_node(args.to, "to")
		return llm.vm.write(playername, p1, p2, function(x, y, z, cid, param2)
			if cid == from_cid then
				return to, param2
			end
		end, {label = "replace_in_area"})
	end,
})

llm.register_tool("build_layers", {
	description = "Build a structure from an ASCII blueprint. 'layers' is a list of horizontal layers from bottom "
		.. "(y = origin.y) upwards; each layer is a list of row strings, row i is z = origin.z + i - 1, "
		.. "character j is x = origin.x + j - 1. 'palette' maps single characters to node names "
		.. "(or an object {name, climbs, upside_down, along, facing, axis, attach, color, param2} for oriented "
		.. "or colored nodes: "
		.. "stairs climbs, gates/panes along, torches attach). "
		.. "'.' and ' ' leave the node unchanged; map a character to 'air' to clear.",
	parameters = {
		type = "object",
		properties = {
			origin = S.pos("minimum corner (x, y, z)"),
			palette = {
				type = "object",
				description = "character -> node name, e.g. {\"#\": \"default:cobble\", \"G\": \"default:glass\"}",
				additionalProperties = {anyOf = {
					{type = "string"},
					{type = "object", properties = llm.rotation.schema_props({name = S.node(), param2 = {type = "integer"}}),
						required = {"name"}},
				}},
			},
			layers = {
				type = "array",
				items = {type = "array", items = {type = "string"}},
			},
		},
		required = {"origin", "palette", "layers"},
	},
	func = function(playername, args)
		local origin = util.pos(args.origin, "origin")
		if type(args.palette) ~= "table" then util.fail("'palette' must be an object") end
		if type(args.layers) ~= "table" or #args.layers == 0 then util.fail("'layers' must be a non-empty list") end

		local palette, notes = {}, {}
		for ch, v in pairs(args.palette) do
			if type(ch) ~= "string" or #ch ~= 1 then util.fail("palette keys must be single characters") end
			if type(v) == "table" then
				local name = util.build_node(v.name or v[1], "palette['" .. ch .. "']")
				local spec = {param2 = v.param2 or v[2], facing = v.facing, climbs = v.climbs, along = v.along,
					upside_down = v.upside_down, axis = v.axis, attach = v.attach, color = v.color}
				palette[ch] = {rotation.resolve(name, spec, notes)}
			else
				palette[ch] = {rotation.resolve(util.build_node(v), {}, notes)}
			end
		end

		local width, depth = 0, 0
		for li, layer in ipairs(args.layers) do
			if type(layer) == "string" then
				layer = layer:split("\n", true)
				args.layers[li] = layer
			end
			depth = math.max(depth, #layer)
			for _, row in ipairs(layer) do
				width = math.max(width, #row)
			end
		end
		if width == 0 then return "empty blueprint" end
		for _, layer in ipairs(args.layers) do
			for _, row in ipairs(layer) do
				for ch in row:gmatch(".") do
					if ch ~= "." and ch ~= " " and not palette[ch] then
						util.fail("character '%s' is not in the palette", ch)
					end
				end
			end
		end

		local maxp = vector.new(origin.x + width - 1, origin.y + #args.layers - 1, origin.z + depth - 1)
		local function entry_at(x, y, z)
			local row = args.layers[y - origin.y + 1] and args.layers[y - origin.y + 1][z - origin.z + 1]
			return row and palette[row:sub(x - origin.x + 1, x - origin.x + 1)]
		end

		-- torches, signs, ladders: pick or check their support against the blueprint and the world
		local wallmounted = {}
		for _, e in pairs(palette) do
			if rotation.is_wallmounted(e[1]) then wallmounted[e] = true end
		end
		local override, warnings = {}, nil
		if next(wallmounted) then
			local list = {}
			for y = origin.y, maxp.y do
				for z = origin.z, maxp.z do
					for x = origin.x, maxp.x do
						local e = entry_at(x, y, z)
						if e and wallmounted[e] then
							list[#list + 1] = {pos = vector.new(x, y, z), name = e[1], param2 = e[2], auto = e[3]}
						end
					end
				end
			end
			core.load_area(vector.subtract(origin, 1), vector.add(maxp, 1))
			warnings = rotation.fix_attachments(list, function(pos)
				local e = entry_at(pos.x, pos.y, pos.z)
				if e then return e[1] end
				local node = core.get_node_or_nil(pos)
				return node and node.name
			end)
			for _, n in ipairs(list) do
				override[core.hash_node_position(n.pos)] = {n.name, n.param2}
			end
		end

		local has_override = next(override) ~= nil
		local res = with_notes(llm.vm.write(playername, origin, maxp, function(x, y, z)
			local entry = has_override and override[core.hash_node_position(vector.new(x, y, z))] or entry_at(x, y, z)
			if entry then
				return entry[1], entry[2]
			end
		end, {label = "build_layers"}), notes)
		if warnings then
			res.warnings = rotation.add_warnings({warnings = warnings}, res.warnings).warnings
		end
		return res
	end,
})

llm.register_tool("teleport_player", {
	description = "Teleport the calling player to a position (feet position).",
	parameters = {
		type = "object",
		properties = {pos = S.pos()},
		required = {"pos"},
	},
	func = function(playername, args)
		local player = util.get_player(playername)
		local pos = util.pos(args.pos)
		player:set_pos(pos)
		return "teleported to " .. core.pos_to_string(pos)
	end,
})
