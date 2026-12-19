-- Geometric primitives
local util = llm.util
local S = llm.schema

local function shape_props(extra)
	local props = {name = S.node(), hollow = {type = "boolean", description = "only the outer shell"}}
	for k, v in pairs(extra) do props[k] = v end
	return props
end

local function r_inside(r) return (r + 0.5) * (r + 0.5) end
local function r_hollow(r) return (r - 0.5) * (r - 0.5) end

local function ball(playername, args, label, upper_only)
	local c = util.pos(args.center, "center")
	local r = util.int(args.radius, "radius", nil, 1, 100)
	local name = util.build_node(args.name)
	local hollow = args.hollow == true
	local outer, inner = r_inside(r), r_hollow(r)
	local miny = upper_only and c.y or c.y - r
	return llm.vm.write(playername, vector.new(c.x - r, miny, c.z - r), vector.add(c, r), function(x, y, z)
		local dx, dy, dz = x - c.x, y - c.y, z - c.z
		local d2 = dx * dx + dy * dy + dz * dz
		if d2 <= outer and (not hollow or d2 > inner) then
			return name
		end
	end, {label = label})
end

llm.register_tool("sphere", {
	description = "Build a sphere (solid or hollow) around a center.",
	parameters = {
		type = "object",
		properties = shape_props({center = S.pos(), radius = {type = "integer"}}),
		required = {"center", "radius", "name"},
	},
	func = function(playername, args) return ball(playername, args, "sphere", false) end,
})

llm.register_tool("dome", {
	description = "Build the upper half of a sphere (dome) whose base circle is at center.y.",
	parameters = {
		type = "object",
		properties = shape_props({center = S.pos(), radius = {type = "integer"}}),
		required = {"center", "radius", "name"},
	},
	func = function(playername, args) return ball(playername, args, "dome", true) end,
})

llm.register_tool("cylinder", {
	description = "Build a cylinder starting at 'base' (center of one end) extending 'height' nodes along "
		.. "the positive axis (default y). hollow=true builds a tube without caps.",
	parameters = {
		type = "object",
		properties = shape_props({
			base = S.pos(), radius = {type = "integer"}, height = {type = "integer"},
			axis = {type = "string", enum = {"x", "y", "z"}},
		}),
		required = {"base", "radius", "height", "name"},
	},
	func = function(playername, args)
		local b = util.pos(args.base, "base")
		local r = util.int(args.radius, "radius", nil, 0, 100)
		local h = util.int(args.height, "height", nil, 1, 256)
		local axis = args.axis or "y"
		if axis ~= "x" and axis ~= "y" and axis ~= "z" then util.fail("axis must be x, y or z") end
		local name = util.build_node(args.name)
		local hollow = args.hollow == true
		local outer, inner = r_inside(r), r_hollow(r)
		local a1, a2 -- the two axes of the circle
		if axis == "x" then a1, a2 = "y", "z" elseif axis == "y" then a1, a2 = "x", "z" else a1, a2 = "x", "y" end
		local minp, maxp = vector.copy(b), vector.copy(b)
		minp[a1], maxp[a1] = b[a1] - r, b[a1] + r
		minp[a2], maxp[a2] = b[a2] - r, b[a2] + r
		maxp[axis] = b[axis] + h - 1
		local p = {}
		return llm.vm.write(playername, minp, maxp, function(x, y, z)
			p.x, p.y, p.z = x, y, z
			local d1, d2 = p[a1] - b[a1], p[a2] - b[a2]
			local dist = d1 * d1 + d2 * d2
			if dist <= outer and (not hollow or r == 0 or dist > inner) then
				return name
			end
		end, {label = "cylinder"})
	end,
})

