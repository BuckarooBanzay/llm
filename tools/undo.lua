-- Per-player undo stack of world snapshots (in memory only)
local undo = {}
llm.undo = undo

local MAX_ENTRIES = 20
local MAX_TOTAL = 2000000 -- nodes across all entries of a player

local stacks = {} -- playername -> list of entries

local Entry = {}
Entry.__index = Entry

-- the chat session of the running tool (llm.tool_ctx), if any
local function tool_session()
	return llm.tool_ctx and llm.tool_ctx.session
end

-- entries are tagged with the uid of the chat session whose tool made them (undo_subtask, merge_session)
function undo.begin(playername, label)
	local s = tool_session()
	return setmetatable({
		playername = playername,
		label = label or "change",
		parts = {},
		size = 0,
		seen = {},
		session = s and s.uid,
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

-- grows the work area of the chat session whose tool made the change (shown as a HUD waypoint)
local function track_area(entry)
	local s = tool_session()
	if not s then return end
	llm.tool_ctx.changed = true -- counted as a build call (subtask reports)
	local minp, maxp
	if s.work_area then
		minp, maxp = vector.copy(s.work_area.minp), vector.copy(s.work_area.maxp)
	end
	for _, part in ipairs(entry.parts) do
		local a = part.minp or part.pos
		local b = part.maxp or part.pos
		if not minp then
			minp, maxp = vector.copy(a), vector.copy(b)
		else
			minp = {x = math.min(minp.x, a.x), y = math.min(minp.y, a.y), z = math.min(minp.z, a.z)}
			maxp = {x = math.max(maxp.x, b.x), y = math.max(maxp.y, b.y), z = math.max(maxp.z, b.z)}
		end
	end
	s.work_area = {minp = minp, maxp = maxp}
end

function undo.commit(entry)
	if #entry.parts == 0 then return end
	entry.seen = nil
	track_area(entry)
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
	-- changes of nodes other mods watch (llm.register_on_write)
	local watched, hooked = llm.write_hooks.watched(), {}
	local i = 0
	for z = part.minp.z, part.maxp.z do
		for y = part.minp.y, part.maxp.y do
			local vi = area:index(part.minp.x, y, z)
			for x = part.minp.x, part.maxp.x do
				i = i + 1
				local cid, p2 = part.data[i], part.param2[i]
				if cid ~= ignore and data[vi] ~= ignore then
					if (watched[cid] or watched[data[vi]]) and (cid ~= data[vi] or p2 ~= param2[vi]) then
						hooked[#hooked + 1] = {
							pos = vector.new(x, y, z),
							old = {name = core.get_name_from_content_id(data[vi]), param2 = param2[vi]},
							new = {name = core.get_name_from_content_id(cid), param2 = p2},
						}
					end
					data[vi] = cid
					param2[vi] = p2
				end
				vi = vi + 1
			end
		end
	end
	manip:set_data(data)
	manip:set_param2_data(param2)
	manip:write_to_map(true)
	manip:update_liquids()
	llm.write_hooks.notify(hooked)
end

local function restore(entry)
	for i = #entry.parts, 1, -1 do
		local part = entry.parts[i]
		if part.type == "box" then
			restore_box(part)
		elseif part.node.name ~= "ignore" then
			local old = core.get_node(part.pos)
			core.set_node(part.pos, part.node)
			llm.write_hooks.notify({{pos = part.pos, old = old, new = part.node}})
		end
	end
end

-- reverts the last steps entries; with uid only the entries of that chat session
function undo.undo(playername, steps, uid)
	local stack = stacks[playername] or {}
	local done = {}
	local i = #stack
	while #done < steps and i >= 1 do
		local entry = stack[i]
		if not uid or entry.session == uid then
			table.remove(stack, i)
			restore(entry)
			done[#done + 1] = entry.label
		end
		i = i - 1
	end
	return done, uid and undo.count_session(playername, uid) or #stack
end

-- reverts all entries of a chat session, newest first
function undo.undo_session(playername, uid)
	return undo.undo(playername, math.huge, uid)
end

-- number of entries of a chat session
function undo.count_session(playername, uid)
	local n = 0
	for _, e in ipairs(stacks[playername] or {}) do
		if e.session == uid then n = n + 1 end
	end
	return n
end

-- merges the entries of a chat session (a finished subtask) into one, at the place of its newest entry, so a
-- build split into subtasks does not push older steps off the stack
function undo.merge_session(playername, uid, label)
	local stack = stacks[playername]
	if not stack then return end
	local merged, last
	for i, e in ipairs(stack) do
		if e.session == uid then
			if not merged then
				merged = setmetatable({playername = playername, label = label or e.label, parts = {}, size = 0,
					session = uid}, Entry)
			end
			for _, part in ipairs(e.parts) do merged.parts[#merged.parts + 1] = part end
			merged.size = merged.size + e.size
			last = i
		end
	end
	if not merged then return end
	local res = {}
	for i, e in ipairs(stack) do
		if i == last then
			res[#res + 1] = merged
		elseif e.session ~= uid then
			res[#res + 1] = e
		end
	end
	stacks[playername] = res
end

function undo.count(playername)
	return stacks[playername] and #stacks[playername] or 0
end

core.register_on_leaveplayer(function(player)
	stacks[player:get_player_name()] = nil
end)

llm.register_tool("undo", {
	description = "Revert the most recent world changes made by build tools (node metadata is not restored). "
		.. "In a subtask only its own changes are reverted.",
	parameters = {
		type = "object",
		properties = {
			steps = {type = "integer", description = "number of changes to revert, default 1"},
		},
	},
	func = function(playername, args, ctx)
		local steps = llm.util.int(args.steps, "steps", 1, 1, MAX_ENTRIES)
		local s = ctx and ctx.session
		local done, remaining = undo.undo(playername, steps, s and s.task and s.uid)
		if #done == 0 then
			return "nothing to undo"
		end
		return {reverted = done, remaining_undo_steps = remaining}
	end,
})
