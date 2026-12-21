-- Orientation helper: semantic orientation (facing, climbs, along, axis, attach, upside_down) <-> node
-- name + param2, depending on the node's paramtype2 and shape.
--
-- facing: direction the node's front faces. Same convention as placing the node by hand: the front
-- faces back toward the player, so a node placed while looking north faces south.
--   stairs: the low, open side (a stair facing south climbs toward north)
--   chests, furnaces: the side with the opening/front texture
--   wallmounted (torches, signs, ladders): away from the surface it is attached to
--   wallmounted furniture (homedecor sofas, chairs, beds) that its mod turns horizontally: the front,
--   like facedir furniture (see yaw_offset)
-- climbs: stairs only, the direction you walk when going up (the opposite of facing)
-- along: fence gates and flat panes, the horizontal axis the thin node runs along
-- attach: wallmounted nodes, the direction of the surface they hang on. Torch-like nodes with separate
--   wall/ceiling nodes (default:torch_wall, default:torch_ceiling) get the matching variant.
-- Fences, walls and other connected nodes have no orientation: they join their neighbours by themselves.
local util = llm.util
local rotation = {}
llm.rotation = rotation

local DIRS = {
	north = vector.new(0, 0, 1), south = vector.new(0, 0, -1),
	east = vector.new(1, 0, 0), west = vector.new(-1, 0, 0),
	up = vector.new(0, 1, 0), down = vector.new(0, -1, 0),
}
local ALIASES = {
	n = "north", s = "south", e = "east", w = "west", u = "up", d = "down",
	["+z"] = "north", ["-z"] = "south", ["+x"] = "east", ["-x"] = "west", ["+y"] = "up", ["-y"] = "down",
}
local DIR_NAMES = {"north", "south", "east", "west", "up", "down"}

-- paramtype2 -> kind; SIZE = number of param2 values used for the rotation (rest is color)
local KIND = {
	facedir = "facedir", colorfacedir = "facedir",
	["4dir"] = "4dir", color4dir = "4dir",
	wallmounted = "wallmounted", colorwallmounted = "wallmounted",
}
local SIZE = {facedir = 32, ["4dir"] = 4, wallmounted = 8}
local AXIS = {y = 0, z = 4, x = 12}

-- wallmounted value -> direction of the surface (6 and 7 are the rotated ceiling/floor variants)
local WM_DIR = {[0] = "up", [1] = "down", [2] = "east", [3] = "west", [4] = "north", [5] = "south",
	[6] = "up", [7] = "down"}
local WM_VALUE = {up = 0, down = 1, east = 2, west = 3, north = 4, south = 5}

local function dir_name(v)
	for _, name in ipairs(DIR_NAMES) do
		if vector.equals(DIRS[name], v) then return name end
	end
end

local function opposite(name)
	return dir_name(vector.multiply(DIRS[name], -1))
end

local function parse_dir_name(v, argname)
	if type(v) ~= "string" then
		util.fail("'%s' must be one of north, south, east, west, up, down", argname)
	end
	local key = v:lower():trim()
	key = ALIASES[key] or key
	if not DIRS[key] then
		util.fail("'%s' must be one of north, south, east, west, up, down (got '%s')", argname, v)
	end
	return key
end

local function parse_dir(v, argname)
	return DIRS[parse_dir_name(v, argname)]
end

rotation.DIRS = DIRS
rotation.parse_dir_name = parse_dir_name

---------------------------------------------------------------------------------------------------
-- node classification

local function groups(def)
	return def and def.groups or {}
end

-- fences, walls, connected panes: their shape follows the neighbours. Fence gates are in group fence too
-- (so fences join them), but they have a facedir rotation.
local function connects(def)
	if not def then return false end
	if def.drawtype == "nodebox" and type(def.node_box) == "table" and def.node_box.type == "connected" then
		return true
	end
	local g = groups(def)
	return not KIND[def.paramtype2] and ((g.fence or 0) > 0 or (g.wall or 0) > 0)
end

local function is_stair(name, def)
	return (groups(def).stair or 0) > 0 or name:find(":stair_", 1, true) ~= nil
end

local function is_slab(name, def)
	return (groups(def).slab or 0) > 0 or name:find(":slab_", 1, true) ~= nil
end

