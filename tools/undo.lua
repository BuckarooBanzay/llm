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

local function overlaps(a1, a2, b1, b2)
	return a1.x <= b2.x and b1.x <= a2.x and a1.y <= b2.y and b1.y <= a2.y and a1.z <= b2.z and b1.z <= a2.z
end

local function inside(a, b, x, y, z)
	return x >= a.x and x <= b.x and y >= a.y and y <= b.y and z >= a.z and z <= b.z
end

-- position of the i-th node (1-based, x fastest) of a box part
local function box_pos(part, i)
	local minp, maxp = part.minp, part.maxp
	local sx, sy = maxp.x - minp.x + 1, maxp.y - minp.y + 1
	local j = i - 1
	return minp.x + j % sx, minp.y + math.floor(j / sx) % sy, minp.z + math.floor(j / (sx * sy))
end

local function grow_bounds(entry, a, b)
	if not entry.minp then
		entry.minp, entry.maxp = vector.copy(a), vector.copy(b)
		return
	end
	local minp, maxp = entry.minp, entry.maxp
	minp.x, minp.y, minp.z = math.min(minp.x, a.x), math.min(minp.y, a.y), math.min(minp.z, a.z)
	maxp.x, maxp.y, maxp.z = math.max(maxp.x, b.x), math.max(maxp.y, b.y), math.max(maxp.z, b.z)
end

