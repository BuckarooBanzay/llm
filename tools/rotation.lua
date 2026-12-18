-- Orientation helper: semantic orientation (facing, climbs, along, axis, attach, upside_down) <-> node
-- name + param2, depending on the node's paramtype2 and shape.
--
-- facing: direction the node's front faces. Same convention as placing the node by hand: the front
-- faces back toward the player, so a node placed while looking north faces south.
--   stairs: the low, open side (a stair facing south climbs toward north)
--   chests, furnaces: the side with the opening/front texture
--   wallmounted (torches, signs, ladders): away from the surface it is attached to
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

-- thin nodes that run along x at rotation 0: fence gates, flat panes, thin fixed nodeboxes
local thin_cache = {}
local function is_thin(name, def)
	if not def or not KIND[def.paramtype2] or KIND[def.paramtype2] == "wallmounted" then return false end
	local c = thin_cache[name]
	if c ~= nil then return c end
	local g = groups(def)
	if (g.fence_gate or 0) > 0 or (g.pane or 0) > 0 then
		c = true
	else
		-- shape: the nodebox, else the selection or collision box (meshes like the minetest_game gates)
		local box = def.drawtype == "nodebox" and def.node_box or def.selection_box or def.collision_box
		local boxes = type(box) == "table" and box.type == "fixed" and type(box.fixed) == "table" and box.fixed or {}
		if type(boxes[1]) ~= "table" then boxes = {boxes} end
		local x1, x2, z1, z2 = math.huge, -math.huge, math.huge, -math.huge
		for _, b in ipairs(boxes) do
			if type(b) == "table" and #b >= 6 then
				x1, x2 = math.min(x1, b[1], b[4]), math.max(x2, b[1], b[4])
				z1, z2 = math.min(z1, b[3], b[6]), math.max(z2, b[3], b[6])
			end
		end
		c = x1 <= x2 and x2 - x1 >= 0.99 and z2 - z1 <= 0.5
	end
	thin_cache[name] = c
	return c
end

local function is_wallmounted(name)
	local def = core.registered_nodes[name]
	return def ~= nil and KIND[def.paramtype2] == "wallmounted"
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

-- sorted list of collected notes, nil if there are none
function rotation.notes_list(notes)
	local list = {}
	for msg in pairs(notes or {}) do list[#list + 1] = msg end
	if #list == 0 then return nil end
	table.sort(list)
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
		if not is_thin(name, def) then
			util.fail("'along' only applies to fence gates and flat panes; for '%s' use %s", name,
				is_stair(name, def) and "climbs" or "facing")
		end
		if spec.upside_down == true then util.fail("upside_down cannot be combined with along") end
		local a = type(spec.along) == "string" and spec.along:lower():trim() or ""
		if a == "east" or a == "west" then a = "x" elseif a == "north" or a == "south" then a = "z" end
		if a == "x" then return 0 elseif a == "z" then return 1 end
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
	local def = core.registered_nodes[name]
	local ptype = def and def.paramtype2 or "none"
	local kind = KIND[ptype]

	if kind == "wallmounted" and spec.param2 == nil and not rotation.requested(spec) then
		local v = wm_variant(name, 1)
		return v or name, 1, true
	end
	if not rotation.requested(spec) then
		if kind == "wallmounted" then
			local v, err = wm_variant(name, base % 8)
			if not v then util.fail(err) end
			name = v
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
	local rot = param2 % SIZE[kind]
	if kind == "wallmounted" then
		local surface = WM_DIR[rot]
		return surface and {attach = surface} or nil
	end
	local function horizontal(r, upside_down)
		local facing = dir_name(vector.multiply(core.facedir_to_dir(r), -1))
		if is_thin(name, def) and not upside_down then
			return {along = r % 2 == 0 and "x" or "z", facing = facing}
		end
		local res = {facing = facing, upside_down = upside_down or nil}
		if is_stair(name, def) then res.climbs = opposite(facing) end
		return res
	end
	if kind == "4dir" or rot < 4 then
		return horizontal(rot % 4)
	end
	if rot >= 20 and rot < 24 then
		return horizontal((4 - (rot - 20)) % 4, true)
	end
	if rot >= 24 then return nil end
	-- logs/pillars (placed with core.rotate_node) only care about the axis
	if def.on_place == core.rotate_node then
		return {axis = rot < 12 and "z" or "x"}
	end
	-- the values rotation.resolve produces for facing up/down; anything else is a custom rotation
	if rot == 4 then return {facing = "up"} end
	if rot == 8 then return {facing = "down"} end
	return {rotation = rot}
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
		description = "direction the node's front faces (chests, furnaces). "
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
	return props
end
