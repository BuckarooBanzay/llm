-- Subtasks: a chat hands part of a large job to a child chat (its own tab, context and tool budget) and gets a
-- short report back. A child is an ordinary session with parent_uid, depth and task = {title, instructions, area,
-- status, report}; the parent's s.subtasks lists {id, uid, title} of the children it started.
local session = llm.session
local util = llm.util

local subtask = {}
llm.subtask = subtask

local MAX_REPORT = 3000
local MAX_TITLE = 32

-- child uid -> list of fn(report), called when the child's run ends (in memory only: nothing waits after a restart)
local waiters = {}

local function mode()
	return llm.config().subtasks
end

-- the tools are offered to top-level chats only (no recursion)
local function in_top_chat(s)
	return not s.task and mode() ~= "off"
end

local function str(v)
	return type(v) == "string" and v:trim() or ""
end

local function area_arg(v, argname)
	if v == nil then return nil end
	if type(v) ~= "table" or v.pos1 == nil or v.pos2 == nil then
		util.fail("'%s' must be {pos1, pos2}", argname)
	end
	local minp, maxp = vector.sort(util.pos(v.pos1, argname .. ".pos1"), util.pos(v.pos2, argname .. ".pos2"))
	return {minp = minp, maxp = maxp}
end

local function overlaps(a, b)
	return a.minp.x <= b.maxp.x and b.minp.x <= a.maxp.x and a.minp.y <= b.maxp.y and b.minp.y <= a.maxp.y
		and a.minp.z <= b.maxp.z and b.minp.z <= a.maxp.z
end

