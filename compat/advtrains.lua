-- advtrains: trains drive on advtrains' node database (advtrains.ndb), not on the map. Its tracks register
-- themselves in after_place_node, which the build tools (VoxelManip, core.set_node) and undo do not run,
-- and core.set_node over a track does not clear it. Keep the database in sync through a write hook and
-- let place_item use the track placers the way a player does (pointing at the ground).

local function in_group(name, group)
	return core.get_item_group(name, group) > 0
end

local function track_privs(playername)
	return core.check_player_privs(playername, {track_builder = true})
		or core.check_player_privs(playername, {protection_bypass = true})
end

llm.register_on_write({
	-- tracks, bumpers, ATC rails, signals: everything advtrains keeps in its node database
	nodes = {"group:save_in_at_nodedb"},
	check = function(playername, pos, oldnode, newnode)
		if (in_group(oldnode.name, "advtrains_track") or in_group(newnode.name, "advtrains_track"))
				and not track_privs(playername) then
			return "building or removing tracks needs the track_builder privilege"
		end
		if in_group(oldnode.name, "save_in_at_nodedb") then
			-- a train on it, a track circuit break or a signal influence point
			local ok, reason = advtrains.can_dig_or_modify_track(pos)
			if not ok then
				return ("%s at %s: %s"):format(oldnode.name, core.pos_to_string(pos), reason or "can't be changed")
			end
		end
	end,
	on_change = function(pos, oldnode, newnode)
		-- stores tracked nodes and clears the entry for any other node
		advtrains.ndb.update(pos, newnode)
		if in_group(oldnode.name, "save_in_at_nodedb") and not in_group(newnode.name, "save_in_at_nodedb") then
			-- trains that planned their path over the removed track must look again
			advtrains.invalidate_all_paths_ahead(pos)
		end
	end,
})

-- whether a track's after_place_node is the generic one of advtrains.register_tracks, which only updates
-- the node database (the write hook does that); ATC, LuaATC, stop and detector rails set up metadata in
-- their own and must be placed with their placer item
local function plain_track(def)
	local fn = def.after_place_node
	if not fn then return true end
	local info = debug.getinfo(fn, "S")
	return info and info.short_src and info.short_src:match("advtrains[/\\]tracks%.lua$") ~= nil
end

core.register_on_mods_loaded(function()
	for name, def in pairs(core.registered_nodes) do
		if in_group(name, "advtrains_track") and plain_track(def) then
			-- straight, curve, switch, slope, crossing and bumper nodes: set_nodes may write them with param2
			llm.place.register_direct_node(name)
		end
	end
	for name, def in pairs(core.registered_items) do
		-- the track placers (they auto-connect to neighbouring tracks) and the slope placers place at
		-- pointed_thing.above
		if in_group(name, "advtrains_trackplacer") or
				(name:match("_slopeplacer$") and def.on_place and def.on_place ~= core.item_place
				and core.registered_nodes[name:gsub("_slopeplacer$", "_vst1")]) then
			llm.place.register_floor_item(name)
		end
	end
end)

local MP = core.get_modpath("llm") .. "/compat"
dofile(MP .. "/advtrains_route.lua")
dofile(MP .. "/advtrains_track.lua")
dofile(MP .. "/advtrains_train.lua")
