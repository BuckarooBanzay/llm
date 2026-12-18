-- Orientation helper: semantic orientation (facing, axis, attach, upside_down) <-> param2,
-- depending on the node's paramtype2.
--
-- facing: direction the node's front faces. Same convention as placing the node by hand: the front
-- faces back toward the player, so a node placed while looking north faces south.
--   stairs: the low, open side (a stair facing south climbs toward north)
--   chests, furnaces: the side with the opening/front texture
--   wallmounted (torches, signs, ladders): away from the surface it is attached to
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

local function dir_name(v)
	for _, name in ipairs(DIR_NAMES) do
		if vector.equals(DIRS[name], v) then return name end
	end
end

local function parse_dir(v, argname)
	if type(v) ~= "string" then
		util.fail("'%s' must be one of north, south, east, west, up, down", argname)
	end
	local key = v:lower():trim()
	local d = DIRS[ALIASES[key] or key]
	if not d then
		util.fail("'%s' must be one of north, south, east, west, up, down (got '%s')", argname, v)
	end
	return d
end

-- whether an argument table asks for an orientation
function rotation.requested(spec)
	return type(spec) == "table"
		and (spec.facing ~= nil or spec.axis ~= nil or spec.attach ~= nil or spec.upside_down == true)
end

-- param2 for node 'name' from spec {facing, upside_down, axis, attach, param2}.
-- spec.param2 is used as is when no orientation is requested; for color* paramtype2 its color bits are kept.
function rotation.param2(name, spec)
	local base = util.int(spec.param2, "param2", 0, 0, 255)
	if not rotation.requested(spec) then
		return base
	end
	local def = core.registered_nodes[name]
	local ptype = def and def.paramtype2 or "none"
	local kind = KIND[ptype]
	if not kind then
		util.fail("node '%s' has paramtype2 '%s' and cannot be oriented (drop facing/axis/attach/upside_down)",
			name, ptype)
	end

	local rot
	if kind == "wallmounted" then
		if spec.axis ~= nil or spec.upside_down == true then
			util.fail("'%s' is wallmounted: use 'attach' (or 'facing'), not axis/upside_down", name)
		end
		local d
		if spec.attach ~= nil then
			d = parse_dir(spec.attach, "attach")
		else
			d = vector.multiply(parse_dir(spec.facing, "facing"), -1)
		end
		rot = core.dir_to_wallmounted(d)
	else
		if spec.attach ~= nil then
			util.fail("'attach' only applies to wallmounted nodes (torches, signs, ladders); "
				.. "'%s' is %s: use facing", name, ptype)
		end
		if spec.axis ~= nil then
			if spec.facing ~= nil or spec.upside_down == true then
				util.fail("use either 'axis' or 'facing'/'upside_down', not both")
			end
			rot = AXIS[type(spec.axis) == "string" and spec.axis:lower():trim() or ""]
			if not rot then util.fail("'axis' must be x, y or z") end
			if kind == "4dir" and rot ~= 0 then
				util.fail("'%s' is %s and only rotates around the y axis", name, ptype)
			end
		else
			local d = spec.facing ~= nil and parse_dir(spec.facing, "facing") or DIRS.south
			if d.y ~= 0 then
				if kind == "4dir" then
					util.fail("'%s' is %s and can only face north, south, east or west", name, ptype)
				end
				if spec.upside_down == true then
					util.fail("upside_down needs a horizontal facing")
				end
				rot = core.dir_to_facedir(vector.multiply(d, -1), true)
			else
				rot = core.dir_to_facedir(vector.multiply(d, -1))
				if spec.upside_down == true then
					if kind == "4dir" then
						util.fail("'%s' is %s and cannot be upside down", name, ptype)
					end
					-- same as placing a stair against a ceiling
					rot = 20 + (4 - rot) % 4
				end
			end
		end
	end
	local size = SIZE[kind]
	return base - base % size + rot
end

-- describe the orientation of a placed node, nil if it has none
function rotation.describe(name, param2)
	local def = core.registered_nodes[name]
	local kind = def and KIND[def.paramtype2]
	if not kind then return nil end
	local rot = param2 % SIZE[kind]
	if kind == "wallmounted" then
		local d = rot <= 5 and core.wallmounted_to_dir(rot)
		return d and {attach = dir_name(d)} or nil
	end
	if kind == "4dir" or rot < 4 then
		return {facing = dir_name(vector.multiply(core.facedir_to_dir(rot % 4), -1))}
	end
	if rot >= 20 and rot < 24 then
		local r0 = (4 - (rot - 20)) % 4
		return {facing = dir_name(vector.multiply(core.facedir_to_dir(r0), -1)), upside_down = true}
	end
	if rot >= 24 then return nil end
	-- logs/pillars (placed with core.rotate_node) only care about the axis
	if def.on_place == core.rotate_node then
		return {axis = rot < 12 and "z" or "x"}
	end
	-- the values rotation.param2 produces for facing up/down; anything else is a custom rotation
	if rot == 4 then return {facing = "up"} end
	if rot == 8 then return {facing = "down"} end
	return {rotation = rot}
end

-- JSON schema properties for orientation arguments
function rotation.schema_props(props)
	props = props or {}
	props.facing = {
		type = "string", enum = {"north", "south", "east", "west", "up", "down"},
		description = "direction the node's front faces (sets param2 for you). Stairs: the low open side, "
			.. "a stair facing south climbs toward north. Chests/furnaces: the front. "
			.. "Torches/signs/ladders: away from their wall.",
	}
	props.upside_down = {type = "boolean", description = "stairs/slabs: flip to the ceiling side"}
	props.axis = {type = "string", enum = {"x", "y", "z"}, description = "logs/pillars: direction they run"}
	props.attach = {
		type = "string", enum = {"north", "south", "east", "west", "up", "down"},
		description = "torches/signs/ladders: direction of the surface they hang on (down = floor)",
	}
	return props
end
