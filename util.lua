local util = {}
llm.util = util

-- raise a clean error (no file:line prefix) that is returned to the model
function util.fail(msg, ...)
	error(string.format(msg, ...), 0)
end

local function tonum(v)
	if type(v) == "string" then v = tonumber(v) end
	if type(v) == "number" and v == v then return v end
end

-- parse a position argument: {x=,y=,z=}, [x,y,z] or "x,y,z"; rounded to integers
function util.pos(v, argname)
	argname = argname or "pos"
	if type(v) == "string" then
		local parts = v:gsub("[%(%)%[%]{}]", ""):split(",")
		v = {parts[1], parts[2], parts[3]}
	end
	if type(v) ~= "table" then
		util.fail("'%s' must be a position {x,y,z}", argname)
	end
	local x, y, z = tonum(v.x or v[1]), tonum(v.y or v[2]), tonum(v.z or v[3])
	if not x or not y or not z then
		util.fail("'%s' must be a position with numeric x, y and z", argname)
	end
	return vector.new(math.floor(x + 0.5), math.floor(y + 0.5), math.floor(z + 0.5))
end

function util.int(v, argname, default, min, max)
	local n = tonum(v)
	if n == nil then
		if default ~= nil then return default end
		util.fail("'%s' must be a number", argname)
	end
	n = math.floor(n + 0.5)
	if min and n < min then util.fail("'%s' must be >= %d", argname, min) end
	if max and n > max then util.fail("'%s' must be <= %d", argname, max) end
	return n
end

function util.volume(minp, maxp)
	return (maxp.x - minp.x + 1) * (maxp.y - minp.y + 1) * (maxp.z - minp.z + 1)
end

function util.pos_table(p)
	return {x = p.x, y = p.y, z = p.z}
end

function util.round_pos(p)
	return {x = math.floor(p.x + 0.5), y = math.floor(p.y + 0.5), z = math.floor(p.z + 0.5)}
end

function util.truncate(s, max)
	if #s <= max then return s end
	return s:sub(1, max) .. "… [truncated " .. (#s - max) .. " bytes]"
end

function util.get_player(playername)
	local player = core.get_player_by_name(playername)
	if not player then util.fail("player %s is not online", playername) end
	return player
end

-- cardinal direction name for a look direction
function util.cardinal(dir)
	if math.abs(dir.x) > math.abs(dir.z) then
		return dir.x > 0 and "+x (east)" or "-x (west)"
	else
		return dir.z > 0 and "+z (north)" or "-z (south)"
	end
end

-- validate/resolve a node name; returns resolved name or raises
function util.node_name(name, argname)
	argname = argname or "name"
	if type(name) ~= "string" or name == "" then
		util.fail("'%s' must be a node name string", argname)
	end
	name = name:trim()
	local alias = core.registered_aliases[name]
	if alias then name = alias end
	if name == "air" then return name end
	if name == "ignore" or not core.registered_nodes[name] then
		if core.registered_items[name] then
			util.fail("'%s' is an item, not a node: place doors, beds and similar items with place_item", name)
		end
		util.fail("unknown node '%s' (use search_items or list_nodes to find valid names)", name)
	end
	return name
end

-- node name for the build tools: like node_name, but refuses parts of multi-node objects (door halves,
-- doors:hidden, bed halves) and items that place several nodes, which only place_item places correctly
function util.build_node(name, argname)
	name = util.node_name(name, argname)
	local refusal = llm.place and llm.place.refusal(name)
	if refusal then util.fail("%s", refusal) end
	return name
end

-- the build area of the subtask whose tool is running ({minp, maxp}), or nil outside a subtask
function util.task_area()
	local s = llm.tool_ctx and llm.tool_ctx.session
	return s and s.task and s.task.area
end

function util.in_area(area, x, y, z)
	return x >= area.minp.x and x <= area.maxp.x and y >= area.minp.y and y <= area.maxp.y
		and z >= area.minp.z and z <= area.maxp.z
end

function util.area_string(area)
	return core.pos_to_string(area.minp) .. " to " .. core.pos_to_string(area.maxp)
end
