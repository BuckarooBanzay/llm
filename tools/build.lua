-- World-modifying tools (all respect protection and are undoable)
local util = llm.util
local S = llm.schema

local MAX_LIST = 4096

local function box_args(args)
	return util.pos(args.pos1, "pos1"), util.pos(args.pos2, "pos2")
end

llm.register_tool("set_node", {
	description = "Place a single node (runs the node's on_construct, e.g. for chests or furnaces).",
	parameters = {
		type = "object",
		properties = llm.rotation.schema_props({
			pos = S.pos(),
			name = S.node(),
			param2 = {type = "integer", description = "raw param2, default 0 (prefer facing/axis/attach)"},
		}),
		required = {"pos", "name"},
	},
	func = function(playername, args)
		local pos = util.pos(args.pos)
		local name = util.node_name(args.name)
		core.load_area(pos)
		return llm.vm.set_list(playername, {
			{pos = pos, name = name, param2 = llm.rotation.param2(name, args)},
		}, {label = "set_node"})
	end,
})

llm.register_tool("set_nodes", {
	description = "Place many individual nodes at once (max " .. MAX_LIST .. "). Prefer fill_area, "
		.. "build_layers or the shape tools for regular structures.",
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
		local list = {}
		for i, n in ipairs(args.nodes) do
			local name = util.node_name(n.name, "nodes[" .. i .. "].name")
			list[i] = {
				pos = util.pos(n.pos or n, "nodes[" .. i .. "]"),
				name = name,
				param2 = llm.rotation.param2(name, n),
			}
		end
		return llm.vm.set_list(playername, list, {label = "set_nodes"})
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
		local name = util.node_name(args.name)
		local param2 = llm.rotation.param2(name, args)
		local minp, maxp = vector.sort(p1, p2)
		local hollow = args.hollow == true
		return llm.vm.write(playername, minp, maxp, function(x, y, z)
			if hollow and x > minp.x and x < maxp.x and y > minp.y and y < maxp.y and z > minp.z and z < maxp.z then
				return nil
			end
			return name, param2
		end, {label = "fill_area"})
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
		local to = util.node_name(args.to, "to")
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
		.. "(or an object {name, facing, upside_down, axis, attach, param2} for oriented nodes like stairs). "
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

		local palette = {}
		for ch, v in pairs(args.palette) do
			if type(ch) ~= "string" or #ch ~= 1 then util.fail("palette keys must be single characters") end
			if type(v) == "table" then
				local name = util.node_name(v.name or v[1], "palette['" .. ch .. "']")
				local spec = {param2 = v.param2 or v[2], facing = v.facing, upside_down = v.upside_down,
					axis = v.axis, attach = v.attach}
				palette[ch] = {name, llm.rotation.param2(name, spec)}
			else
				palette[ch] = {util.node_name(v), 0}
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
		return llm.vm.write(playername, origin, maxp, function(x, y, z)
			local row = args.layers[y - origin.y + 1][z - origin.z + 1]
			if not row then return nil end
			local entry = palette[row:sub(x - origin.x + 1, x - origin.x + 1)]
			if entry then
				return entry[1], entry[2]
			end
		end, {label = "build_layers"})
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
