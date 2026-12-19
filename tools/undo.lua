-- Per-player undo stack of world snapshots (in memory only)
local undo = {}
llm.undo = undo

local MAX_ENTRIES = 20
local MAX_TOTAL = 2000000 -- nodes across all entries of a player

local stacks = {} -- playername -> list of entries

local Entry = {}
Entry.__index = Entry

function undo.begin(playername, label)
	return setmetatable({
		playername = playername,
		label = label or "change",
		parts = {},
		size = 0,
		seen = {},
	}, Entry)
end

-- snapshot a box from already-read voxelmanip data
function Entry:add_box(minp, maxp, data, param2, area)
	local d, p = {}, {}
	local i = 0
	for z = minp.z, maxp.z do
		for y = minp.y, maxp.y do
			local vi = area:index(minp.x, y, z)
			for _ = minp.x, maxp.x do
				i = i + 1
				d[i] = data[vi]
				p[i] = param2[vi]
				vi = vi + 1
			end
		end
	end
	self.parts[#self.parts + 1] = {
		type = "box", minp = vector.copy(minp), maxp = vector.copy(maxp), data = d, param2 = p,
	}
	self.size = self.size + i
end

-- snapshot a single node (only the first time it is seen in this entry)
function Entry:add_node(pos)
	local h = core.hash_node_position(pos)
	if self.seen[h] then return end
	self.seen[h] = true
	self.parts[#self.parts + 1] = {type = "node", pos = vector.copy(pos), node = core.get_node(pos)}
	self.size = self.size + 1
end

-- record a node state taken earlier (for changes made by code that does not go through the build tools,
-- e.g. an item's on_place); only the first state recorded for a position counts
function Entry:add_node_snapshot(pos, node)
	local h = core.hash_node_position(pos)
	if self.seen[h] then return end
	self.seen[h] = true
	self.parts[#self.parts + 1] = {type = "node", pos = vector.copy(pos), node = node}
	self.size = self.size + 1
end

function undo.commit(entry)
	if #entry.parts == 0 then return end
	entry.seen = nil
	local stack = stacks[entry.playername] or {}
	stacks[entry.playername] = stack
	stack[#stack + 1] = entry

	local total = 0
	for _, e in ipairs(stack) do total = total + e.size end
	while #stack > 1 and (#stack > MAX_ENTRIES or total > MAX_TOTAL) do
		total = total - stack[1].size
		table.remove(stack, 1)
	end
	if #stack == 1 and total > MAX_TOTAL then
		stack[1] = nil
	end
end

local function restore_box(part)
	local manip = core.get_voxel_manip()
	local e1, e2 = manip:read_from_map(part.minp, part.maxp)
	local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
	local data = manip:get_data()
	local param2 = manip:get_param2_data()
	local ignore = core.CONTENT_IGNORE
	local i = 0
	for z = part.minp.z, part.maxp.z do
		for y = part.minp.y, part.maxp.y do
			local vi = area:index(part.minp.x, y, z)
			for _ = part.minp.x, part.maxp.x do
				i = i + 1
				if part.data[i] ~= ignore and data[vi] ~= ignore then
					data[vi] = part.data[i]
					param2[vi] = part.param2[i]
				end
				vi = vi + 1
			end
		end
	end
	manip:set_data(data)
	manip:set_param2_data(param2)
	manip:write_to_map(true)
	manip:update_liquids()
end

local function restore(entry)
	for i = #entry.parts, 1, -1 do
		local part = entry.parts[i]
		if part.type == "box" then
			restore_box(part)
		elseif part.node.name ~= "ignore" then
			core.set_node(part.pos, part.node)
		end
	end
end

function undo.undo(playername, steps)
	local stack = stacks[playername] or {}
	local done = {}
	for _ = 1, steps do
		local entry = table.remove(stack)
		if not entry then break end
		restore(entry)
		done[#done + 1] = entry.label
	end
	return done, #stack
end

function undo.count(playername)
	return stacks[playername] and #stacks[playername] or 0
end

core.register_on_leaveplayer(function(player)
	stacks[player:get_player_name()] = nil
end)

llm.register_tool("undo", {
	description = "Revert the most recent world changes made by build tools (node metadata is not restored).",
	parameters = {
		type = "object",
		properties = {
			steps = {type = "integer", description = "number of changes to revert, default 1"},
		},
	},
	func = function(playername, args)
		local steps = llm.util.int(args.steps, "steps", 1, 1, MAX_ENTRIES)
		local done, remaining = undo.undo(playername, steps)
		if #done == 0 then
			return "nothing to undo"
		end
		return {reverted = done, remaining_undo_steps = remaining}
	end,
})
