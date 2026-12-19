-- place_item: place items the way a player does, by calling the item's own on_place. Doors, beds and
-- other multi-node objects write all their parts, metadata (door state, owner) and pick their variant
-- (double door wings) with their mod's own logic.
--
-- The placer is a proxy of the real player (name, privileges, creative mode, protection) whose look
-- direction is overridden: the player stands on the 'facing' side and looks back at the position, so the
-- placed node's front faces 'facing', the same convention as the facing argument of the other build tools.
local util = llm.util
local S = llm.schema
local rotation = llm.rotation

local MAX_ITEMS = 64

local place = {}
llm.place = place

-- Multi-node classification, built once all mods are loaded:
--   parts[node] = item to place instead (nil value text = no single item known)
--   multi[node] = true for nodes that are a whole item but place more nodes (beds:bed_bottom)
local parts, multi
local function classify()
	if parts then return end
	parts, multi = {}, {}
	for name, def in pairs(core.registered_nodes) do
		local g = def.groups or {}
		local drop = type(def.drop) == "string" and def.drop ~= "" and def.drop:match("^%S+") or nil
		drop = drop and (core.registered_aliases[drop] or drop)
		local hidden = (g.not_in_creative_inventory or 0) > 0
		if (g.bed or 0) > 0 then
			if hidden then
				parts[name] = drop ~= name and drop or false
				if drop and core.registered_nodes[drop] then multi[drop] = true end
			else
				multi[name] = true
			end
		elseif hidden and drop and drop ~= name and core.registered_items[drop]
			and not core.registered_nodes[drop] then
			-- a node only an item's on_place makes (door halves): placing it directly skips that logic
			parts[name] = drop
		end
	end
	-- the invisible upper half of minetest_game doors
	if core.registered_nodes["doors:hidden"] then parts["doors:hidden"] = false end
end

-- why a node must not be placed directly by the build tools, or nil
function place.refusal(name)
	classify()
	local item = parts[name]
	if item then
		return ("'%s' is only one part of %s: place the whole item with place_item (name=%s)"):format(
			name, item, item)
	elseif item == false then
		return ("'%s' is only one part of a door, bed or similar object: place the whole item "
			.. "(e.g. doors:door_wood) with place_item"):format(name)
	elseif multi[name] then
		return ("'%s' places more than one node: use place_item"):format(name)
	end
end

-- resolved item name if 'name' must go through place_item (items that are no node, beds), else nil
function place.routed(name)
	if type(name) ~= "string" then return nil end
	name = name:trim()
	name = core.registered_aliases[name] or name
	if core.registered_nodes[name] then
		classify()
		return multi[name] and name or nil
	end
	return core.registered_items[name] and name ~= "" and name or nil
end
-- area around the position compared before and after placing: multi-node objects reach a few nodes out
local REACH_H, REACH_DOWN, REACH_UP = 2, 1, 3

-- resolve an item name that can be placed: a node, or an item with its own on_place (doors, beds)
local function placeable_name(name, argname)
	if type(name) ~= "string" or name == "" then
		util.fail("'%s' must be an item name string", argname)
	end
	name = name:trim()
	name = core.registered_aliases[name] or name
	local def = core.registered_items[name]
	if not def or name == "" or name == "air" or name == "ignore" then
		util.fail("unknown item '%s' (use search_items to find valid names)", name)
	end
	if not core.registered_nodes[name] and (not def.on_place or def.on_place == core.item_place) then
		util.fail("'%s' is not a placeable item", name)
	end
	classify()
	local refusal = core.registered_nodes[name] and not multi[name] and place.refusal(name)
	if refusal then util.fail("%s", refusal) end
	return name, def
end

-- side of pos the player is on (horizontal), the default facing
local function facing_toward_player(player, pos)
	local d = vector.subtract(player:get_pos(), pos)
	if math.abs(d.x) > math.abs(d.z) then
		return d.x > 0 and "east" or "west"
	end
	return d.z >= 0 and "north" or "south"
end

-- proxy of the player ObjectRef with an overridden look direction; methods called on it run on the real
-- player, so everything but the look direction (and sneak) behaves like the player placing it
local function make_placer(player, look)
	local overrides = {
		get_look_dir = function() return vector.copy(look) end,
		get_look_horizontal = function() return core.dir_to_yaw(look) end,
		get_look_vertical = function()
			return look.y > 0 and -math.pi / 2 or look.y < 0 and math.pi / 2 or 0
		end,
		-- sneak: never right-click (open) whatever the placement points at
		get_player_control = function()
			local ctrl = player:get_player_control()
			ctrl.sneak = true
			return ctrl
		end,
	}
	local proxy = {}
	return setmetatable(proxy, {
		__index = function(_, key)
			if overrides[key] then return overrides[key] end
			local v = player[key]
			if type(v) ~= "function" then return v end
			return function(self, ...)
				if self == proxy then self = player end
				return v(self, ...)
			end
		end,
	})
end

local function snapshot(minp, maxp)
	local nodes = {}
	for z = minp.z, maxp.z do
		for y = minp.y, maxp.y do
			for x = minp.x, maxp.x do
				local p = vector.new(x, y, z)
				nodes[core.hash_node_position(p)] = core.get_node(p)
			end
		end
	end
	return nodes
end