-- Reduces the snapshots of an entry to the nodes the step changed: one record per position with the state
-- before the step (the first one recorded, later snapshots of a position hold intermediate states), and only
-- where the node differs now. Sets size and the bounds of the changed nodes. Box parts keep their box (for
-- the VoxelManip restore) with a list of indices into it.
local function compact(entry)
	local ignore = core.CONTENT_IGNORE
	local kept, size = {}, 0
	local boxes, nodes_seen = {}, {} -- earlier parts: their positions belong to them
	local function seen_earlier(near, x, y, z)
		for _, b in ipairs(near) do
			if inside(b.minp, b.maxp, x, y, z) then return true end
		end
		return next(nodes_seen) ~= nil and nodes_seen[core.hash_node_position({x = x, y = y, z = z})] ~= nil
	end
	entry.minp, entry.maxp = nil, nil
	for _, part in ipairs(entry.parts) do
		if part.type == "box" then
			local near = {}
			for _, b in ipairs(boxes) do
				if overlaps(b.minp, b.maxp, part.minp, part.maxp) then near[#near + 1] = b end
			end
			local manip = core.get_voxel_manip()
			local e1, e2 = manip:read_from_map(part.minp, part.maxp)
			local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
			local data, param2 = manip:get_data(), manip:get_param2_data()
			local idx, d, p = {}, {}, {}
			local i = 0
			for z = part.minp.z, part.maxp.z do
				for y = part.minp.y, part.maxp.y do
					local vi = area:index(part.minp.x, y, z)
					for x = part.minp.x, part.maxp.x do
						i = i + 1
						local cid, p2 = part.data[i], part.param2[i]
						if cid ~= ignore and (cid ~= data[vi] or p2 ~= param2[vi]) and not seen_earlier(near, x, y, z) then
							idx[#idx + 1], d[#d + 1], p[#p + 1] = i, cid, p2
						end
						vi = vi + 1
					end
				end
			end
			boxes[#boxes + 1] = part
			if #idx > 0 then
				kept[#kept + 1] = {type = "box", minp = part.minp, maxp = part.maxp, idx = idx, data = d, param2 = p}
				size = size + #idx
				grow_bounds(entry, part.minp, part.maxp)
			end
		else
			local pos = part.pos
			local h = core.hash_node_position(pos)
			if not seen_earlier(boxes, pos.x, pos.y, pos.z) then
				nodes_seen[h] = true
				local cur, node = core.get_node(pos), part.node
				if node.name ~= "ignore" and (cur.name ~= node.name or cur.param2 ~= (node.param2 or 0)) then
					kept[#kept + 1] = part
					size = size + 1
					grow_bounds(entry, pos, pos)
				end
			end
		end
	end
	entry.parts, entry.size = kept, size
end

local seq = 0 -- commit counter: orders entries in time, also after merge_session moved them

function undo.commit(entry)
	if #entry.parts == 0 then return end
	entry.seen = nil
	track_area(entry)
	compact(entry)
	if entry.size == 0 then return end
	seq = seq + 1
	entry.first_seq, entry.last_seq = seq, seq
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

-- The nodes in the bounds of entry that a later step still on the stack changed again (any chat), as
-- position hash -> the record of the earliest such step, {part =, k =} (k: index in a box part's lists).
-- Undoing entry leaves those nodes alone and hands its before state on to that record instead.
local function later_changes(stack, entry)
	local later = {}
	for _, e in ipairs(stack) do
		if e ~= entry and e.last_seq > entry.first_seq and overlaps(e.minp, e.maxp, entry.minp, entry.maxp) then
			later[#later + 1] = e
		end
	end
	if #later == 0 then return nil end
	table.sort(later, function(a, b) return a.first_seq < b.first_seq end)
	local res = {}
	local minp, maxp = entry.minp, entry.maxp
	for _, e in ipairs(later) do
		for _, part in ipairs(e.parts) do
			if part.type == "box" then
				if overlaps(part.minp, part.maxp, minp, maxp) then
					for k, i in ipairs(part.idx) do
						local x, y, z = box_pos(part, i)
						if inside(minp, maxp, x, y, z) then
							local h = core.hash_node_position({x = x, y = y, z = z})
							if not res[h] then res[h] = {part = part, k = k} end
						end
					end
				end
			elseif inside(minp, maxp, part.pos.x, part.pos.y, part.pos.z) then
				local h = core.hash_node_position(part.pos)
				if not res[h] then res[h] = {part = part} end
			end
		end
	end
	return res
end

-- the later step now restores the state from before the undone one
local function hand_on(rec, name, param2)
	if rec.part.type == "box" then
		rec.part.data[rec.k] = core.get_content_id(name)
		rec.part.param2[rec.k] = param2
	else
		rec.part.node = {name = name, param2 = param2}
	end
end

local function restore_box(part, later, kept)
	local manip = core.get_voxel_manip()
	local e1, e2 = manip:read_from_map(part.minp, part.maxp)
	local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
	local data = manip:get_data()
	local param2 = manip:get_param2_data()
	local ignore = core.CONTENT_IGNORE
	-- changes of nodes other mods watch (llm.register_on_write)
	local watched, hooked = llm.write_hooks.watched(), {}
	local changed = false
	for k, i in ipairs(part.idx) do
		local x, y, z = box_pos(part, i)
		local cid, p2 = part.data[k], part.param2[k]
		local h = later and core.hash_node_position({x = x, y = y, z = z})
		if h and later[h] then
			kept[h] = true
			hand_on(later[h], core.get_name_from_content_id(cid), p2)
		else
			local vi = area:index(x, y, z)
			if data[vi] ~= ignore and (cid ~= data[vi] or p2 ~= param2[vi]) then
				if watched[cid] or watched[data[vi]] then
					hooked[#hooked + 1] = {
						pos = vector.new(x, y, z),
						old = {name = core.get_name_from_content_id(data[vi]), param2 = param2[vi]},
						new = {name = core.get_name_from_content_id(cid), param2 = p2},
					}
				end
				data[vi] = cid
				param2[vi] = p2
				changed = true
			end
		end
	end
	if not changed then return end
	manip:set_data(data)
	manip:set_param2_data(param2)
	manip:write_to_map(true)
	manip:update_liquids()
	llm.write_hooks.notify(hooked)
end

-- returns the number of nodes left alone because a later step changed them again
local function restore(stack, entry)
	local later = later_changes(stack, entry)
	local kept = {}
	for i = #entry.parts, 1, -1 do
		local part = entry.parts[i]
		if part.type == "box" then
			restore_box(part, later, kept)
		else
			local h = later and core.hash_node_position(part.pos)
			if h and later[h] then
				kept[h] = true
				hand_on(later[h], part.node.name, part.node.param2 or 0)
			else
				local old = core.get_node(part.pos)
				core.set_node(part.pos, part.node)
				llm.write_hooks.notify({{pos = part.pos, old = old, new = part.node}})
			end
		end
	end
	local n = 0
	for _ in pairs(kept) do n = n + 1 end
	return n
end

-- scope: nil (all entries), a chat session uid or a set of uids
local function in_scope(scope, uid)
	if scope == nil then return true end
	if type(scope) == "table" then return uid ~= nil and scope[uid] == true end
	return uid == scope
end

-- Reverts the last steps entries in scope (see in_scope). Returns the labels of the reverted entries, the
-- number of entries left in scope and the number of nodes left alone because a later step of another entry
-- changed them again.
function undo.undo(playername, steps, scope)
	local stack = stacks[playername] or {}
	local done, kept = {}, 0
	local i = #stack
	while #done < steps and i >= 1 do
		local entry = stack[i]
		if in_scope(scope, entry.session) then
			table.remove(stack, i)
			kept = kept + restore(stack, entry)
			done[#done + 1] = entry.label
		end
		i = i - 1
	end
	return done, scope and undo.count_session(playername, scope) or #stack, kept
end

-- reverts all entries of a chat session, newest first
function undo.undo_session(playername, uid)
	return undo.undo(playername, math.huge, uid)
end

-- number of entries in scope (a chat session uid or a set of uids)
function undo.count_session(playername, scope)
	local n = 0
	for _, e in ipairs(stacks[playername] or {}) do
		if in_scope(scope, e.session) then n = n + 1 end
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
					session = uid, first_seq = e.first_seq, last_seq = e.last_seq}, Entry)
			end
			for _, part in ipairs(e.parts) do merged.parts[#merged.parts + 1] = part end
			merged.size = merged.size + e.size
			merged.first_seq = math.min(merged.first_seq, e.first_seq)
			merged.last_seq = math.max(merged.last_seq, e.last_seq)
			grow_bounds(merged, e.minp, e.maxp)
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

-- what the undo tool reverts in chat session s: its own steps and, in a top-level chat, those of its
-- subtasks that are not running (their entries are merged into one when they finish); nil (all) without
-- a chat session
local function tool_scope(playername, s)
	if not s then return nil end
	local scope = {[s.uid] = true}
	if not s.task then
		for _, st in ipairs(s.subtasks or {}) do
			local c = llm.session.by_uid(playername, st.uid)
			if not (c and c.busy) then scope[st.uid] = true end
		end
	end
	return scope
end

llm.register_tool("undo", {
	description = "Revert the most recent world changes made by build tools in this chat (and its finished "
		.. "subtasks); changes of the player's other chats are not touched. Nodes a later step changed again "
		.. "are left as they are. Node metadata is not restored.",
	parameters = {
		type = "object",
		properties = {
			steps = {type = "integer", description = "number of changes to revert, default 1"},
		},
	},
	func = function(playername, args, ctx)
		local steps = llm.util.int(args.steps, "steps", 1, 1, MAX_ENTRIES)
		local done, remaining, kept = undo.undo(playername, steps, tool_scope(playername, ctx and ctx.session))
		if #done == 0 then
			return "nothing to undo"
		end
		local res = {reverted = done, remaining_undo_steps = remaining}
		if kept > 0 then
			res.kept_later_changes = kept
			res.note = "nodes changed again by a later step (e.g. of another chat) were left as they are"
		end
		return res
	end,
})
