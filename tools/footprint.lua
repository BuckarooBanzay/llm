-- Footprint: the nodes a node's shape reaches into besides its own position (sofas 2-3 long, beds 2 long,
-- standing lamps 2 high). Taken from its selection, collision and node boxes, rotated by param2 the way the
-- engine does it (src/mapnode.cpp transformNodeBox), or from the bounds of its .obj mesh when it has no
-- boxes.
local util = llm.util
local rotation = llm.rotation

local footprint = {}
llm.footprint = footprint

-- shapes reaching less than this into a neighbouring node are ignored (overhanging meshes)
local EPS = 0.125
-- shapes reaching further than this are not believed
local MAX_REACH = 8

---------------------------------------------------------------------------------------------------
-- engine rotations

local TRIG = {[0] = {1, 0}, [90] = {0, 1}, [180] = {-1, 0}, [-90] = {0, -1}, [-180] = {-1, 0}}

-- irrlicht's vector3d::rotateXZBy, rotateXYBy, rotateYZBy (right-handed, multiples of 90 degrees)
local function rot_xz(v, deg)
	local c, s = TRIG[deg][1], TRIG[deg][2]
	return {v[1] * c - v[3] * s, v[2], v[1] * s + v[3] * c}
end
local function rot_xy(v, deg)
	local c, s = TRIG[deg][1], TRIG[deg][2]
	return {v[1] * c - v[2] * s, v[1] * s + v[2] * c, v[3]}
end
local function rot_yz(v, deg)
	local c, s = TRIG[deg][1], TRIG[deg][2]
	return {v[1], v[2] * c - v[3] * s, v[2] * s + v[3] * c}
end

-- per axis direction (facedir / 4): the axis rotation, then the one for facedir % 4 = 1, 2, 3
local FACEDIR = {
	[0] = {nil, {rot_xz, -90}, {rot_xz, 180}, {rot_xz, 90}},
	[1] = {{rot_yz, 90}, {rot_xy, 90}, {rot_xy, 180}, {rot_xy, -90}},
	[2] = {{rot_yz, -90}, {rot_xy, -90}, {rot_xy, 180}, {rot_xy, 90}},
	[3] = {{rot_xy, -90}, {rot_yz, 90}, {rot_yz, 180}, {rot_yz, -90}},
	[4] = {{rot_xy, 90}, {rot_yz, -90}, {rot_yz, 180}, {rot_yz, 90}},
	[5] = {{rot_xy, -180}, {rot_xz, 90}, {rot_xz, 180}, {rot_xz, -90}},
}

local function rotate_point(v, facedir)
	local t = FACEDIR[math.floor(facedir / 4)]
	if not t then return v end
	if t[1] then v = t[1][1](v, t[1][2]) end
	local step = t[facedir % 4 + 1]
	if facedir % 4 > 0 and step then v = step[1](v, step[2]) end
	return v
end

local function rotate_box(b, facedir)
	if facedir == 0 then return b end
	local a = rotate_point({b[1], b[2], b[3]}, facedir)
	local c = rotate_point({b[4], b[5], b[6]}, facedir)
	return {math.min(a[1], c[1]), math.min(a[2], c[2]), math.min(a[3], c[3]),
		math.max(a[1], c[1]), math.max(a[2], c[2]), math.max(a[3], c[3])}
end

local function rotate_box_xz(b, deg)
	local a, c = rot_xz({b[1], b[2], b[3]}, deg), rot_xz({b[4], b[5], b[6]}, deg)
	return {math.min(a[1], c[1]), math.min(a[2], c[2]), math.min(a[3], c[3]),
		math.max(a[1], c[1]), math.max(a[2], c[2]), math.max(a[3], c[3])}
end

-- src/util/directiontables.cpp
local WALLMOUNTED_TO_FACEDIR = {[0] = 20, 0, 17, 15, 8, 6, 21, 1}

local FACEDIR_TYPES = {facedir = true, colorfacedir = true}
local DIR4_TYPES = {["4dir"] = true, color4dir = true}
local WM_TYPES = {wallmounted = true, colorwallmounted = true}

