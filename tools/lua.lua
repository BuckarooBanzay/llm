-- Unrestricted Lua execution for server admins
local util = llm.util

local MAX_OUTPUT = 8000

llm.register_tool("run_lua", {
	privs = {server = true},
	description = "Run arbitrary Lua code on the server (full API access, not sandboxed). Use for procedural "
		.. "builds (loops, spirals, patterns). Available: core (Luanti API), vector, player (ObjectRef), "
		.. "playername, pos (player position, rounded), print(...) to produce output, "
		.. "set_node(pos, name_or_node) and get_node(pos) which are protection-checked and undoable, "
		.. "build(pos1, pos2, function(x,y,z) return name[, param2] end) for fast undoable bulk writes. "
		.. "Direct core.set_node calls work but cannot be undone. The return value is included in the result.",
	parameters = {
		type = "object",
		properties = {code = {type = "string", description = "Lua code (Lua 5.1 / LuaJIT)"}},
		required = {"code"},
	},
	func = function(playername, args)
		if not core.check_player_privs(playername, {server = true}) then
			util.fail("run_lua requires the server privilege")
		end
		if type(args.code) ~= "string" or args.code:trim() == "" then
			util.fail("'code' must be a non-empty string")
		end

		local fn, err = loadstring(args.code, "=run_lua")
		if not fn then
			util.fail("syntax error: %s", err)
		end

		local output = {}
		local outlen = 0
		local entry = llm.undo.begin(playername, "run_lua")
		local player = core.get_player_by_name(playername)

		local env = setmetatable({}, {__index = _G})
		env.player = player
		env.playername = playername
		env.pos = player and vector.round(player:get_pos())
		env.print = function(...)
			local parts = {}
			for i = 1, select("#", ...) do
				parts[i] = tostring((select(i, ...)))
			end
			local line = table.concat(parts, "\t")
			outlen = outlen + #line
			if outlen <= MAX_OUTPUT then
				output[#output + 1] = line
			end
		end
		env.get_node = function(p)
			return core.get_node(vector.round(p))
		end
		env.set_node = function(p, node)
			p = vector.round(p)
			if type(node) == "string" then node = {name = node} end
			node.name = util.build_node(node.name)
			local task_area = util.task_area()
			if core.is_protected(p, playername)
					or (task_area and not util.in_area(task_area, p.x, p.y, p.z)) then
				return false
			end
			entry:add_node(p)
			core.set_node(p, node)
			return true
		end
		env.build = function(p1, p2, cb)
			return llm.vm.write(playername, util.pos(p1, "pos1"), util.pos(p2, "pos2"), cb, {undo = entry})
		end

		setfenv(fn, env)
		local ok, res = xpcall(fn, debug.traceback)
		llm.undo.commit(entry)

		local result = {}
		if #output > 0 then
			result.output = util.truncate(table.concat(output, "\n"), MAX_OUTPUT)
		end
		if not ok then
			-- keep only the error and the frames inside the submitted code
			local lines = tostring(res):split("\n")
			local kept = {lines[1]}
			for i = 2, #lines do
				if lines[i]:find("run_lua:", 1, true) then kept[#kept + 1] = lines[i] end
			end
			result.error = util.truncate(table.concat(kept, "\n"), 2000)
		elseif res ~= nil then
			result.result = type(res) == "table" and util.truncate(dump(res), 4000) or tostring(res)
		end
		if #entry.parts > 0 then
			result.undoable_changes = entry.size
		end
		if next(result) == nil then
			return "ok (no output)"
		end
		return result
	end,
})