-- place one item; returns a result table for the item (with error = msg when nothing was placed)
local function place_one(playername, player, entry, pos, name, def, facing)
	local res = {pos = util.pos_table(pos), item = name, facing = facing}
	local cur = core.get_node(pos)
	if cur.name == "ignore" then
		res.error = "area not loaded"
		return res
	end
	local cur_def = core.registered_nodes[cur.name]
	if not cur_def or not cur_def.buildable_to then
		res.error = ("position is occupied by %s: clear it first"):format(cur.name)
		return res
	end
	if core.is_protected(pos, playername) then
		res.error = "position is protected"
		return res
	end

	local to_front = rotation.DIRS[facing]
	local placer = make_placer(player, vector.multiply(to_front, -1))
	-- point at the free position itself (it is buildable_to, so the item goes there), from the facing
	-- side: wall-mounted nodes then hang on the side opposite of facing
	local pointed = {type = "node", under = vector.copy(pos), above = vector.add(pos, to_front)}

	local minp = vector.subtract(pos, vector.new(REACH_H, REACH_DOWN, REACH_H))
	local maxp = vector.add(pos, vector.new(REACH_H, REACH_UP, REACH_H))
	core.load_area(minp, maxp)
	local before = snapshot(minp, maxp)

	local on_place = def.on_place or core.item_place
	local ok, err = pcall(on_place, ItemStack(name), placer, pointed)

	-- record whatever changed, also when on_place failed halfway
	local placed = {}
	for z = minp.z, maxp.z do
		for y = minp.y, maxp.y do
			for x = minp.x, maxp.x do
				local p = vector.new(x, y, z)
				local old = before[core.hash_node_position(p)]
				local new = core.get_node(p)
				if new.name ~= old.name or new.param2 ~= old.param2 then
					entry:add_node_snapshot(p, old)
					local part = {pos = util.pos_table(p), name = new.name}
					if vector.equals(p, pos) then
						part.orientation = rotation.describe(new.name, new.param2)
					end
					placed[#placed + 1] = part
				end
			end
		end
	end

	if not ok then
		res.error = "placing failed: " .. tostring(err)
	end
	if #placed > 0 then
		res.placed = placed
	elseif not res.error then
		res.error = "nothing was placed: the item needs more free space around the position (doors 2 high, "
			.. "beds 2 long), or the space it needs is protected"
		if not core.registered_nodes[name] then
			res.error = res.error .. ", or it is not an item that places anything"
		end
	end
	return res
end

-- validated placement {pos, name, def, facing} (facing defaults to the player's side)
function place.entry(player, pos, name, facing, argname)
	argname = argname or "item"
	local def
	name, def = placeable_name(name, argname .. ".name")
	facing = facing and rotation.parse_dir_name(facing, argname .. ".facing") or facing_toward_player(player, pos)
	return {pos = pos, name = name, def = def, facing = facing}
end

-- place validated entries in order, as one undo step; returns the per-item results and the success count
function place.place_list(playername, list)
	local player = util.get_player(playername)
	local entry = llm.undo.begin(playername, "place_item")
	local results, ok_count = {}, 0
	for i, it in ipairs(list) do
		results[i] = place_one(playername, player, entry, it.pos, it.name, it.def, it.facing)
		if not results[i].error then ok_count = ok_count + 1 end
	end
	llm.undo.commit(entry)
	return results, ok_count
end

llm.register_tool("place_item", {
	description = "Place items like a player does, running the item's own placement logic. Use it for doors "
		.. "(e.g. doors:door_wood), beds and other objects made of several nodes: all their parts, variants "
		.. "(double door wings: place the second door next to the first) and metadata are set correctly. "
		.. "Never place their parts (doors:door_wood_a, doors:hidden, beds:bed_top) with the other tools. "
		.. "Give the bottom/foot position; it must be free (air or plants). Max " .. MAX_ITEMS .. " items, "
		.. "placed in order.",
	parameters = {
		type = "object",
		properties = {
			items = {
				type = "array",
				items = {
					type = "object",
					properties = {
						x = {type = "integer"}, y = {type = "integer"}, z = {type = "integer"},
						name = S.node("item name as in the inventory, e.g. doors:door_wood or beds:bed"),
						facing = {
							type = "string", enum = {"north", "south", "east", "west", "up", "down"},
							description = "the side a player stands on to place it, its front faces there. "
								.. "Doors: the side you walk in from (usually the outside). Beds: the foot "
								.. "end, the bed extends to the other side. Default: toward the player",
						},
					},
					required = {"x", "y", "z", "name"},
				},
			},
		},
		required = {"items"},
	},
	func = function(playername, args)
		if type(args.items) ~= "table" or #args.items == 0 then util.fail("'items' must be a non-empty list") end
		if #args.items > MAX_ITEMS then util.fail("too many items (max %d)", MAX_ITEMS) end
		local player = util.get_player(playername)
		-- validate everything before placing anything
		local list = {}
		for i, it in ipairs(args.items) do
			local argname = "items[" .. i .. "]"
			list[i] = place.entry(player, util.pos(it.pos or it, argname), it.name, it.facing, argname)
		end

		local results, ok_count = place.place_list(playername, list)
		if #results == 1 then return results[1] end
		return {placed = ok_count, failed = #results - ok_count, items = results}
	end,
})