-- the facedir the engine rotates fixed boxes and meshes by (MapNode::getFaceDir)
local function node_facedir(def, param2)
	local p = def.paramtype2
	if FACEDIR_TYPES[p] then return param2 % 32 % 24 end
	if DIR4_TYPES[p] then return param2 % 4 end
	if WM_TYPES[p] then return WALLMOUNTED_TO_FACEDIR[param2 % 8] end
	return 0
end

---------------------------------------------------------------------------------------------------
-- shapes

local FULL = {-0.5, -0.5, -0.5, 0.5, 0.5, 0.5}

local function is_box(b)
	return type(b) == "table" and type(b[1]) == "number" and #b >= 6
end

-- a box or a list of boxes -> list of boxes
local function box_list(v)
	if is_box(v) then return {v} end
	local res = {}
	if type(v) == "table" then
		for _, b in ipairs(v) do
			if is_box(b) then res[#res + 1] = b end
		end
	end
	return res
end

local function first_box(v)
	return box_list(v)[1] or FULL
end

-- boxes of a nodebox-like definition (selection_box, collision_box, node_box) for param2; nil when it is
-- the regular full node
local function shape_boxes(def, nb, param2)
	if type(nb) ~= "table" then return nil end
	local t = nb.type or "regular"
	if t == "fixed" or t == "leveled" or t == "connected" then
		local fd = t == "connected" and 0 or node_facedir(def, param2)
		local res = {}
		for _, b in ipairs(box_list(nb.fixed)) do res[#res + 1] = rotate_box(b, fd) end
		return res
	elseif t == "wallmounted" then
		local wm = WM_TYPES[def.paramtype2] and param2 % 8 or 1
		if wm == 0 then return {first_box(nb.wall_top)} end
		if wm == 6 then return {rotate_box_xz(first_box(nb.wall_top), 90)} end
		if wm == 1 then return {first_box(nb.wall_bottom)} end
		if wm == 7 then return {rotate_box_xz(first_box(nb.wall_bottom), -90)} end
		local side = first_box(nb.wall_side)
		local deg = ({[2] = 180, [3] = 0, [4] = -90, [5] = 90})[wm]
		return {deg == 0 and side or rotate_box_xz(side, deg)}
	end
	return nil
end

-- .obj files of all mods, by file name
local mesh_paths
local function find_mesh(file)
	if not mesh_paths then
		mesh_paths = {}
		for _, mod in ipairs(core.get_modnames()) do
			local mp = core.get_modpath(mod)
			if mp then
				for _, sub in ipairs({"models", "meshes"}) do
					local dir = mp .. "/" .. sub
					for _, f in ipairs(core.get_dir_list(dir, false) or {}) do
						mesh_paths[f] = mesh_paths[f] or (dir .. "/" .. f)
					end
				end
			end
		end
	end
	return mesh_paths[file]
end

-- bounds of an .obj mesh in node coordinates, nil if unknown
local mesh_cache = {}
local function mesh_bounds(file)
	local c = mesh_cache[file]
	if c ~= nil then return c or nil end
	c = false
	local path = type(file) == "string" and file:lower():sub(-4) == ".obj" and find_mesh(file)
	if path then
		local ok, f = pcall(io.open, path, "r")
		if ok and f then
			local b = {math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge}
			for line in f:lines() do
				local x, y, z = line:match("^v%s+(%S+)%s+(%S+)%s+(%S+)")
				x, y, z = tonumber(x), tonumber(y), tonumber(z)
				if x and y and z then
					x = -x -- the engine's obj loader changes handedness
					b[1], b[2], b[3] = math.min(b[1], x), math.min(b[2], y), math.min(b[3], z)
					b[4], b[5], b[6] = math.max(b[4], x), math.max(b[5], y), math.max(b[6], z)
				end
			end
			f:close()
			if b[1] <= b[4] then c = b end
		end
	end
	mesh_cache[file] = c
	return c or nil
end

-- all boxes of a node with param2, nil if it is a plain full node
local function node_boxes(def, param2)
	local boxes = {}
	local function add(list)
		for _, b in ipairs(list or {}) do boxes[#boxes + 1] = b end
	end
	add(shape_boxes(def, def.selection_box, param2))
	add(shape_boxes(def, def.collision_box, param2))
	if def.drawtype == "nodebox" then
		add(shape_boxes(def, def.node_box, param2))
	end
	if #boxes == 0 and def.drawtype == "mesh" then
		local b = mesh_bounds(def.mesh)
		if b then
			local s = tonumber(def.visual_scale) or 1
			add({rotate_box({b[1] * s, b[2] * s, b[3] * s, b[4] * s, b[5] * s, b[6] * s}, node_facedir(def, param2))})
		end
	end
	return #boxes > 0 and boxes or nil
end

-- node offsets a box [a, b] covers on one axis (node k spans k-0.5 .. k+0.5)
local function cell_range(a, b)
	local lo = math.max(-MAX_REACH, math.floor(a - 0.5 + EPS) + 1)
	local hi = math.min(MAX_REACH, math.ceil(b + 0.5 - EPS) - 1)
	return lo, hi
end

---------------------------------------------------------------------------------------------------
-- API

-- {cells = list of offsets (own position included), min = offset, max = offset, count = n} for a node
-- that reaches beyond its own position with param2, nil if it stays in it
local cache = {}
function footprint.get(name, param2)
	param2 = param2 or 0
	local key = name .. "#" .. param2
	local c = cache[key]
	if c ~= nil then return c or nil end
	c = false
	local def = core.registered_nodes[name]
	local boxes = def and node_boxes(def, param2)
	if boxes then
		local seen = {[core.hash_node_position(vector.zero())] = true}
		local cells = {vector.zero()}
		local minp, maxp = vector.zero(), vector.zero()
		for _, b in ipairs(boxes) do
			local x1, x2 = cell_range(b[1], b[4])
			local y1, y2 = cell_range(b[2], b[5])
			local z1, z2 = cell_range(b[3], b[6])
			for z = z1, z2 do
				for y = y1, y2 do
					for x = x1, x2 do
						local p = vector.new(x, y, z)
						local h = core.hash_node_position(p)
						if not seen[h] then
							seen[h] = true
							cells[#cells + 1] = p
							minp = vector.new(math.min(minp.x, x), math.min(minp.y, y), math.min(minp.z, z))
							maxp = vector.new(math.max(maxp.x, x), math.max(maxp.y, y), math.max(maxp.z, z))
						end
					end
				end
			end
		end
		if #cells > 1 then
			c = {cells = cells, min = minp, max = maxp, count = #cells}
		end
	end
	cache[key] = c
	return c or nil
end

-- the orientations worth listing for a node: {label, name, param2}
local function orientations(name)
	local def = core.registered_nodes[name]
	local p = def and def.paramtype2
	local specs = {}
	if WM_TYPES[p] and not rotation.yaw_offset(name) then
		for _, d in ipairs({"down", "up", "north", "south", "east", "west"}) do specs[#specs + 1] = {attach = d} end
	elseif FACEDIR_TYPES[p] and def.on_place == core.rotate_node and rotation.thin_axis(name) then
		specs = {{along = "x"}, {along = "z"}}
	elseif FACEDIR_TYPES[p] and def.on_place == core.rotate_node then
		for _, a in ipairs({"y", "x", "z"}) do specs[#specs + 1] = {axis = a} end
	elseif FACEDIR_TYPES[p] or DIR4_TYPES[p] or WM_TYPES[p] then
		for _, d in ipairs({"south", "north", "east", "west"}) do specs[#specs + 1] = {facing = d} end
	else
		return {{label = "", name = name, param2 = 0}}
	end
	local res = {}
	for _, spec in ipairs(specs) do
		local ok, n2, p2 = pcall(rotation.resolve, name, spec)
		if ok then
			local k, v = next(spec)
			res[#res + 1] = {label = rotation.label(n2, p2) or (k .. "=" .. v), name = n2, param2 = p2}
		end
	end
	return res
end

-- "3 nodes: its position and 2 east"
local function extent_text(fp)
	if not fp then return "1 node (its own position)" end
	local parts = {}
	local function axis(neg, pos, negname, posname)
		if neg > 0 then parts[#parts + 1] = neg .. " " .. negname end
		if pos > 0 then parts[#parts + 1] = pos .. " " .. posname end
	end
	axis(-fp.min.x, fp.max.x, "west", "east")
	axis(-fp.min.z, fp.max.z, "south", "north")
	axis(-fp.min.y, fp.max.y, "down", "up")
	return ("%d nodes: its position and %s"):format(fp.count, table.concat(parts, ", "))
end

-- whether the node reaches beyond its position in any orientation
local multi_cache = {}
function footprint.is_multi(name)
	local m = multi_cache[name]
	if m == nil then
		m = false
		if core.registered_nodes[name] then
			for _, o in ipairs(orientations(name)) do
				if footprint.get(o.name, o.param2) then
					m = true
					break
				end
			end
		end
		multi_cache[name] = m
	end
	return m
end

-- for get_node_def: nil for a node that stays in its position, else a text (same in every orientation)
-- or a table orientation -> text
function footprint.describe(name)
	if not footprint.is_multi(name) then return nil end
	local res, first, same = {}, nil, true
	for _, o in ipairs(orientations(name)) do
		local t = extent_text(footprint.get(o.name, o.param2))
		if first == nil then first = t elseif t ~= first then same = false end
		res[o.label ~= "" and o.label or "default"] = t
	end
	return same and first or res
end

-- {from, to, nodes} of a placed node that reaches beyond its position, nil otherwise
function footprint.area(name, param2, pos)
	local fp = footprint.get(name, param2)
	if not fp then return nil end
	return {from = util.pos_table(vector.add(pos, fp.min)), to = util.pos_table(vector.add(pos, fp.max)),
		nodes = fp.count}
end

local function free(name)
	if name == nil or name == "air" or name == "ignore" then return true end
	local def = core.registered_nodes[name]
	if not def then return false end
	return def.buildable_to == true or def.drawtype == "airlike" or name:find("placeholder", 1, true) ~= nil
end

local function pos_str(p)
	return ("(%d,%d,%d)"):format(p.x, p.y, p.z)
end

-- After a build: warn about nodes whose shape reaches into a position taken by another node (or by the
-- shape of another node of the list). entries: list of {pos=, name=, param2=}; get(pos) -> name (default:
-- the world). Returns a list of warnings or nil.
function footprint.check(entries, get)
	get = get or function(p)
		local n = core.get_node_or_nil(p)
		return n and n.name
	end
	local warnings, more, claimed = {}, 0, {}
	for _, e in ipairs(entries or {}) do
		local fp = footprint.get(e.name, e.param2 or 0)
		if fp then
			local blocked
			for i = 2, #fp.cells do
				local p = vector.add(e.pos, fp.cells[i])
				local h = core.hash_node_position(p)
				if not blocked then
					if claimed[h] then
						blocked = ("%s, which the shape of %s also covers"):format(pos_str(p), claimed[h])
					else
						local n = get(p)
						if not free(n) then blocked = ("%s, which is %s"):format(pos_str(p), n) end
					end
				end
				claimed[h] = claimed[h] or ("%s at %s"):format(e.name, pos_str(e.pos))
			end
			if blocked then
				local msg = ("%s at %s (%s) reaches into %s: move or turn it (footprint in get_node_def)")
					:format(e.name, pos_str(e.pos), extent_text(fp), blocked)
				if #warnings < 8 then warnings[#warnings + 1] = msg else more = more + 1 end
			end
		end
	end
	if more > 0 then warnings[#warnings + 1] = ("... and %d more"):format(more) end
	return #warnings > 0 and warnings or nil
end
