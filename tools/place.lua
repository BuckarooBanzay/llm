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
--   items[item] = "door" | "bed": the whole items of the parts above
--   floor_doors[node] = true for nodes whose on_place puts them at pointed_thing.above and checks the
--     space above that (node doors, elevator cabins): placed pointing at the node below the position
local parts, multi, items, floor_doors

-- nodes that only work when placed through their item: their after_place_node sets them up (the elevator
-- motor registers its shaft, a cabin writes the placeholder above itself and connects to the motor).
-- Placed directly they would stay dead. kind: "other"; floor = placed like floor_doors.
local SETUP_ITEMS = {
	["elevator:motor"] = {},
	["elevator:elevator_off"] = {floor = true},
}
-- states and parts only that code writes: node -> item to place instead (false: none)
local SETUP_PARTS = {
	["elevator:elevator_on"] = "elevator:elevator_off",
	["elevator:placeholder"] = false,
}

-- door nodes that are their own item and whose on_place writes an upper "<name>_top" node, like the
-- sliding doors of scifi_nodes (<color>_door_closed + _closed_top, opened: _door_opened + _opened_top)
-- items (registered by other code with place.register_floor_item) that go to pointed_thing.above and need
-- the node below, like rails: placed pointing at the node below the position
local floor_items = {}

-- Mark an item as placed on the floor: place_item points at the node below the position, as a player
-- placing it on the ground does (track placers of advtrains)
function place.register_floor_item(name)
	floor_items[name] = true
end

-- nodes the build tools may write directly although they look like a part of an item (hidden, dropping a
-- craftitem that places them): their item only picks a variant, and a write hook does the rest
local direct_nodes = {}

function place.register_direct_node(name)
	direct_nodes[name] = true
	if parts then
		parts[name], multi[name] = nil, nil
	end
end

-- Mark a node as working only when placed through its item, like SETUP_ITEMS: its after_place_node needs
-- the placer (owner, facing from the look direction). The build tools send it to place_item.
-- opts = {floor = true} to place it pointing at the node below, like floor_doors
function place.register_setup_item(name, opts)
	SETUP_ITEMS[name] = opts or {}
	parts = nil -- classify again
end

local function is_node_door(name, def)
	local g = def.groups or {}
	local drop = type(def.drop) == "string" and def.drop:match("^%S+") or nil
	-- the opened state drops the closed door: it is a state, not an item
	if drop and drop ~= "" and drop ~= name then return false end
	return (g.door or 0) > 0 and (g.not_in_creative_inventory or 0) == 0
		and def.on_place and def.on_place ~= core.item_place and def.on_place ~= core.rotate_node
		and core.registered_nodes[name .. "_top"] ~= nil
end

local function classify()
	if parts then return end
	parts, multi, items, floor_doors = {}, {}, {}, {}
	for name, def in pairs(core.registered_nodes) do
		local g = def.groups or {}
		local drop = type(def.drop) == "string" and def.drop ~= "" and def.drop:match("^%S+") or nil
		drop = drop and (core.registered_aliases[drop] or drop)
		local hidden = (g.not_in_creative_inventory or 0) > 0
		if (g.bed or 0) > 0 then
			if hidden then
				parts[name] = drop ~= name and drop or false
				if drop and core.registered_nodes[drop] then multi[drop] = true end
				if drop then items[drop] = "bed" end
			else
				multi[name] = true
				items[name] = "bed"
			end
		elseif hidden and drop and drop ~= name and core.registered_items[drop]
			and not core.registered_nodes[drop] then
			-- a node only an item's on_place makes (door halves): placing it directly skips that logic
			parts[name] = drop
			items[drop] = items[drop] or ((g.door or 0) > 0 and "door" or "other")
		elseif is_node_door(name, def) then
			multi[name] = true
			items[name] = "door"
			floor_doors[name] = true
		end
	end
	-- the other states and the upper halves of those doors: only the door's own code writes them
	for name in pairs(floor_doors) do
		local opened = name:match("_closed$") and name:gsub("_closed$", "_opened")
		for _, part in ipairs({name .. "_top", opened, opened and (opened .. "_top")}) do
			if part and core.registered_nodes[part] and not multi[part] then
				parts[part] = name
			end
		end
	end
	-- the invisible upper half of minetest_game doors
	if core.registered_nodes["doors:hidden"] then parts["doors:hidden"] = false end
	for name, opts in pairs(SETUP_ITEMS) do
		if core.registered_nodes[name] then
			multi[name] = true
			items[name] = items[name] or "other"
			if opts.floor then floor_doors[name] = true end
		end
	end
	for name, item in pairs(SETUP_PARTS) do
		name = core.registered_aliases[name] or name
		if core.registered_nodes[name] and not multi[name] then parts[name] = item end
	end
	for name in pairs(direct_nodes) do
		parts[name], multi[name] = nil, nil
	end