-- the open child tabs of a chat
local function children(playername, parent)
	local res = {}
	for _, c in ipairs(session.get_pdata(playername).sessions) do
		if c.parent_uid == parent.uid then res[#res + 1] = c end
	end
	return res
end

local function running_children(playername, parent)
	local res = {}
	for _, c in ipairs(children(playername, parent)) do
		if c.busy then res[#res + 1] = c end
	end
	return res
end

local function find_child(playername, parent, id)
	id = tonumber(id)
	for _, c in ipairs(children(playername, parent)) do
		if c.id == id then return c end
	end
	util.fail("there is no open subtask %s in this chat (use the subtask_id from run_subtask)", tostring(id))
end

-- the last message of the given roles in the child's current run
local function last_text(c, roles)
	for i = #c.messages, 1, -1 do
		local m = c.messages[i]
		if m.role == "user" then break end
		if roles[m.role] and type(m.content) == "string" and m.content:trim() ~= "" then
			return m.content:trim()
		end
	end
end

local NOTES = {
	limit = "the subtask used up its tool steps before it finished: continue_subtask lets it go on, or finish the "
		.. "part yourself",
	error = "the subtask stopped with an error: continue_subtask retries it, or finish the part yourself",
	stopped = "the subtask was stopped",
	closed = "the player closed the subtask's tab",
}

-- the report for the parent: the child's last reply plus what the engine saw itself
local function build_report(c, outcome)
	local r = {subtask_id = c.id, title = c.task.title, status = outcome}
	r.report = util.truncate(last_text(c, {assistant = true}) or "(no reply)", MAX_REPORT)
	if outcome ~= "done" then
		r.note = NOTES[outcome]
		r.error = last_text(c, {error = true})
	end
	local a = c.work_area
	r.changed_area = a and {minp = util.pos_table(a.minp), maxp = util.pos_table(a.maxp)} or "nothing changed"
	local run = c.run or {}
	r.build_calls = run.build_calls or 0
	r.failed_tool_calls = run.failed_tools or 0
	r.steps = c.step or 0
	return r
end

llm.register_on_session_update(function(playername, s, event)
	if not (event and event.finished and s.task) or event.finished == "question" then return end
	local report = build_report(s, event.finished)
	s.task.status = event.finished
	s.task.report = report
	-- its cost goes into the summary of the parent's run, if that is still going on
	local parent = s.parent_uid and session.by_uid(playername, s.parent_uid)
	if s.run and parent and parent.run and (parent.busy or parent.waiting) then
		session.stop_clock(s.run) -- a closed tab did not stop its clock
		parent.run.subtasks[#parent.run.subtasks + 1] = {id = s.id, title = s.task.title, status = event.finished,
			input = s.run.input, output = s.run.output, active_us = s.run.active_us}
	end
	-- one undo step per subtask, so a build split into subtasks keeps the stack short
	llm.undo.merge_session(playername, s.uid, "subtask " .. s.id .. ": " .. s.task.title)
	local list = waiters[s.uid]
	waiters[s.uid] = nil
	-- the parent reports the result: no chat notification for this run (hud.lua)
	s.task.delivered = list ~= nil or nil
	session.save(playername)
	for _, fn in ipairs(list or {}) do fn(report) end
end)

-- the [context: ...] line of the parent's latest message
local function parent_context(parent)
	for i = #parent.messages, 1, -1 do
		local m = parent.messages[i]
		if m.role == "user" and m.context then return m.context end
	end
end

-- opens a child tab and starts it. opts = {title, instructions, area, skills, palette}
local function start_child(playername, parent, opts)
	local pdata = session.get_pdata(playername)
	local c = session.new(playername, pdata, parent)
	local title = opts.title:gsub("%s+", " "):sub(1, MAX_TITLE)
	local text = opts.instructions
	if opts.area then
		text = text .. "\nArea: " .. util.area_string(opts.area) .. " (build only inside it)"
	end
	if opts.palette then
		text = text .. "\nMaterials: " .. opts.palette
	end
	c.title = "↳ " .. title
	c.parent_uid = parent.uid
	c.depth = (parent.depth or 0) + 1
	c.task = {title = title, instructions = text, area = opts.area}
	c.origin = parent.origin
	c.pending_skills = opts.skills
	local ok, err = session.send(playername, c, text, {context = parent_context(parent)})
	if not ok then
		session.close(playername, table.indexof(pdata.sessions, c))
		util.fail("could not start the subtask: %s", tostring(err))
	end
	parent.subtasks = parent.subtasks or {}
	parent.subtasks[#parent.subtasks + 1] = {id = c.id, uid = c.uid, title = title}
	return c
end
subtask.start_child = start_child

-- waits until the given children finish, then calls done(collect(reports)); the parent's stop stops them
local function wait_for(playername, parent, kids, done, collect)
	local reports, pending, titles = {}, 0, {}
	local function finish_wait()
		parent.on_cancel = nil
		parent.subtask_wait = nil
		local res, failed = collect(reports)
		done(res, failed)
	end
	for i, c in ipairs(kids) do
		if c.busy then
			pending = pending + 1
			titles[#titles + 1] = c.task.title
			waiters[c.uid] = waiters[c.uid] or {}
			table.insert(waiters[c.uid], function(report)
				reports[i] = report
				pending = pending - 1
				if pending == 0 then finish_wait() end
			end)
		else
			reports[i] = c.task.report or {subtask_id = c.id, title = c.task.title, status = c.task.status or "idle"}
		end
	end
	if pending == 0 then return finish_wait() end
	parent.subtask_wait = table.concat(titles, ", ")
	parent.status = "waiting for subtask: " .. parent.subtask_wait
	parent.on_cancel = function()
		for _, c in ipairs(kids) do
			if c.busy then session.stop(playername, c) end
		end
	end
	session.notify(playername, parent)
end

-- seams between the finished subtasks of a chat that have an area (seam.lua)
local function seams(playername, parent)
	local parts = {}
	for _, c in ipairs(children(playername, parent)) do
		if not c.busy and c.task and c.task.area then
			parts[#parts + 1] = {id = c.id, title = c.task.title, area = c.task.area}
		end
	end
	if #parts < 2 then return nil end
	return llm.seam.check(parts)
end

local SEAMS_NOTE = "seams: where the areas of finished subtasks touch, doorways (openings with a floor and a "
	.. "lintel) in one part's boundary wall and what is in front of them on the other side; fix the issues"

local function one_report(playername, parent)
	return function(reports)
		local r = reports[1]
		local failed = r.status == "error" or r.status == "stopped" or r.status == "closed"
		local sm = seams(playername, parent)
		if sm then
			-- a copy: the stored report stays as the subtask left it
			local copy = {}
			for k, v in pairs(r) do copy[k] = v end
			copy.seams, copy.seams_note = sm, SEAMS_NOTE
			r = copy
		end
		return r, failed
	end
end

-- sequential mode runs one subtask at a time; parallel mode needs separate areas for subtasks that run together
local function check_running(playername, parent, area, wait, child)
	local running = running_children(playername, parent)
	if mode() == "sequential" or (mode() == "parallel" and wait and not area) then
		for _, c in ipairs(running) do
			if c ~= child then
				util.fail("subtask %d (%s) is still running: wait for it first", c.id, c.task.title)
			end
		end
		return
	end
	if not wait and not area then
		util.fail("a subtask that runs in the background (wait=false) needs an area")
	end
	for _, c in ipairs(running) do
		if c ~= child and (not c.task.area or overlaps(area, c.task.area)) then
			util.fail("the area overlaps the area of running subtask %d (%s): wait for it first or choose an area "
				.. "next to it", c.id, c.task.title)
		end
	end
end

local function wait_arg(args)
	local wait = args.wait ~= false
	if not wait and mode() ~= "parallel" then
		util.fail("wait=false needs the server setting llm.subtasks = parallel")
	end
	return wait
end

local function palette_arg(v)
	if type(v) == "string" then
		return v:trim() ~= "" and v:trim() or nil
	elseif type(v) == "table" then
		return llm.json.encode(v)
	end
end

local function skills_arg(playername, v, parent)
	if v == nil then return nil end
	if type(v) == "string" then v = {v} end
	if type(v) ~= "table" then util.fail("'skills' must be a list of skill names") end
	local res, seen = {}, {}
	for _, name in ipairs(v) do
		name = tostring(name):trim()
		if llm.skill_off(parent, name) then
			util.fail("the player turned skill '%s' off in this chat", name)
		end
		if not llm.skill_available(playername, name) then
			util.fail("unknown skill '%s'", name)
		end
		if not seen[name] then
			seen[name] = true
			res[#res + 1] = name
		end
	end
	return #res > 0 and res or nil
end

llm.register_tool("run_subtask", {
	async = true,
	available = in_top_chat,
	description = "Hand one part of a large job to a subtask: a new chat (its own tab, context and tool steps) that "
		.. "builds it and returns a short report: its reply, the box it changed, build calls, failed tools and "
		.. "steps. The subtask sees only what you pass: give exact coordinates or an area, materials and how the "
		.. "part connects to the rest. It cannot ask questions and cannot start subtasks itself.",
	parameters = {
		type = "object",
		properties = {
			title = {type = "string", description = "short name, shown as the tab title, e.g. 'east tower'"},
			instructions = {type = "string", description = "what to build, where (coordinates), sizes, style "
				.. "and connections to the other parts"},
			area = {
				type = "object",
				description = "optional box the subtask must stay inside (its build tools skip nodes outside it)",
				properties = {pos1 = llm.schema.pos(), pos2 = llm.schema.pos()},
				required = {"pos1", "pos2"},
			},
			skills = {type = "array", items = {type = "string"}, description = "skills to load in the subtask "
				.. "(it gets no others)"},
			palette = {type = "string", description = "materials to use, e.g. 'walls default:brick, roof "
				.. "stairs:stair_wood, floor default:wood' (node names from suggest_palette)"},
			wait = {type = "boolean", description = "false: start it in the background and collect the report "
				.. "with wait_subtasks (only when the server allows parallel subtasks; needs an area). Default true"},
		},
		required = {"title", "instructions"},
	},
	func = function(playername, args, ctx, done)
		local parent = ctx and ctx.session
		if not parent then util.fail("run_subtask only works in a chat session") end
		local cfg = llm.config()
		local title, instructions = str(args.title), str(args.instructions)
		if title == "" then util.fail("'title' is empty") end
		if instructions == "" then util.fail("'instructions' is empty") end
		if (parent.subtasks_started or 0) >= cfg.max_subtasks then
			util.fail("at most %d subtasks per player message (llm.max_subtasks): do the rest yourself",
				cfg.max_subtasks)
		end
		local area = area_arg(args.area, "area")
		local wait = wait_arg(args)
		check_running(playername, parent, area, wait)
		local c = start_child(playername, parent, {title = title, instructions = instructions, area = area,
			skills = skills_arg(playername, args.skills, parent), palette = palette_arg(args.palette)})
		parent.subtasks_started = (parent.subtasks_started or 0) + 1
		if not wait then
			return done({subtask_id = c.id, status = "running",
				note = "collect its report with wait_subtasks before you reply"})
		end
		wait_for(playername, parent, {c}, done, one_report(playername, parent))
	end,
})

llm.register_tool("continue_subtask", {
	async = true,
	available = in_top_chat,
	description = "Let a finished or unfinished subtask go on in its chat (it keeps its context), e.g. after it "
		.. "hit its step limit, failed, or to fix something in its part. Returns a new report.",
	parameters = {
		type = "object",
		properties = {
			id = {type = "integer", description = "subtask_id from run_subtask"},
			message = {type = "string", description = "what to do next; default: continue and finish the task"},
			wait = {type = "boolean", description = "false: run it in the background (parallel mode only)"},
		},
		required = {"id"},
	},
	func = function(playername, args, ctx, done)
		local parent = ctx and ctx.session
		if not parent then util.fail("continue_subtask only works in a chat session") end
		local c = find_child(playername, parent, args.id)
		if c.busy then util.fail("subtask %d is still running", c.id) end
		local wait = wait_arg(args)
		check_running(playername, parent, c.task.area, wait, c)
		local message = str(args.message)
		if message == "" then message = "Continue where you stopped and finish the task." end
		local ok, err = session.send(playername, c, message, {context = parent_context(parent)})
		if not ok then util.fail("could not continue the subtask: %s", tostring(err)) end
		if not wait then
			return done({subtask_id = c.id, status = "running"})
		end
		wait_for(playername, parent, {c}, done, one_report(playername, parent))
	end,
})

llm.register_tool("wait_subtasks", {
	async = true,
	available = function(s) return in_top_chat(s) and mode() == "parallel" end,
	description = "Wait until subtasks started with wait=false have finished and return their reports.",
	parameters = {
		type = "object",
		properties = {
			ids = {type = "array", items = {type = "integer"}, description = "subtask_ids; default: all running "
				.. "subtasks of this chat"},
		},
	},
	func = function(playername, args, ctx, done)
		local parent = ctx and ctx.session
		if not parent then util.fail("wait_subtasks only works in a chat session") end
		local kids = {}
		if type(args.ids) == "table" and #args.ids > 0 then
			for _, id in ipairs(args.ids) do kids[#kids + 1] = find_child(playername, parent, id) end
		else
			kids = running_children(playername, parent)
			if #kids == 0 then return done("no subtask is running") end
		end
		wait_for(playername, parent, kids, done, function(reports)
			local res = {reports = reports}
			local sm = seams(playername, parent)
			if sm then res.seams, res.seams_note = sm, SEAMS_NOTE end
			return res
		end)
	end,
})

llm.register_tool("undo_subtask", {
	available = in_top_chat,
	description = "Revert all world changes of one subtask (newest first). Undo snapshots are kept in memory "
		.. "only: they are lost on a server restart.",
	parameters = {
		type = "object",
		properties = {
			id = {type = "integer", description = "subtask_id from run_subtask"},
		},
		required = {"id"},
	},
	func = function(playername, args, ctx)
		local parent = ctx and ctx.session
		if not parent then util.fail("undo_subtask only works in a chat session") end
		local id = tonumber(args.id)
		local entry
		for _, st in ipairs(parent.subtasks or {}) do
			if st.id == id then entry = st end
		end
		if not entry then
			util.fail("this chat has no subtask %s", tostring(args.id))
		end
		local c = session.by_uid(playername, entry.uid)
		if c and c.busy then util.fail("subtask %d is still running", id) end
		local reverted, _, kept = llm.undo.undo_session(playername, entry.uid)
		if #reverted == 0 then
			return "nothing to undo for subtask " .. id
		end
		local res = {subtask_id = id, reverted = reverted}
		if kept > 0 then
			res.kept_later_changes = kept
			res.note = "nodes changed again by a later step were left as they are"
		end
		return res
	end,
})

-- /llm task <text>: the player starts a background subtask of their current top-level chat
function subtask.start_background(playername, text)
	if mode() == "off" then
		return false, "subtasks are disabled (llm.subtasks = off)"
	end
	local s = session.current(playername)
	local parent = s
	if s.task then
		parent = s.parent_uid and session.by_uid(playername, s.parent_uid)
		if not parent then return false, "this tab is a subtask: switch to its chat first" end
	end
	text = text:trim()
	if text == "" then return false, "usage: /llm task <instructions>" end
	local ok, err = pcall(start_child, playername, parent, {title = text, instructions = text})
	if not ok then return false, tostring(err) end
	session.save(playername)
	return true, "Started a subtask of '" .. parent.title .. "' in a new tab."
end
