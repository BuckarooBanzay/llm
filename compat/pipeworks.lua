-- pipeworks: tubes and pipes pick their connected shape (tube_1 .. tube_10, pipe_1_empty ..) from their
-- neighbours in after_place_node and after_dig_node, which the build tools (VoxelManip, core.set_node) and
-- undo do not run: a written tube line would stay a row of unconnected stubs, and machines next to it
-- would not connect. A write hook runs pipeworks' own scan for every changed tube, pipe or device.
-- Devices whose after_place_node stores the placer (owner of filter injectors, wielders and teleport
-- tubes, and the wielders' facing) go through place_item.

-- node name -> {tube = true, pipe = true}
local kinds = {}

local function kind_of(name, def)
	local g = def.groups or {}
	local k = {}
	if (g.tube or 0) > 0 or (g.tubedevice or 0) > 0 or def.tube then
		k.tube = true
	end
	if (g.pipe or 0) > 0 or def.pipe_connections then
		k.pipe = true
	end
	if k.tube or k.pipe then
		kinds[name] = k
	end
end

-- after_place_node that reads the placer
local SETUP = {
	"pipeworks:filter", "pipeworks:mese_filter", "pipeworks:digiline_filter",
	"pipeworks:nodebreaker_off", "pipeworks:deployer_off", "pipeworks:dispenser_off",
	"pipeworks:teleport_tube_1",
}

core.register_on_mods_loaded(function()
	for name, def in pairs(core.registered_nodes) do
		kind_of(name, def)
	end
	local names = {}
	for name in pairs(kinds) do
		names[#names + 1] = name
	end
	if #names == 0 then return end

	llm.register_on_write({
		nodes = names,
		on_change = function(pos, oldnode, newnode)
			local old, new = kinds[oldnode.name] or {}, kinds[newnode.name] or {}
			-- the node itself and its 6 neighbours
			if old.tube or new.tube then
				pipeworks.scan_for_tube_objects(pos)
			end
			if (old.pipe or new.pipe) and pipeworks.scan_for_pipe_objects then
				pipeworks.scan_for_pipe_objects(pos)
			end
		end,
	})

	for _, name in ipairs(SETUP) do
		if core.registered_nodes[name] then
			llm.place.register_setup_item(name)
		end
	end
end)