-- thin nodes: fence gates, flat panes, thin fixed nodeboxes. Returns the axis the node runs along at
-- rotation 0 ("x" or "z"), or false.
local thin_cache = {}
local function is_thin(name, def)
	if not def or not KIND[def.paramtype2] or KIND[def.paramtype2] == "wallmounted" then return false end
	local c = thin_cache[name]
	if c ~= nil then return c end
	local g = groups(def)
	if (g.fence_gate or 0) > 0 or (g.pane or 0) > 0 then
		c = "x"
	else
		-- shape: the nodebox, else the selection or collision box (meshes like the minetest_game gates)
		local box = def.drawtype == "nodebox" and def.node_box or def.selection_box or def.collision_box
		local boxes = type(box) == "table" and box.type == "fixed" and type(box.fixed) == "table" and box.fixed or {}
		if type(boxes[1]) ~= "table" then boxes = {boxes} end
		local x1, x2, z1, z2 = math.huge, -math.huge, math.huge, -math.huge
		-- a centred, full-height glass panel spanning the node along x or z (windows with a sill or posts)
		local panel
		for _, b in ipairs(boxes) do
			if type(b) == "table" and #b >= 6 then
				local bx1, bx2 = math.min(b[1], b[4]), math.max(b[1], b[4])
				local by1, by2 = math.min(b[2], b[5]), math.max(b[2], b[5])
				local bz1, bz2 = math.min(b[3], b[6]), math.max(b[3], b[6])
				x1, x2 = math.min(x1, bx1), math.max(x2, bx2)
				z1, z2 = math.min(z1, bz1), math.max(z2, bz2)
				if by2 - by1 >= 0.99 then
					if bx2 - bx1 >= 0.99 and bz2 - bz1 <= 0.125 and math.abs(bz1 + bz2) <= 0.25 then
						panel = panel or "x"
					elseif bz2 - bz1 >= 0.99 and bx2 - bx1 <= 0.125 and math.abs(bx1 + bx2) <= 0.25 then
						panel = panel or "z"
					end
				end
			end
		end
		if x1 > x2 then
			c = false
		-- only a centred slab: a half-depth node on one side (advtrains platform_high) has a front, and
		-- 'along' would give the same param2 for both sides
		elseif x2 - x1 >= 0.99 and z2 - z1 <= 0.5 and math.abs(z1 + z2) <= 0.25 then
			c = "x"
		elseif panel == "x" and z2 - z1 <= 0.65 or panel == "z" and x2 - x1 <= 0.65 then
			c = panel
		else
			c = false
		end
	end
	thin_cache[name] = c
	return c
end

-- axis ("x"/"z") a thin node (pane, fence gate, window) runs along at rotation 0, or false
function rotation.thin_axis(name)
	return is_thin(name, core.registered_nodes[name])
end

-- the axis a thin node runs along at rotation rot
local function thin_along(base, rot)
	if rot % 2 == 0 then return base end
	return base == "x" and "z" or "x"
end

-- Wallmounted furniture that its mod turns like a facedir node after placing it (homedecor sofas, chairs,
-- armchairs, beds: unifieddyes.fix_rotation_nsew, lrfurn.fix_sofa_rotation_nsew). For these param2 2..5 is
-- a horizontal turn, not the surface they hang on. The fixers set
-- param2 = dir_to_wallmounted(yaw_to_dir(look yaw + offset)); offset per fixer:
local YAW_FIXERS = {
	{pattern = "fix_sofa_rotation_nsew", offset = 0},
	{pattern = "fix_rotation_nsew", offset = 1.5},
}

