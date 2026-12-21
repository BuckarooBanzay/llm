-- Write hooks: mods that keep their own database of node positions (advtrains tracks) must hear about the
-- nodes the build tools write, because VoxelManip and core.set_node writes run no after_place_node and
-- core.set_node no on_dignode. Every writer (llm.vm.write, llm.vm.set_list, place_item, undo) reports
-- the changed nodes whose old or new node is watched.
local hooks = {}
llm.write_hooks = hooks

local defs = {}
local watch -- content id -> list of defs, built on first use (all nodes are registered by then)

-- Register a write hook.
-- def = {
--   nodes = {"group:save_in_at_nodedb", "mymod:node"}, -- names or groups; a change is reported when its
--                                                       -- old or its new node is one of them
--   check = function(playername, pos, oldnode, newnode) return nil | "reason" end, -- optional, before a
--       -- build tool changes the node: a reason refuses the change (skipped and reported like a protected
--       -- node); not asked for undo and for nodes an item's own on_place wrote
--   on_change = function(pos, oldnode, newnode) end, -- after the change is in the map
-- }
function llm.register_on_write(def)
	assert(type(def.nodes) == "table" and #def.nodes > 0, "write hook needs a list of nodes")
	assert(def.check == nil or type(def.check) == "function", "write hook: check must be a function")
	assert(def.on_change == nil or type(def.on_change) == "function", "write hook: on_change must be a function")
	defs[#defs + 1] = def
	watch = nil
end

local function build()
	watch = {}
	for _, def in ipairs(defs) do
		local names = {}
		for _, entry in ipairs(def.nodes) do
			local group = entry:match("^group:(.+)$")
			if group then
				for name, ndef in pairs(core.registered_nodes) do
					if (ndef.groups and ndef.groups[group] or 0) ~= 0 then names[name] = true end
				end
			elseif core.registered_nodes[entry] then
				names[entry] = true
			end
		end
		for name in pairs(names) do
			local cid = core.get_content_id(name)
			watch[cid] = watch[cid] or {}
			table.insert(watch[cid], def)
		end
	end
	return watch
end

-- content id -> list of defs (empty table when nothing is watched: writers test watched[cid] per node)
function hooks.watched()
	return watch or build()
end

-- defs to report a change from old_cid to new_cid to, or nil
function hooks.defs_for(old_cid, new_cid)
	local w = watch or build()
	local a, b = w[old_cid], w[new_cid]
	if not a then return b end
	if not b or a == b then return a end
	local res, seen = {}, {}
	for _, list in ipairs({a, b}) do
		for _, def in ipairs(list) do
			if not seen[def] then
				seen[def] = true
				res[#res + 1] = def
			end
		end
	end
	return res
end

local function node_of(cid, param2)
	return {name = core.get_name_from_content_id(cid), param2 = param2 or 0}
end

-- reason a build tool must not make this change, or nil
function hooks.check(playername, pos, list, old_cid, old_p2, new_cid, new_p2)
	local oldnode, newnode
	for _, def in ipairs(list) do
		if def.check then
			oldnode = oldnode or node_of(old_cid, old_p2)
			newnode = newnode or node_of(new_cid, new_p2)
			local reason = def.check(playername, pos, oldnode, newnode)
			if reason then return reason end
		end
	end
end

-- report changes made: list of {pos =, old = node, new = node}
function hooks.notify(changes)
	for _, c in ipairs(changes) do
		local list = hooks.defs_for(core.get_content_id(c.old.name), core.get_content_id(c.new.name))
		for _, def in ipairs(list or {}) do
			if def.on_change then
				local ok, err = pcall(def.on_change, c.pos, c.old, c.new)
				if not ok then
					core.log("error", "[llm] write hook failed at " .. core.pos_to_string(c.pos) .. ": " .. tostring(err))
				end
			end
		end
	end
end

-- collects refused changes of one write for its result: count and the first reasons
function hooks.refusals()
	return {count = 0, reasons = {}, seen = {}}
end

function hooks.add_refusal(r, reason)
	r.count = r.count + 1
	if not r.seen[reason] and #r.reasons < 4 then
		r.seen[reason] = true
		r.reasons[#r.reasons + 1] = reason
	end
end

function hooks.add_to_result(res, r)
	if r.count > 0 then
		res.skipped_refused = r.count
		res.refused_because = r.reasons
	end
end