end

-- items that must be placed with place_item: {item name = "door" | "bed" | "other"}
function place.multi_items()
	classify()
	return items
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
	elseif multi[name] and SETUP_ITEMS[name] then
		return ("'%s' sets itself up when placed (owner, connections): use place_item"):format(name)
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
local function make_placer(player, look, stand)
	local overrides = {
		-- where it stands: core.item_place_node turns facedir nodes by the direction from the placer's
		-- position to the node, so it must agree with the look direction
		get_pos = function() return vector.copy(stand) end,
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
local function place_one(playername, player, entry, pos, name, def, facing, color)
	local res = {pos = util.pos_table(pos), item = name, facing = facing, color = color}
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
	local task_area = util.task_area()
	if task_area and not util.in_area(task_area, pos.x, pos.y, pos.z) then
		res.error = "position is outside the task area " .. util.area_string(task_area)
		return res
	end

	local to_front = rotation.DIRS[facing]
	local placer = make_placer(player, vector.multiply(to_front, -1), vector.add(pos, vector.multiply(to_front, 2)))
	-- point at the free position itself (it is buildable_to, so the item goes there), from the facing
	-- side: wall-mounted nodes then hang on the side opposite of facing
	local pointed = {type = "node", under = vector.copy(pos), above = vector.add(pos, to_front)}
	if floor_doors[name] or floor_items[name] then
		-- these doors go to pointed_thing.above: point at the floor below the position, as a player does
		pointed = {type = "node", under = vector.offset(pos, 0, -1, 0), above = vector.copy(pos)}
	end

	local minp = vector.subtract(pos, vector.new(REACH_H, REACH_DOWN, REACH_H))
	local maxp = vector.add(pos, vector.new(REACH_H, REACH_UP, REACH_H))
	core.load_area(minp, maxp)
	local before = snapshot(minp, maxp)

	local on_place = def.on_place or core.item_place
	local ok, err = pcall(on_place, ItemStack(name), placer, pointed)

	-- record whatever changed, also when on_place failed halfway
	local placed, changes = {}, {}
	for z = minp.z, maxp.z do
		for y = minp.y, maxp.y do
			for x = minp.x, maxp.x do
				local p = vector.new(x, y, z)
				local old = before[core.hash_node_position(p)]
				local new = core.get_node(p)
				if new.name ~= old.name or new.param2 ~= old.param2 then
					entry:add_node_snapshot(p, old)
					changes[#changes + 1] = {pos = p, old = old, new = new}
					-- color the parts that have a palette (undo restores the snapshot taken above)
					if color ~= nil and llm.color.colorable(new.name) then
						local cok, n2, p2 = pcall(llm.color.apply, p, color)
						if cok then
							new = {name = n2, param2 = p2}
						else
							res.error = "coloring failed: " .. tostring(n2)
						end
					end
					local part = {pos = util.pos_table(p), name = new.name}
					if vector.equals(p, pos) then
						part.orientation = rotation.describe(new.name, new.param2)
						part.occupies = llm.footprint.area(new.name, new.param2, p)
					end
					placed[#placed + 1] = part
				end
			end
		end
	end

	-- the item's own code may have kept other mods' databases in sync already (after_place_node), or not
	-- (plain core.set_node): report the changes to the write hooks either way
	llm.write_hooks.notify(changes)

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

place.MAX_ITEMS = MAX_ITEMS
place.item_name = placeable_name

---------------------------------------------------------------------------------------------------
-- orphans: halves of doors and beds whose other half was overwritten (VoxelManip writes run no
-- on_destruct, and core.set_node over doors:hidden leaves the door below)

local kinds -- node name -> "door" | "hidden" | "bed_bottom" | "bed_top" | "door_bottom" | "door_top"
local kind_cids
local function orphan_kinds()
	if kinds then return kinds end
	classify()
	kinds, kind_cids = {}, {}
	-- doors that are their own item (scifi_nodes): closed/opened bottom with a matching _top above
	for name in pairs(floor_doors) do
		local opened = name:match("_closed$") and name:gsub("_closed$", "_opened")
		for _, bottom in ipairs({name, opened}) do
			if bottom and core.registered_nodes[bottom] and core.registered_nodes[bottom .. "_top"] then
				kinds[bottom] = "door_bottom"
				kinds[bottom .. "_top"] = "door_top"
			end
		end
	end
	local doors_api = rawget(_G, "doors")
	local registered_doors = type(doors_api) == "table" and doors_api.registered_doors or {}
	for name, def in pairs(core.registered_nodes) do
		local bed = def.mod_origin == "beds" and (def.groups or {}).bed or 0
		if registered_doors[name] then
			kinds[name] = "door"
		elseif name == "doors:hidden" then
			kinds[name] = "hidden"
		elseif bed == 1 then
			kinds[name] = "bed_bottom"
		elseif bed == 2 then
			kinds[name] = "bed_top"
		end
	end
	for name in pairs(kinds) do kind_cids[core.get_content_id(name)] = true end
	return kinds
end

-- content ids of nodes that have a partner half (for the writers to notice when they overwrite one)
function place.part_cids()
	orphan_kinds()
	return kind_cids
end

local function kind_at(pos)
	return kinds[core.get_node(pos).name]
end

local function is_orphan(pos, node)
	local kind = kinds[node.name]
	if kind == "door" then
		return kind_at(vector.offset(pos, 0, 1, 0)) ~= "hidden"
	elseif kind == "hidden" then
		return kind_at(vector.offset(pos, 0, -1, 0)) ~= "door"
	elseif kind == "door_bottom" then
		return core.get_node(vector.offset(pos, 0, 1, 0)).name ~= node.name .. "_top"
	elseif kind == "door_top" then
		return core.get_node(vector.offset(pos, 0, -1, 0)).name .. "_top" ~= node.name
	elseif kind == "bed_bottom" then
		return kind_at(vector.add(pos, core.facedir_to_dir(node.param2))) ~= "bed_top"
	elseif kind == "bed_top" then
		return kind_at(vector.subtract(pos, core.facedir_to_dir(node.param2))) ~= "bed_bottom"
	end
	return false
end

local NEIGHBOURS = {
	vector.new(0, 1, 0), vector.new(0, -1, 0), vector.new(1, 0, 0),
	vector.new(-1, 0, 0), vector.new(0, 0, 1), vector.new(0, 0, -1),
}

-- After positions that held a door/bed half were overwritten: remove the halves left next to them (into
-- the undo entry). Returns a list of warnings or nil.
function place.fix_orphans(playername, positions, entry)
	orphan_kinds()
	local warnings, more, checked = {}, 0, {}
	local function warn(msg)
		if #warnings < 8 then warnings[#warnings + 1] = msg else more = more + 1 end
	end
	for _, p in ipairs(positions) do
		for _, off in ipairs(NEIGHBOURS) do
			local c = vector.add(p, off)
			local h = core.hash_node_position(c)
			if not checked[h] then
				checked[h] = true
				local node = core.get_node(c)
				if kinds[node.name] and is_orphan(c, node) then
					local where = ("(%d,%d,%d)"):format(c.x, c.y, c.z)
					if core.is_protected(c, playername) then
						warn(("%s at %s lost its other half but is protected, it was left"):format(node.name, where))
					else
						entry:add_node(c)
						core.swap_node(c, {name = "air"})
						core.get_meta(c):from_table(nil)
						warn(("removed %s at %s: its other half was overwritten (place the whole item again with "
							.. "place_item if it should stay)"):format(node.name, where))
					end
				end
			end
		end
	end
	if more > 0 then warnings[#warnings + 1] = ("... and %d more"):format(more) end
	return #warnings > 0 and warnings or nil
end

-- validated placement {pos, name, def, facing} (facing defaults to the player's side)
function place.entry(player, pos, name, facing, argname, color)
	argname = argname or "item"
	local def
	name, def = placeable_name(name, argname .. ".name")
	facing = facing and rotation.parse_dir_name(facing, argname .. ".facing") or facing_toward_player(player, pos)
	if color ~= nil then
		-- fails early for unknown colors and items without a palette
		llm.color.resolve(name, color)
	end
	return {pos = pos, name = name, def = def, facing = facing, color = color}
end

-- place validated entries in order, as one undo step (or into the given undo entry, which the caller
-- commits); returns the per-item results and the success count
function place.place_list(playername, list, undo_entry)
	local player = util.get_player(playername)
	local entry = undo_entry or llm.undo.begin(playername, "place_item")
	local results, ok_count = {}, 0
	for i, it in ipairs(list) do
		results[i] = place_one(playername, player, entry, it.pos, it.name, it.def, it.facing, it.color)
		if not results[i].error then ok_count = ok_count + 1 end
	end
	if not undo_entry then llm.undo.commit(entry) end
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
						color = llm.color.available and {
							type = "string",
							description = "dye color for items with a unifieddyes palette, e.g. dark_blue",
						} or nil,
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
			list[i] = place.entry(player, util.pos(it.pos or it, argname), it.name, it.facing, argname, it.color)
		end

		local results, ok_count = place.place_list(playername, list)
		if #results == 1 then return results[1] end
		return {placed = ok_count, failed = #results - ok_count, items = results}
	end,
})