-- source text of a Lua function (most fixers are called from a wrapper closure), nil if unavailable
local function source_text(fn)
	if type(fn) ~= "function" or type(debug) ~= "table" or not debug.getinfo then return nil end
	local ok, info = pcall(debug.getinfo, fn, "S")
	if not ok or type(info) ~= "table" or type(info.source) ~= "string" or info.source:sub(1, 1) ~= "@" then
		return nil
	end
	local first, last = info.linedefined or 0, info.lastlinedefined or 0
	if first <= 0 or last < first or last - first > 200 then return nil end
	local opened, f = pcall(io.open, info.source:sub(2), "r")
	if not opened or not f then return nil end
	local lines, n = {}, 0
	for line in f:lines() do
		n = n + 1
		if n > last then break end
		if n >= first then lines[#lines + 1] = line end
	end
	f:close()
	return table.concat(lines, "\n")
end

-- yaw offset of a wallmounted node turned like furniture, nil for real wallmounted nodes
local yaw_cache = {}
local function yaw_offset(name)
	local c = yaw_cache[name]
	if c ~= nil then return c or nil end
	c = false
	local def = core.registered_nodes[name]
	if def and KIND[def.paramtype2] == "wallmounted" and def.after_place_node then
		local fn = def.after_place_node
		local ud, lr = rawget(_G, "unifieddyes"), rawget(_G, "lrfurn")
		if type(lr) == "table" and fn == lr.fix_sofa_rotation_nsew then
			c = 0
		elseif type(ud) == "table" and fn == ud.fix_rotation_nsew then
			c = 1.5
		else
			local src = source_text(fn)
			if src then
				for _, fixer in ipairs(YAW_FIXERS) do
					if src:find(fixer.pattern, 1, true) then
						c = fixer.offset
						break
					end
				end
			end
		end
	end
	yaw_cache[name] = c
	return c or nil
end

-- facing (side the front faces) <-> wallmounted value for an offset: placed by hand, the front faces the
-- player, who looks the opposite way
local YAW_DIRS = {"north", "south", "east", "west"}
local yaw_maps = {}
local function yaw_map(offset)
	local m = yaw_maps[offset]
	if m then return m end
	m = {to_wm = {}, to_front = {}}
	for _, f in ipairs(YAW_DIRS) do
		local look = vector.multiply(DIRS[f], -1)
		local wm = core.dir_to_wallmounted(core.yaw_to_dir(core.dir_to_yaw(look) + offset))
		m.to_wm[f] = wm
		m.to_front[wm] = f
	end
	yaw_maps[offset] = m
	return m
end

rotation.yaw_offset = yaw_offset

-- wallmounted in the sense of hanging on a surface (torches, signs, ladders); not furniture that only
-- uses the wallmounted values as a horizontal turn
local function is_wallmounted(name)
	local def = core.registered_nodes[name]
	return def ~= nil and KIND[def.paramtype2] == "wallmounted" and not yaw_offset(name)
end

rotation.is_wallmounted = is_wallmounted

-- torch-like families: base node (floor) + <base>_wall and/or <base>_ceiling
local function wm_family(name)
	local base = name:match("^(.-)_wall$") or name:match("^(.-)_ceiling$")
	if base and is_wallmounted(base) then name = base end
	local wall, ceiling = name .. "_wall", name .. "_ceiling"
	return name, is_wallmounted(wall) and wall or nil, is_wallmounted(ceiling) and ceiling or nil
end

-- the node of a wallmounted family that fits the attach direction, or nil, msg if there is none
local function wm_variant(name, rot)
	local base, wall, ceiling = wm_family(name)
	if not wall and not ceiling then return name end
	local surface = WM_DIR[rot % 8]
	if surface == "down" then return base end
	if surface == "up" then
		if ceiling then return ceiling end
		return nil, ("'%s' cannot hang from a ceiling (there is no ceiling variant): attach it to a wall "
			.. "or the floor"):format(base)
	end
	return wall or base
end

---------------------------------------------------------------------------------------------------
-- spec -> name, param2

-- whether an argument table asks for an orientation
function rotation.requested(spec)
	return type(spec) == "table"
		and (spec.facing ~= nil or spec.climbs ~= nil or spec.along ~= nil or spec.axis ~= nil
			or spec.attach ~= nil or spec.upside_down == true)
end

local function note(notes, msg)
	if notes then notes[msg] = true end
end

local MAX_NOTES = 12

-- sorted list of collected notes, nil if there are none
function rotation.notes_list(notes)
	local list = {}
	for msg in pairs(notes or {}) do list[#list + 1] = msg end
	if #list == 0 then return nil end
	table.sort(list)
	if #list > MAX_NOTES then
		local more = #list - MAX_NOTES
		for i = #list, MAX_NOTES + 1, -1 do list[i] = nil end
		list[#list + 1] = ("... and %d more"):format(more)
	end
	return list
end

-- facedir/4dir rotation for spec
local function facedir_rot(name, def, kind, spec)
	local ptype = def.paramtype2
	if spec.attach ~= nil then
		util.fail("'attach' only applies to wallmounted nodes (torches, signs, ladders); "
			.. "'%s' is %s: use %s", name, ptype, is_stair(name, def) and "climbs" or "facing")
	end
	local n = (spec.facing ~= nil and 1 or 0) + (spec.climbs ~= nil and 1 or 0)
		+ (spec.along ~= nil and 1 or 0) + (spec.axis ~= nil and 1 or 0)
	if n > 1 then
		util.fail("use only one of 'facing', 'climbs', 'along' and 'axis'")
	end

	if spec.along ~= nil then
		local base = is_thin(name, def)
		if not base then
			util.fail("'along' only applies to fence gates and flat panes; for '%s' use %s", name,
				is_stair(name, def) and "climbs" or "facing")
		end
		if spec.upside_down == true then util.fail("upside_down cannot be combined with along") end
		local a = type(spec.along) == "string" and spec.along:lower():trim() or ""
		if a == "east" or a == "west" then a = "x" elseif a == "north" or a == "south" then a = "z" end
		if a == "x" or a == "z" then return a == base and 0 or 1 end
		util.fail("'along' must be x (east-west) or z (north-south)")
	end

	if spec.axis ~= nil then
		if spec.upside_down == true then util.fail("use either 'axis' or 'upside_down', not both") end
		local rot = AXIS[type(spec.axis) == "string" and spec.axis:lower():trim() or ""]
		if not rot then util.fail("'axis' must be x, y or z") end
		if kind == "4dir" and rot ~= 0 then
			util.fail("'%s' is %s and only rotates around the y axis", name, ptype)
		end
		return rot
	end

	local d
	if spec.climbs ~= nil then
		d = parse_dir(spec.climbs, "climbs")
		if d.y ~= 0 then util.fail("'climbs' must be north, south, east or west") end
		d = vector.multiply(d, -1)
	else
		d = spec.facing ~= nil and parse_dir(spec.facing, "facing") or DIRS.south
	end
	if d.y ~= 0 then
		if kind == "4dir" then
			util.fail("'%s' is %s and can only face north, south, east or west", name, ptype)
		end
		if spec.upside_down == true then
			util.fail("upside_down needs a horizontal facing")
		end
		return core.dir_to_facedir(vector.multiply(d, -1), true)
	end
	local rot = core.dir_to_facedir(vector.multiply(d, -1))
	if spec.upside_down == true then
		if kind == "4dir" then
			util.fail("'%s' is %s and cannot be upside down", name, ptype)
		end
		-- same as placing a stair against a ceiling
		rot = 20 + (4 - rot) % 4
	end
	return rot
end

-- Resolve node name and param2 for node 'name' from spec {facing, climbs, along, upside_down, axis, attach,
-- param2}. Returns name, param2, auto. The name changes for torch-like nodes with wall/ceiling variants.
-- auto = true: a wallmounted node without any orientation; it is put on the floor here, position aware tools
-- pick an actual support with rotation.fix_attachments. spec.param2 is used as is when no orientation is
-- requested; for color* paramtype2 its color bits are kept. notes (optional set) collects hints for the model.
function rotation.resolve(name, spec, notes)
	spec = type(spec) == "table" and spec or {}
	local base = util.int(spec.param2, "param2", 0, 0, 255)
	-- color (unifieddyes palettes): the color bits of param2, for split palettes also another node
	local color_bits
	if spec.color ~= nil then
		name, color_bits = llm.color.resolve(name, spec.color, notes)
	end
	local def = core.registered_nodes[name]
	local ptype = def and def.paramtype2 or "none"
	local kind = KIND[ptype]
	if color_bits then
		-- a raw param2 next to color only gives the rotation
		local size = SIZE[kind]
		base = color_bits + (size and base % size or 0)
	end

	local yaw = kind == "wallmounted" and yaw_offset(name)
	if yaw then
		local f
		if rotation.requested(spec) then
			if spec.attach ~= nil or spec.axis ~= nil or spec.upside_down == true or spec.climbs ~= nil
					or spec.along ~= nil then
				util.fail("'%s' is furniture its mod turns horizontally: use facing (north/south/east/west, the "
					.. "side its front faces), not attach/axis/upside_down/climbs/along", name)
			end
			f = parse_dir_name(spec.facing, "facing")
			if f == "up" or f == "down" then
				util.fail("'%s' can only face north, south, east or west", name)
			end
		elseif spec.param2 ~= nil then
			local l = rotation.label(name, base)
			if l then note(notes, ("param2=%d on '%s' = %s"):format(base, name, l)) end
			return name, base
		else
			f = "south" -- like facedir nodes without an orientation
		end
		return name, base - base % 8 + yaw_map(yaw).to_wm[f]
	end

	if kind == "wallmounted" and spec.param2 == nil and not rotation.requested(spec) then
		local v = wm_variant(name, 1)
		return v or name, base - base % 8 + 1, true
	end
	if not rotation.requested(spec) then
		if kind == "wallmounted" then
			local v, err = wm_variant(name, base % 8)
			if not v then util.fail(err) end
			name = v
		end
		-- explain a raw param2 on an orientable node in the orientation arguments
		if spec.param2 ~= nil and kind and not connects(def) then
			local d = rotation.describe(name, base)
			local l = rotation.label(name, base)
			if l then
				note(notes, ("param2=%d on '%s' = %s%s"):format(base, name, l,
					d.rotation and "" or " (you can pass that instead of param2)"))
			end
		end
		return name, base
	end

	if connects(def) then
		note(notes, ("'%s' connects to its neighbours by itself and has no orientation: facing/climbs/along/"
			.. "axis/attach were ignored"):format(name))
		return name, base
	end
	if not kind then
		util.fail("node '%s' has paramtype2 '%s' and cannot be oriented (drop facing/climbs/along/axis/attach/"
			.. "upside_down)", name, ptype)
	end

	local rot
	if kind == "wallmounted" then
		if spec.axis ~= nil or spec.upside_down == true or spec.climbs ~= nil or spec.along ~= nil then
			util.fail("'%s' is wallmounted: use 'attach' (the surface it hangs on), not axis/upside_down/"
				.. "climbs/along", name)
		end
		if spec.attach ~= nil and spec.facing ~= nil then
			util.fail("use either 'attach' or 'facing', not both")
		end
		local surface
		if spec.attach ~= nil then
			surface = parse_dir_name(spec.attach, "attach")
		else
			surface = opposite(parse_dir_name(spec.facing, "facing"))
		end
		rot = WM_VALUE[surface]
		local v, err = wm_variant(name, rot)
		if not v then util.fail(err) end
		name = v
	else
		rot = facedir_rot(name, def, kind, spec)
	end
	local size = SIZE[kind]
	return name, base - base % size + rot
end

-- param2 only (the node name stays as given)
function rotation.param2(name, spec)
	local _, p2 = rotation.resolve(name, spec)
	return p2
end

---------------------------------------------------------------------------------------------------
-- wallmounted support

local function solid(name)
	if name == nil or name == "ignore" then return true end -- unknown: do not complain
	local def = core.registered_nodes[name]
	return def ~= nil and def.walkable ~= false and not is_wallmounted(name)
end

local WALLS = {"north", "south", "east", "west"}

-- surfaces to try for a node without an orientation: lights stand on the floor, signs and ladders
-- go on a wall
local function support_order(name)
	local base, _, ceiling = wm_family(name)
	local def = core.registered_nodes[base]
	local order = {}
	local floor_first = def and (def.light_source or 0) > 0
	if floor_first then order[1] = "down" end
	for _, w in ipairs(WALLS) do order[#order + 1] = w end
	if not floor_first then order[#order + 1] = "down" end
	if ceiling or not select(2, wm_family(name)) then order[#order + 1] = "up" end
	return order
end

local function pos_str(p)
	return ("(%d,%d,%d)"):format(p.x, p.y, p.z)
end

-- Check and complete the attachment of wallmounted nodes after the build is planned.
-- entries: list of {pos=, name=, param2=, auto=}, changed in place. get(pos) returns the name of the
-- node there once the build is done (nil/"ignore" if unknown). Returns a list of warnings or nil.
function rotation.fix_attachments(entries, get)
	local warnings, more = {}, 0
	local function warn(msg)
		if #warnings < 8 then warnings[#warnings + 1] = msg else more = more + 1 end
	end
	for _, e in ipairs(entries) do
		if is_wallmounted(e.name) then
			local color = e.param2 - e.param2 % 8
			if e.auto then
				local found
				for _, surface in ipairs(support_order(e.name)) do
					local nb = get(vector.add(e.pos, DIRS[surface]))
					if nb and nb ~= "ignore" and solid(nb) then
						found = surface
						break
					end
				end
				if found then
					e.param2 = color + WM_VALUE[found]
					e.name = wm_variant(e.name, e.param2) or e.name
				else
					warn(("%s at %s has nothing solid next to it to hang on (placed on the floor)")
						:format(e.name, pos_str(e.pos)))
				end
			else
				local surface = WM_DIR[e.param2 % 8]
				local nb = get(vector.add(e.pos, DIRS[surface]))
				if not solid(nb) then
					local alt
					for _, s in ipairs(support_order(e.name)) do
						local n2 = get(vector.add(e.pos, DIRS[s]))
						if n2 and n2 ~= "ignore" and solid(n2) then alt = s break end
					end
					warn(("%s at %s is attached %s to %s, which is not solid%s"):format(e.name, pos_str(e.pos),
						surface, nb, alt and (": use attach=\"" .. alt .. "\" or move it") or ": move it next to a wall"))
				end
			end
		end
	end
	if more > 0 then warnings[#warnings + 1] = ("... and %d more"):format(more) end
	return #warnings > 0 and warnings or nil
end

---------------------------------------------------------------------------------------------------
-- describe / hints

-- describe the orientation of a placed node, nil if it has none
function rotation.describe(name, param2)
	local def = core.registered_nodes[name]
	local kind = def and KIND[def.paramtype2]
	if not kind then return nil end
	if connects(def) then return nil end
	-- full blocks with a fixed place_param2 (minetest_game planks): the rotation only turns the texture
	if kind ~= "wallmounted" and def.place_param2 ~= nil and (def.drawtype or "normal") == "normal"
		and def.on_place ~= core.rotate_node then
		return nil
	end
	local rot = param2 % SIZE[kind]
	if kind == "wallmounted" then
		local yaw = yaw_offset(name)
		if yaw then
			local f = yaw_map(yaw).to_front[rot]
			return f and {facing = f} or {rotation = rot}
		end
		local surface = WM_DIR[rot]
		return surface and {attach = surface} or nil
	end
	local function horizontal(r, upside_down)
		local facing = dir_name(vector.multiply(core.facedir_to_dir(r), -1))
		local base = is_thin(name, def)
		if base and not upside_down then
			return {along = thin_along(base, r), facing = facing}
		end
		local res = {facing = facing, upside_down = upside_down or nil}
		if is_stair(name, def) then res.climbs = opposite(facing) end
		return res
	end
	-- logs/pillars (placed with core.rotate_node) only care about the axis; thin windows placed the same
	-- way are panes
	if kind == "facedir" and def.on_place == core.rotate_node and not (is_thin(name, def) and rot < 4) then
		if rot < 4 or (rot >= 20 and rot < 24) then return {axis = "y"} end
		if rot < 12 then return {axis = "z"} end
		if rot < 20 then return {axis = "x"} end
	end
	if is_slab(name, def) then
		if kind == "4dir" or rot < 4 then return nil end
		if rot >= 20 and rot < 24 then return {upside_down = true} end
	end
	if kind == "4dir" or rot < 4 then
		return horizontal(rot % 4)
	end
	if rot >= 20 and rot < 24 then
		return horizontal((4 - (rot - 20)) % 4, true)
	end
	if rot >= 24 then return nil end
	-- the values rotation.resolve produces for facing up/down; anything else is a custom rotation
	if rot == 4 then return {facing = "up"} end
	if rot == 8 then return {facing = "down"} end
	return {rotation = rot}
end

-- short text of a placed node's orientation in the argument names ("climbs=north upside_down",
-- "attach=down"), nil if it has none
local label_cache = {}
function rotation.label(name, param2)
	local c = label_cache[name]
	if not c then
		c = {}
		label_cache[name] = c
	end
	local l = c[param2]
	if l == nil then
		local d = rotation.describe(name, param2)
		local parts = {}
		if d then
			if d.climbs then
				parts[#parts + 1] = "climbs=" .. d.climbs
			elseif d.along then
				parts[#parts + 1] = "along=" .. d.along
			elseif d.facing then
				parts[#parts + 1] = "facing=" .. d.facing
			end
			if d.axis then parts[#parts + 1] = "axis=" .. d.axis end
			if d.attach then parts[#parts + 1] = "attach=" .. d.attach end
			if d.upside_down then parts[#parts + 1] = "upside_down" end
			if d.rotation then parts[#parts + 1] = "custom rotation " .. d.rotation end
		end
		l = #parts > 0 and table.concat(parts, " ") or false
		c[param2] = l
	end
	return l or nil
end

---------------------------------------------------------------------------------------------------
-- plausibility checks for stairs and furniture

local FULL_DRAWTYPE = {
	normal = true, glasslike = true, glasslike_framed = true, glasslike_framed_optional = true,
	allfaces = true, allfaces_optional = true,
}

-- a full, walkable cube
local function full_solid(name)
	local def = name and core.registered_nodes[name]
	return def ~= nil and def.walkable ~= false and FULL_DRAWTYPE[def.drawtype or "normal"] == true
end

-- air, plants and other nodes you can walk through
local function open(name)
	local def = name and core.registered_nodes[name]
	return def ~= nil and def.walkable == false
end

-- "stair", "furniture" or false: which check applies to a node
local check_cache = {}
local function check_kind(name)
	local c = check_cache[name]
	if c ~= nil then return c end
	c = false
	local def = core.registered_nodes[name]
	local kind = def and KIND[def.paramtype2]
	if (kind == "facedir" or kind == "4dir") and not connects(def) and not is_thin(name, def)
		and not is_slab(name, def) and def.on_place ~= core.rotate_node then
		if is_stair(name, def) then
			-- corner stairs have their own shape rules
			if not (name:find("_outer", 1, true) or name:find("_inner", 1, true) or name:find("corner", 1, true)) then
				c = "stair"
			end
		elseif def.drawtype == "nodebox" or def.drawtype == "mesh" or def.on_construct then
			c = "furniture"
		end
	elseif kind == "wallmounted" and yaw_offset(name) then
		c = "furniture"
	end
	check_cache[name] = c
	return c
end

-- direction of the back (the high side of a stair) of an upright facedir/4dir node, nil otherwise
local function back_dir(name, param2)
	local def = core.registered_nodes[name]
	local kind = def and KIND[def.paramtype2]
	if kind == "wallmounted" then
		local yaw = yaw_offset(name)
		local f = yaw and yaw_map(yaw).to_front[param2 % 8]
		return f and DIRS[opposite(f)] or nil
	end
	if kind ~= "facedir" and kind ~= "4dir" then return nil end
	local rot = param2 % SIZE[kind]
	if kind == "facedir" and rot >= 4 then return nil end
	return core.facedir_to_dir(rot % 4)
end

local HORIZONTAL = {"north", "south", "east", "west"}

local function world_get(pos)
	local node = core.get_node_or_nil(pos)
	if node then return node.name, node.param2 end
end

-- an upright, straight stair at pos
local function step_at(get, x, y, z)
	local name, param2 = get(vector.new(x, y, z))
	return name ~= nil and check_kind(name) == "stair" and back_dir(name, param2 or 0) ~= nil
end

-- Check stairs and furniture (facedir nodeboxes/meshes, chests, furnaces) for orientations that are
-- probably wrong. entries: list of {pos=, name=, param2=}; get(pos) -> name, param2 (default: the world).
-- Returns a list of warnings or nil.
function rotation.check_orientation(entries, get)
	get = get or world_get
	local warnings, more = {}, 0
	local function warn(msg)
		if #warnings < 8 then warnings[#warnings + 1] = msg else more = more + 1 end
	end
	for _, e in ipairs(entries or {}) do
		local kind = check_kind(e.name)
		local back = kind and back_dir(e.name, e.param2 or 0)
		if back then
			local p = e.pos
			local behind = get(vector.add(p, back))
			local before = get(vector.subtract(p, back))
			if kind == "stair" then
				local climbs = dir_name(back)
				-- where the neighbouring steps of the flight rise to
				local rises, ok = {}, false
				for _, d in ipairs(HORIZONTAL) do
					local v = DIRS[d]
					if step_at(get, p.x + v.x, p.y + 1, p.z + v.z) or step_at(get, p.x - v.x, p.y - 1, p.z - v.z) then
						rises[#rises + 1] = d
						if d == climbs then ok = true end
					end
				end
				if #rises > 0 then
					if not ok then
						warn(("%s at %s climbs %s, but the neighbouring steps rise toward %s: use climbs=\"%s\"")
							:format(e.name, pos_str(p), climbs, table.concat(rises, "/"), rises[1]))
					end
				elseif full_solid(before) and open(behind) then
					local o = opposite(climbs)
					warn(("%s at %s climbs %s into open space, its low side faces the solid %s (%s of it): "
						.. "use climbs=\"%s\" to lead up onto it"):format(e.name, pos_str(p), climbs, before, o, o))
				end
			elseif full_solid(before) and open(behind) then
				local facing = opposite(dir_name(back))
				warn(("%s at %s faces %s straight into the solid %s while its back is open: use facing=\"%s\"?")
					:format(e.name, pos_str(p), facing, before, dir_name(back)))
			end
		end
	end
	if more > 0 then warnings[#warnings + 1] = ("... and %d more"):format(more) end
	return #warnings > 0 and warnings or nil
end

-- append warnings to res.warnings
function rotation.add_warnings(res, list)
	if not list or #list == 0 then return res end
	res.warnings = res.warnings or {}
	for _, w in ipairs(list) do res.warnings[#res.warnings + 1] = w end
	return res
end

---------------------------------------------------------------------------------------------------
-- tracker: collects the oriented nodes a build places, for the summary and the checks

local MAX_CHECK = 8192
local MAX_SUMMARY = 16

local Tracker = {}
Tracker.__index = Tracker

function rotation.tracker()
	return setmetatable({counts = {}, entries = {}, multi = {}}, Tracker)
end

local oriented_cache = {}
local function orientable(name)
	local o = oriented_cache[name]
	if o == nil then
		local def = core.registered_nodes[name]
		o = def ~= nil and KIND[def.paramtype2] ~= nil and not connects(def)
		oriented_cache[name] = o
	end
	return o
end

function Tracker:add(name, param2, x, y, z)
	-- nodes reaching beyond their position (sofas, beds), checked for room after the build
	if llm.footprint.is_multi(name) and #self.multi < MAX_CHECK then
		self.multi[#self.multi + 1] = {pos = vector.new(x, y, z), name = name, param2 = param2}
	end
	if not orientable(name) then return end
	local l = rotation.label(name, param2)
	if not l then return end
	local c = self.counts[name]
	if not c then
		c = {}
		self.counts[name] = c
	end
	c[l] = (c[l] or 0) + 1
	if check_kind(name) and #self.entries < MAX_CHECK then
		self.entries[#self.entries + 1] = {pos = vector.new(x, y, z), name = name, param2 = param2}
	end
end

local cid_names = {}
function Tracker:add_cid(cid, param2, x, y, z)
	local name = cid_names[cid]
	if not name then
		name = core.get_name_from_content_id(cid)
		cid_names[cid] = name
	end
	self:add(name, param2, x, y, z)
end

-- After the build is written: res.oriented = {node = {orientation = count}}, warnings for implausible
-- stairs and furniture and for nodes whose shape reaches into a taken position (checked against the world,
-- or get(pos) -> name, param2)
function Tracker:finish(res, get)
	local names = {}
	for name in pairs(self.counts) do names[#names + 1] = name end
	if #names > 0 then
		table.sort(names)
		local out = {}
		for i, name in ipairs(names) do
			if i > MAX_SUMMARY then
				out["..."] = ("%d more node types"):format(#names - MAX_SUMMARY)
				break
			end
			out[name] = self.counts[name]
		end
		res.oriented = out
	end
	rotation.add_warnings(res, rotation.check_orientation(self.entries, get))
	return rotation.add_warnings(res, llm.footprint.check(self.multi, get))
end

-- how to orient node 'name', for get_node_def
function rotation.hint(name)
	local def = core.registered_nodes[name]
	if not def then return nil end
	if connects(def) then
		return "connects to neighbouring fences/walls/panes (and solid blocks) by itself: no orientation needed; "
			.. "a straight line of them is just a line of the same node"
	end
	local kind = KIND[def.paramtype2]
	if not kind then return nil end
	if kind == "wallmounted" and yaw_offset(name) then
		return "use facing (north/south/east/west: the side its front faces, where you sit or stand to use "
			.. "it). It stands on the floor: its mod only uses the wallmounted param2 as a horizontal turn, "
			.. "attach does not apply"
	end
	if kind == "wallmounted" then
		local base, wall, ceiling = wm_family(name)
		local h = "use attach = direction of the surface it hangs on (down = floor, north = wall north of it); "
			.. "it needs a solid node there. Without attach a support is picked automatically"
		if wall or ceiling then
			h = h .. ". Place '" .. base .. "': the wall" .. (ceiling and "/ceiling" or "")
				.. " variant is chosen from attach" .. (ceiling and "" or " (it cannot hang from a ceiling)")
		end
		return h
	end
	if is_thin(name, def) then
		return "use along = x (runs east-west) or z (runs north-south), the same as the fence line it sits in"
	end
	if is_stair(name, def) then
		return "use climbs = direction you walk when going up (north/south/east/west), "
			.. "upside_down = true for ceiling stairs"
	end
	if is_slab(name, def) then
		return "no orientation for a bottom slab; upside_down = true for the top half of the node"
	end
	if def.on_place == core.rotate_node then
		return "use axis (x, y or z: the direction it runs)"
	end
	if kind == "4dir" then
		return "use facing (north/south/east/west: the side its front faces)"
	end
	return "use facing (the side its front faces)"
end

-- JSON schema properties for orientation arguments
function rotation.schema_props(props)
	props = props or {}
	props.facing = {
		type = "string", enum = {"north", "south", "east", "west", "up", "down"},
		description = "direction the node's front faces (chests, furnaces, furniture such as sofas, chairs "
			.. "and beds). "
			.. "For stairs prefer climbs, for torches/signs/ladders attach, for gates/panes along.",
	}
	props.climbs = {
		type = "string", enum = {"north", "south", "east", "west"},
		description = "stairs: direction you walk when going up them",
	}
	props.along = {
		type = "string", enum = {"x", "z"},
		description = "fence gates/flat panes: x = runs east-west, z = runs north-south (like the fence line)",
	}
	props.upside_down = {type = "boolean", description = "stairs/slabs: flip to the ceiling side"}
	props.axis = {type = "string", enum = {"x", "y", "z"}, description = "logs/pillars: direction they run"}
	props.attach = {
		type = "string", enum = {"north", "south", "east", "west", "up", "down"},
		description = "torches/signs/ladders: direction of the solid surface they hang on (down = floor). "
			.. "Wall/ceiling torch variants are picked for you; omit to pick a support automatically",
	}
	if llm.color and llm.color.available then
		props.color = {
			type = "string",
			description = "dye color for nodes with a unifieddyes palette (sofas, armchairs, curtains, lamps; "
				.. "get_node_def tells which), e.g. red, dark_blue, light_grey, pink, brown",
		}
	end
	return props
end