local function bresenham(p1, p2)
	local points = {}
	local x, y, z = p1.x, p1.y, p1.z
	local dx, dy, dz = math.abs(p2.x - x), math.abs(p2.y - y), math.abs(p2.z - z)
	local sx = p2.x > x and 1 or -1
	local sy = p2.y > y and 1 or -1
	local sz = p2.z > z and 1 or -1
	points[1] = vector.new(x, y, z)
	if dx >= dy and dx >= dz then
		local e1, e2 = 2 * dy - dx, 2 * dz - dx
		for _ = 1, dx do
			x = x + sx
			if e1 > 0 then y = y + sy; e1 = e1 - 2 * dx end
			if e2 > 0 then z = z + sz; e2 = e2 - 2 * dx end
			e1, e2 = e1 + 2 * dy, e2 + 2 * dz
			points[#points + 1] = vector.new(x, y, z)
		end
	elseif dy >= dx and dy >= dz then
		local e1, e2 = 2 * dx - dy, 2 * dz - dy
		for _ = 1, dy do
			y = y + sy
			if e1 > 0 then x = x + sx; e1 = e1 - 2 * dy end
			if e2 > 0 then z = z + sz; e2 = e2 - 2 * dy end
			e1, e2 = e1 + 2 * dx, e2 + 2 * dz
			points[#points + 1] = vector.new(x, y, z)
		end
	else
		local e1, e2 = 2 * dy - dz, 2 * dx - dz
		for _ = 1, dz do
			z = z + sz
			if e1 > 0 then y = y + sy; e1 = e1 - 2 * dz end
			if e2 > 0 then x = x + sx; e2 = e2 - 2 * dz end
			e1, e2 = e1 + 2 * dy, e2 + 2 * dx
			points[#points + 1] = vector.new(x, y, z)
		end
	end
	return points
end
util.bresenham = bresenham

llm.register_tool("line", {
	description = "Build a straight line between two points (e.g. beams, rails, diagonal supports).",
	parameters = {
		type = "object",
		properties = llm.rotation.schema_props({
			pos1 = S.pos("start"), pos2 = S.pos("end"), name = S.node(),
			thickness = {type = "integer", description = "width of the line, default 1"},
			param2 = {type = "integer"},
		}),
		required = {"pos1", "pos2", "name"},
	},
	func = function(playername, args)
		local p1, p2 = util.pos(args.pos1, "pos1"), util.pos(args.pos2, "pos2")
		local notes = {}
		local name, param2 = llm.rotation.resolve(util.build_node(args.name), args, notes)
		local t = util.int(args.thickness, "thickness", 1, 1, 9)
		local lo, hi = -math.floor((t - 1) / 2), math.ceil((t - 1) / 2)
		local set, list = {}, {}
		for _, p in ipairs(bresenham(p1, p2)) do
			for dx = lo, hi do
				for dy = lo, hi do
					for dz = lo, hi do
						local q = vector.new(p.x + dx, p.y + dy, p.z + dz)
						local h = core.hash_node_position(q)
						if not set[h] then
							set[h] = true
							list[#list + 1] = {pos = q, name = name, param2 = param2}
						end
					end
				end
			end
		end
		if #list > llm.config().max_volume then
			util.fail("line too long (%d nodes)", #list)
		end
		local res = llm.vm.set_list(playername, list, {label = "line"})
		res.notes = llm.rotation.notes_list(notes)
		return res
	end,
})

llm.register_tool("pyramid", {
	description = "Build a stepped pyramid. Base is a square of side 2*radius+1 centered on base_center, "
		.. "height radius+1.",
	parameters = {
		type = "object",
		properties = shape_props({base_center = S.pos(), radius = {type = "integer"}}),
		required = {"base_center", "radius", "name"},
	},
	func = function(playername, args)
		local c = util.pos(args.base_center, "base_center")
		local r = util.int(args.radius, "radius", nil, 0, 100)
		local name = util.build_node(args.name)
		local hollow = args.hollow == true
		local minp = vector.new(c.x - r, c.y, c.z - r)
		local maxp = vector.new(c.x + r, c.y + r, c.z + r)
		return llm.vm.write(playername, minp, maxp, function(x, y, z)
			local hw = r - (y - c.y)
			local d = math.max(math.abs(x - c.x), math.abs(z - c.z))
			if d <= hw and (not hollow or d == hw) then
				return name
			end
		end, {label = "pyramid"})
	end,
})

llm.register_tool("walls", {
	description = "Build the four vertical walls of a box (no floor or ceiling). Leave gaps for doors/windows "
		.. "afterwards with remove_area or set_node.",
	parameters = {
		type = "object",
		properties = {pos1 = S.pos("corner 1"), pos2 = S.pos("corner 2"), name = S.node()},
		required = {"pos1", "pos2", "name"},
	},
	func = function(playername, args)
		local minp, maxp = vector.sort(util.pos(args.pos1, "pos1"), util.pos(args.pos2, "pos2"))
		local name = util.build_node(args.name)
		return llm.vm.write(playername, minp, maxp, function(x, y, z)
			if x == minp.x or x == maxp.x or z == minp.z or z == maxp.z then
				return name
			end
		end, {label = "walls"})
	end,
})

-- find a matching stair (and full block) for a material
local function stair_for(name, explicit)
	if explicit then
		return util.build_node(explicit, "stair")
	end
	if name:find("^stairs:stair_") then
		return name
	end
	local sub = name:match(":(.+)$")
	local candidate = sub and "stairs:stair_" .. sub
	if candidate and core.registered_nodes[candidate] then
		return candidate
	end
	-- other naming schemes (moreblocks, mcl_stairs...), matched by craft recipe
	return llm.palette.stair_for(name)
end

-- stair param2 for an ascent direction
local ASCEND = {["+z"] = 0, ["+x"] = 1, ["-z"] = 2, ["-x"] = 3}

llm.register_tool("roof", {
	description = "Build a roof over the rectangle pos1..pos2 (x/z), starting at the lower y of the two. "
		.. "style gable (ridge along 'axis', default the longer side), hip or flat. Uses matching stairs "
		.. "(e.g. default:wood -> stairs:stair_wood) when available. fill_gables=true also fills the "
		.. "triangular end walls of a gable roof.",
	parameters = {
		type = "object",
		properties = {
			pos1 = S.pos("corner 1"), pos2 = S.pos("corner 2"),
			name = S.node("full block material"),
			stair = S.node("optional stair node to use for slopes"),
			style = {type = "string", enum = {"gable", "hip", "flat"}},
			axis = {type = "string", enum = {"x", "z"}, description = "ridge direction for gable"},
			fill_gables = {type = "boolean"},
		},
		required = {"pos1", "pos2", "name"},
	},
	func = function(playername, args)
		local minp, maxp = vector.sort(util.pos(args.pos1, "pos1"), util.pos(args.pos2, "pos2"))
		local base = minp.y
		local block = util.build_node(args.name)
		local stair = stair_for(block, args.stair)
		if block == stair then
			local slab = "stairs:slab_" .. block:sub(#"stairs:stair_" + 1)
			block = core.registered_nodes[slab] and slab or block
		end
		local style = args.style or "gable"
		local sx, sz = maxp.x - minp.x + 1, maxp.z - minp.z + 1
		local axis = args.axis or (sx >= sz and "x" or "z")

		-- returns height offset and ascent direction (nil = ridge/flat)
		local column
		if style == "flat" then
			column = function() return 0 end
		elseif style == "gable" then
			if axis == "x" then
				column = function(x, z)
					local a, b = z - minp.z, maxp.z - z
					if a < b then return a, "+z" elseif b < a then return b, "-z" end
					return a
				end
			else
				column = function(x, z)
					local a, b = x - minp.x, maxp.x - x
					if a < b then return a, "+x" elseif b < a then return b, "-x" end
					return a
				end
			end
		elseif style == "hip" then
			column = function(x, z)
				local ax, bx = x - minp.x, maxp.x - x
				local az, bz = z - minp.z, maxp.z - z
				local dx, dz = math.min(ax, bx), math.min(az, bz)
				if dx < dz or (dx == dz and ax ~= bx) then
					-- slope along x (diagonal hip lines use the x slope)
					if ax < bx then return dx, "+x" elseif bx < ax then return dx, "-x" end
					return dx
				end
				if az < bz then return dz, "+z" elseif bz < az then return dz, "-z" end
				return dz
			end
		else
			util.fail("style must be gable, hip or flat")
		end

		local top = 0
		for x = minp.x, maxp.x do
			for z = minp.z, maxp.z do
				top = math.max(top, (column(x, z)))
			end
		end

		local fill_gables = args.fill_gables == true and style == "gable"
		local function is_gable_end(x, z)
			if axis == "x" then return x == minp.x or x == maxp.x end
			return z == minp.z or z == maxp.z
		end

		return llm.vm.write(playername, minp, vector.new(maxp.x, base + top, maxp.z), function(x, y, z)
			local h, dir = column(x, z)
			if y == base + h then
				if dir and stair then
					return stair, ASCEND[dir]
				end
				return block
			elseif fill_gables and y < base + h and is_gable_end(x, z) then
				return util.build_node(args.name)
			end
		end, {label = "roof"})
	end,
})
