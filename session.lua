-- Chat sessions and the agent (tool calling) loop
local json = llm.json
local util = llm.util

local session = {}
llm.session = session

local players = {} -- playername -> {sessions = {}, current = n, next_id = n}

-- callbacks run whenever a session changes: fn(playername, s, event)
-- event is nil, or {finished = "done" | "error" | "stopped" | "limit" | "question" | "closed"} when the agent loop
-- ends ("question": paused by ask_user, s.waiting = {call_id, question, options, iteration} until answered;
-- "closed": the tab was closed while it was running)
local update_callbacks = {}

function llm.register_on_session_update(fn)
	update_callbacks[#update_callbacks + 1] = fn
end

local function notify(playername, s, event)
	for _, fn in ipairs(update_callbacks) do
		fn(playername, s, event)
	end
end
session.notify = notify

local function new_uid()
	return string.format("llm_%x%06x%08x", os.time(), core.get_us_time() % 0x1000000, math.random(0, 0x7fffffff))
end

-- a new chat tab, which becomes the current one. With parent (a subtask) it goes after the parent and its other
-- children instead, and the current tab stays.
function session.new(playername, pdata, parent)
	pdata = pdata or session.get_pdata(playername)
	local s = {
		id = pdata.next_id,
		uid = new_uid(),
		title = "Chat " .. pdata.next_id,
		messages = {},
		skills = {}, -- names of the skills loaded in this chat -> true
	}
	-- skills turned off: a subtask keeps its parent's, a new chat starts with the player's defaults
	local off = parent and parent.skills_off or pdata.skills_off_default
	if off and next(off) then
		s.skills_off = table.copy(off)
	end
	pdata.next_id = pdata.next_id + 1
	local at = parent and table.indexof(pdata.sessions, parent) or -1
	if at > 0 then
		at = at + 1
		while pdata.sessions[at] and pdata.sessions[at].parent_uid == parent.uid do at = at + 1 end
		table.insert(pdata.sessions, at, s)
		if at <= pdata.current then pdata.current = pdata.current + 1 end
	else
		pdata.sessions[#pdata.sessions + 1] = s
		if not parent then pdata.current = #pdata.sessions end
	end
	return s
end

-- the session of a player with the given uid
function session.by_uid(playername, uid)
	for _, s in ipairs(session.get_pdata(playername).sessions) do
		if s.uid == uid then return s end
	end
end

function session.get_pdata(playername)
	local pdata = players[playername]
	if pdata then return pdata end
	pdata = llm.storage_load(playername) or {sessions = {}, current = 1, next_id = 1}
	players[playername] = pdata
	for _, s in ipairs(pdata.sessions) do
		-- sessions stored before uids existed
		s.uid = s.uid or new_uid()
		s.skills = s.skills or {}
		-- core.get_us_time() starts anew with the server: a stored clock is meaningless
		if s.run then s.run.segment_start = nil end
	end
	if #pdata.sessions == 0 then
		session.new(playername, pdata)
	end
	pdata.current = math.max(1, math.min(pdata.current or 1, #pdata.sessions))
	return pdata
end

function session.current(playername)
	local pdata = session.get_pdata(playername)
	return pdata.sessions[pdata.current], pdata
end

function session.save(playername)
	local pdata = players[playername]
	if pdata then
		llm.storage_save(playername, pdata)
	end
end

-- closes a tab and its subtasks
function session.close(playername, index)
	local pdata = session.get_pdata(playername)
	local s = pdata.sessions[index]
	if not s then return end
	local current = pdata.sessions[pdata.current]
	local closing, kept = {}, {}
	for _, c in ipairs(pdata.sessions) do
		if c == s or c.parent_uid == s.uid then
			closing[#closing + 1] = c
		else
			kept[#kept + 1] = c
		end
	end
	pdata.sessions = kept
	if #kept == 0 then
		session.new(playername, pdata)
	end
	local cur = table.indexof(pdata.sessions, current)
	pdata.current = cur > 0 and cur or math.max(1, math.min(index, #pdata.sessions))
	-- a running loop ends at its next step (it checks s.closed); whoever waits for it learns it now
	for _, c in ipairs(closing) do
		c.closed = true
		if c.busy then
			c.busy = false
			c.status = "closed"
			notify(playername, c, {finished = "closed"})
		end
	end
	session.save(playername)
end

-- The system prompt is kept stable (no player position etc.) so providers with prompt caching can reuse
-- the request prefix; changing state goes into the [context: ...] line of each user message instead.
-- The chat's starting point (s.origin) is fixed for the whole chat, so it does not break caching between turns.
-- reloaded: names of loaded skills whose text was trimmed from the history (added at the end)
-- hidden: {plan = true} when the last update_plan result, {task = true} when a subtask's first message (its
-- instructions) was trimmed from the history: they are added at the end
local function system_prompt(playername, s, reloaded, hidden)
	hidden = hidden or {}
	local cfg = llm.config()
	local game = core.get_game_info and core.get_game_info()
	local game_name = game and (game.title or game.id) or "unknown"
	local vision = cfg.vision and core.get_modpath("isogen") ~= nil
	local has_tool = function(name)
		return llm.tool_usable(playername, name, s)
	end
	local task = s.task

	local L = {}
	local function add_line(text) L[#L + 1] = text end

	add_line("You are a building assistant inside the voxel game Luanti (formerly Minetest), talking to the player '"
		.. playername .. "' in a small in-game chat window. Game: " .. game_name .. ".")

	add_line("")
	add_line("# World")
	add_line("- x = east, z = north, y = up: a larger z is further north (z=250 is north of z=249), a smaller z "
		.. "further south, a larger x further east. Nodes are 1x1x1 cubes at integer coordinates.")
	add_line("- A player's position is their feet; the ground they stand on is at y - 1.")
	add_line("- Area corners (pos1/pos2) are inclusive. At most " .. cfg.max_volume
		.. " nodes per build call: split larger jobs or use build_script.")
	add_line("- Each user message starts with a [context: ...] line with the player's position, facing and pointed "
		.. "node at the time it was sent. Use the latest one; call get_player_info if you need it fresh.")

	add_line("")
	add_line("# How to work")
	add_line("1. Look first: get_surface_height/get_heightmap for the terrain, get_area/find_nodes for what is "
		.. "already there.")
	add_line("2. Materials: node names differ between games, never guess them. Use suggest_palette (materials with "
		.. "matching stairs, slabs, glass, lights, doors and furniture) or search_items/list_nodes.")
	add_line("3. Build bottom-up: foundation on the real terrain (fill gaps below, clear plants and trees in the "
		.. "footprint), then walls, floors, roof, then doors, windows, lights and interior.")
	add_line("4. Tools: prefer the bulk tools (fill_area, walls, roof, build_layers, shapes) over many single "
		.. "set_node calls; write a build_script for anything large or repetitive (houses, towers, patterns).")
	if vision then
		add_line("5. Check: read the tool results ('oriented', warnings) and fix what is wrong. After larger builds, "
			.. "look at them with render_view (images, also isometric) and fix what is wrong.")
	else
		add_line("5. Check: read the tool results ('oriented', warnings) and fix what is wrong. After larger builds, "
			.. "look at them with render_view (text grids only, images are disabled) and fix what is wrong.")
	end
	if has_tool("update_plan") then
		add_line("6. Larger jobs with several parts: write the steps down with update_plan first and update their "
			.. "status as you go.")
	end

	add_line("")
	add_line("# Building sense")
	add_line("- Build next to the player, not on or inside them, and never over existing builds unless asked.")
	add_line("- Rooms: at least 3 nodes headroom, doors 1 wide and 2 high with a way in, windows on each wall, "
		.. "a light about every 6 nodes.")
	add_line("- Use 2-3 contrasting materials (foundation, walls, trim/corners); avoid flat featureless walls. "
		.. "Roofs overhang by 1.")
	if task then
		add_line("- Vague instructions: choose sensible defaults and build; you cannot ask anyone.")
	elseif has_tool("ask_user") then
		add_line("- Vague requests: choose sensible defaults and build. Ask (ask_user) only when the answer changes "
			.. "what you would build and you cannot find it out yourself (where it goes, style, size), or before "
			.. "huge (more than about 10000 nodes) or destructive changes. Ask one short question, offer options "
			.. "and say what you would do by default. At most one question per player message, unless the player "
			.. "wants to discuss.")
	else
		add_line("- Vague requests: choose sensible defaults and build, don't ask. Ask first only before huge "
			.. "(more than about 10000 nodes) or destructive changes.")
	end

	add_line("")
	add_line("# Orientation (use these instead of raw param2)")
	add_line("- stairs: climbs = the direction you walk going up (+ upside_down). A step up onto a floor or "
		.. "terrace goes just outside its edge, in the same y layer as the floor nodes, climbing toward the floor "
		.. "(floor nodes at y=4 on z=249, step at y=4 on z=250: the floor is south of it, climbs=\"south\").")
	add_line("- furniture: facing = the side its front (seat, doors, screen) faces. Chairs face their table: a "
		.. "chair north of a table faces south, one east of it faces west. Sofas and benches against a wall face "
		.. "away from it.")
	add_line("- footprint (get_node_def): nodes whose shape reaches into neighbours (benches 2 long, standing lamps "
		.. "2 high) are still one node: set them at their own position and keep the footprint cells free. Only "
		.. "doors, beds and other items with separate parts need place_item; set/set_nodes refuse them.")
	add_line("- fence gates, panes: along = x or z (the line they run along)")
	add_line("- torches, signs, ladders: attach = direction of the solid node they hang on (down = floor; wall and "
		.. "ceiling torch nodes are picked for you)")
	add_line("- logs: axis. chests, furnaces: facing = their front. Fences and walls connect by themselves.")
	add_line("- doors, beds and other multi-node items: place_item with the item name (doors:door_wood), facing = "
		.. "the side you walk in from (doors) or the foot end (beds); never place their parts (_a/_b, doors:hidden)")
	add_line("- Build results list placed orientations as 'oriented' and warn about stairs and furniture that look "
		.. "backwards: check them and fix what is wrong.")

	local extras = {}
	if has_tool("get_worldedit_region") then
		extras[#extras + 1] = "- When the player refers to 'the region' or 'the selection', read it with "
			.. "get_worldedit_region."
	end
	if has_tool("load_schematic") then
		extras[#extras + 1] = "- Repeated parts (modules, lamp posts, rooms): build one, save it with save_schematic and "
			.. "place copies with load_schematic (as saved, no rotation). Check a schematic's size with "
			.. "inspect_schematic before placing it."
	end
	if has_tool("place_plant") then
		extras[#extras + 1] = "- Trees, bushes, grass and flowers: list_plants shows what the game grows in the local "
			.. "biome; place_plant plants them like the mapgen does (one at pos, or count scattered over a box). "
			.. "Don't build trees by hand."
	end
	if has_tool("run_lua") then
		extras[#extras + 1] = "- run_lua is unsandboxed: use it only when no other tool can do the job; its direct "
			.. "core.* calls cannot be undone."
	end
	if #extras > 0 then
		add_line("")
		add_line("# Extras")
		for _, e in ipairs(extras) do add_line(e) end
	end

	local skills = has_tool("load_skill") and llm.list_skills(playername, s) or {}
	if #skills > 0 then
		add_line("")
		add_line("# Skills")
		add_line("Skills are guides for specific kinds of builds. When a task matches one, load it with load_skill "
			.. "before you start and follow it (once per chat; combine several if needed). Skills attached to a "
			.. "user message as '# Skill: <name>' are loaded too.")
		if cfg.skill_mode == "hint" then
			add_line("The [context: ...] line names skills whose keywords occur in the message; load them unless "
				.. "they clearly do not fit.")
		elseif cfg.skill_mode == "auto" then
			add_line("Skills whose keywords occur in a message are attached to it; follow them unless they "
				.. "clearly do not fit. Load others with load_skill.")
		end
		for _, skill in ipairs(skills) do
			add_line("- " .. skill.name .. ": " .. skill.description)
		end
	end

	add_line("")
	add_line("# Errors and undo")
	add_line("- Protected area: choose another spot or tell the player. 'area too large': split the job.")
	if task then
		add_line("- undo reverts your own last build step. Only undo your mistakes, and say so in the report.")
	else
		add_line("- undo reverts your own last build step (and finished subtasks), never the player's other chats. "
			.. "Only undo your mistakes, and say so.")
	end

	if has_tool("run_subtask") then
		local cfg_subtasks = cfg.subtasks
		add_line("")
		add_line("# Subtasks")
		add_line("- A large job with separate parts (several buildings, a house and its garden, a long wall in "
			.. "sections) can be split: write the plan with update_plan, then hand parts to run_subtask. A subtask "
			.. "runs in its own chat with its own context and returns a short report, which keeps your context "
			.. "small. Do small jobs yourself.")
		add_line("- Subtasks know only what you tell them: give each exact coordinates or an area, the materials "
			.. "(palette) and how it connects to the other parts (door positions, floor heights, where a road ends).")
		add_line("- Parts that touch: list every opening on the shared side (doors, loading bays, stairs, where a "
			.. "path ends) in the instructions of both parts, with the space in front of it that must stay free.")
		add_line("- After the subtasks, check the result (render_view, get_area) and fix the joints between the "
			.. "parts; reports list 'seams' issues (doorways blocked or without floor where two parts touch). "
			.. "continue_subtask lets an unfinished subtask go on; undo_subtask reverts all of its changes.")
		if cfg_subtasks == "parallel" then
			add_line("- run_subtask with wait=false starts a subtask in the background (it needs an area that does "
				.. "not overlap other running subtasks); collect the reports with wait_subtasks before you reply.")
		end
	end

	local notes = llm.notes()
	if notes.game then
		add_line("")
		add_line("# Game notes")
		add_line(notes.game)
	end
	if notes.world then
		add_line("")
		add_line("# World notes")
		add_line(notes.world)
	end

	if cfg.system_prompt ~= "" then
		add_line("")
		add_line("# Server instructions")
		add_line(cfg.system_prompt)
	end

	if reloaded and #reloaded > 0 then
		add_line("")
		add_line("# Loaded skills")
		add_line("These skills were loaded earlier in this chat (the messages are no longer shown):")
		for _, name in ipairs(reloaded) do
			add_line("")
			add_line(llm.skill_text(name, playername))
		end
	end

	if hidden.plan and s.plan then
		add_line("")
		add_line("# Current plan")
		add_line("Your plan so far (update_plan; the message is no longer shown):")
		add_line(llm.plan.text(s.plan))
	end

	local origin = s.origin
	if origin and origin.pos then
		add_line("")
		add_line("# Starting point")
		local line = ("The player started this chat at %s, facing %s"):format(
			core.pos_to_string(origin.pos), origin.facing or "unknown")
		if origin.surface then
			line = line .. (", the highest solid node in that column was %s at y=%d"):format(
				origin.surface.name, origin.surface.y)
		end
		add_line(line .. ". 'Here' in early messages means this spot; it may be out of date once you have built "
			.. "something.")
	end

	if task then
		add_line("")
		add_line("# Task")
		add_line("You are a worker for another chat, which split a larger job and gave you one part of it in the "
			.. "first message. Do only this task. No one reads your replies until you finish, so don't ask "
			.. "questions; pick sensible defaults.")
		add_line("- You have at most " .. llm.config().max_tool_iterations .. " tool steps (rounds of tool calls) "
			.. "for this task. Spend them on building: look up materials in few calls (several tool calls per "
			.. "step), don't research how tools or mods work internally, and keep enough steps to check and "
			.. "report.")
		if task.area then
			add_line("- Stay inside the area " .. llm.util.area_string(task.area) .. ": build tools skip nodes "
				.. "outside it and build_script refuses plans that leave it.")
		end
		if hidden.task then
			add_line("- Your instructions (the first message is no longer shown):")
			add_line(task.instructions)
		end
		add_line("")
		add_line("# Replies")
		add_line("When the task is done, end with a short plain-text report: what you built, key coordinates "
			.. "(doors, floor heights, where stairs, paths or roads connect) and problems left open.")
	else
		add_line("")
		add_line("# Replies")
		add_line("Plain text, 1-3 short sentences: say what you built and where (coordinates). No long lists. "
			.. "Only **bold** and `code` are rendered.")
	end
	return table.concat(L, "\n")
end

-- one line describing the player's current situation, stored with each user message.
-- hints: names of matching skills that are not loaded yet
local function player_context(playername, hints)
	local parts = {}
	local player = core.get_player_by_name(playername)
	if player then
		parts[#parts + 1] = "player at " .. core.pos_to_string(vector.round(player:get_pos()))
		parts[#parts + 1] = "facing " .. util.cardinal(player:get_look_dir())
		local pointed_tool = llm.tools.get_pointed_node
		if pointed_tool then
			local ok, info = pcall(pointed_tool.func, playername, {range = 20})
			if ok and type(info) == "table" and info.name and info.pos then
				parts[#parts + 1] = ("pointing at %s %s"):format(info.name, core.pos_to_string(info.pos))
			end
		end
	end
	if hints and #hints > 0 then
		parts[#parts + 1] = "matching skills: " .. table.concat(hints, ", ") .. " (load_skill)"
	end
	if #parts == 0 then return nil end
	return "[context: " .. table.concat(parts, ", ") .. "]"
end

-- where the player is when a chat starts (s.origin): position, facing and the surface in their column
local function chat_origin(playername)
	local player = core.get_player_by_name(playername)
	if not player then return nil end
	local pos = vector.round(player:get_pos())
	local origin = {pos = pos, facing = util.cardinal(player:get_look_dir())}
	local surface_tool = llm.tools.get_surface_height
	if surface_tool then
		local ok, info = pcall(surface_tool.func, playername, {x = pos.x, z = pos.z})
		if ok and type(info) == "table" and info.y and info.name then
			origin.surface = {y = info.y, name = info.name}
		end
	end
	return origin
end

-- skills whose text is part of the given messages (load_skill results, skills attached to user messages)
local function visible_skills(msgs, start)
	local seen = {}
	for k = start, #msgs do
		local m = msgs[k]
		if m.role == "tool" and m.name == "load_skill" and not m.failed and type(m.content) == "string" then
			local name = m.content:match("^# Skill: ([%w_%-]+)\n")
			if name then seen[name] = true end
		elseif m.role == "user" and m.skills then
			for _, name in ipairs(m.skills) do seen[name] = true end
		end
	end
	return seen
end

-- the messages sent to the API: system prompt + (trimmed) history
local function request_messages(playername, s)
	local msgs = {}
	for _, m in ipairs(s.messages) do
		if m.role == "user" or m.role == "assistant" or m.role == "tool" then
			msgs[#msgs + 1] = m
		end
	end

	local max = llm.config().max_history
	local start = 1
	if #msgs > max then
		start = #msgs - max + 1
		local s2 = start
		while msgs[s2] and msgs[s2].role ~= "user" do s2 = s2 + 1 end
		if msgs[s2] then
			start = s2
		else
			while msgs[start] and msgs[start].role == "tool" do start = start + 1 end
		end
	end

	-- only the most recent images are sent
	local send_image = {}
	local budget = llm.config().max_images
	for k = #msgs, start, -1 do
		if budget <= 0 then break end
		if msgs[k].role == "tool" and msgs[k].image then
			send_image[msgs[k]] = true
			budget = budget - 1
		end
	end

	-- skills loaded in messages that were trimmed away go into the system prompt; trimming already
	-- changes the request prefix, so this costs no extra cache misses
	local reloaded = {}
	if start > 1 and s.skills and next(s.skills) then
		local seen = visible_skills(msgs, start)
		for name in pairs(s.skills) do
			if not seen[name] and llm.get_skill(playername, name) then
				reloaded[#reloaded + 1] = name
			end
		end
		table.sort(reloaded)
	end

	-- the plan once its last update_plan result is trimmed, a subtask's instructions once its first message is
	local hidden = {}
	if start > 1 then
		if s.plan then
			hidden.plan = true
			for k = start, #msgs do
				if msgs[k].role == "tool" and msgs[k].name == "update_plan" and not msgs[k].failed then
					hidden.plan = nil
					break
				end
			end
		end
		hidden.task = s.task and s.task.instructions and true or nil
	end

	local out = {{role = "system", content = system_prompt(playername, s, reloaded, hidden)}}
	local i = start
	while i <= #msgs do
		local m = msgs[i]
		if m.role == "assistant" and m.tool_calls then
			local am = {role = "assistant", content = (m.content and m.content ~= "") and m.content or json.null,
				tool_calls = m.tool_calls}
			if m.reasoning_content then
				am[m.reasoning_key or "reasoning_content"] = m.reasoning_content
			end
			out[#out + 1] = am
			-- make sure every tool call has a result
			local results = {}
			local images = {}
			local j = i + 1
			while msgs[j] and msgs[j].role == "tool" do
				-- an ask_user answer carries the player's [context: ...] line like a user message
				results[msgs[j].tool_call_id] = msgs[j].context
					and (msgs[j].context .. "\n" .. (msgs[j].content or "")) or msgs[j].content
				if send_image[msgs[j]] then
					images[#images + 1] = msgs[j]
				end
				j = j + 1
			end
			for _, tc in ipairs(m.tool_calls) do
				out[#out + 1] = {role = "tool", tool_call_id = tc.id, content = results[tc.id] or "error: not executed"}
			end
			-- tool messages cannot carry images: send them as a user message right after the results
			if #images > 0 then
				local content = {{type = "text", text = "Images returned by the tool calls above:"}}
				for _, im in ipairs(images) do
					content[#content + 1] = {type = "text", text = im.name .. " (" .. im.tool_call_id .. "):"}
					content[#content + 1] = {type = "image_url",
						image_url = {url = "data:image/png;base64," .. im.image}}
				end
				out[#out + 1] = {role = "user", content = content}
			end
			i = j
		elseif m.role == "user" and (m.context or m.skills or m.skills_removed) then
			local parts = {}
			parts[#parts + 1] = m.context
			if m.skills_removed then
				parts[#parts + 1] = "[skills unloaded by the player: " .. table.concat(m.skills_removed, ", ")
					.. ": no longer follow them; their build_script functions are gone]"
			end
			if m.skills_updated then
				parts[#parts + 1] = "[skills changed by the player: " .. table.concat(m.skills_updated, ", ")
					.. ": follow the new versions below instead of the earlier ones]"
			end
			for _, name in ipairs(m.skills or {}) do
				-- the text as it was when attached (older messages: the current one)
				local text = m.skill_texts and m.skill_texts[name] or llm.skill_text(name, playername)
				if text then parts[#parts + 1] = text .. "\n# End of skill: " .. name end
			end
			parts[#parts + 1] = m.content or ""
			out[#out + 1] = {role = "user", content = table.concat(parts, "\n")}
			i = i + 1
		elseif m.role ~= "tool" then
			out[#out + 1] = {role = m.role, content = m.content or ""}
			i = i + 1
		else
			i = i + 1 -- orphaned tool result
		end
	end
	return out
end

local call_counter = 0

local function normalize_tool_calls(calls)
	if type(calls) ~= "table" or #calls == 0 then return nil end
	local res = {}
	for i, tc in ipairs(calls) do
		local f = type(tc["function"]) == "table" and tc["function"] or {}
		local args = f.arguments
		if type(args) == "table" then
			args = next(args) and json.encode(args) or "{}"
		elseif type(args) ~= "string" then
			args = "{}"
		end
		call_counter = call_counter + 1
		res[i] = {
			id = type(tc.id) == "string" and tc.id ~= "" and tc.id or ("call_" .. os.time() .. "_" .. call_counter),
			type = "function",
			["function"] = {name = tostring(f.name or ""), arguments = args},
		}
	end
	return res
end

local function add(s, msg)
	s.messages[#s.messages + 1] = msg
end

-- counters of one run (a player message until the agent loop ends; an ask_user pause does not end it), for the
-- summary line at its end. Subtasks add a line to their parent's run when they finish (subtask.lua)
local function new_run()
	return {active_us = 0, requests = 0, steps = 0, input = 0, cached = 0, output = 0, reasoning = 0,
		usage_missing = 0, tool_calls = 0, failed_tools = 0, build_calls = 0, subtasks = {},
		segment_start = core.get_us_time()}
end

-- ends the current time segment of a run (when it finishes or pauses for a question)
local function stop_clock(run)
	if run and run.segment_start then
		run.active_us = run.active_us + math.max(0, core.get_us_time() - run.segment_start)
		run.segment_start = nil
	end
end
session.stop_clock = stop_clock

local function fmt_tokens(n)
	if n < 1000 then return tostring(n) end
	if n < 1e6 then return ("%.1fk"):format(n / 1e3) end
	return ("%.2fM"):format(n / 1e6)
end

local function fmt_duration(us)
	local sec = math.floor(us / 1e6 + 0.5)
	if sec < 60 then return sec .. "s" end
	if sec < 3600 then return ("%dm %02ds"):format(math.floor(sec / 60), sec % 60) end
	return ("%dh %02dm"):format(math.floor(sec / 3600), math.floor(sec / 60) % 60)
end

local OUTCOME_WORDS = {done = "done", error = "failed", stopped = "stopped", limit = "hit the step limit"}

-- the summary line of a finished run: time, steps, tool calls, tokens and subtasks
local function run_summary(run, outcome)
	local L = {}
	local tools = ("%d tool call%s"):format(run.tool_calls, run.tool_calls == 1 and "" or "s")
	local extra = {}
	if run.failed_tools > 0 then extra[#extra + 1] = run.failed_tools .. " failed" end
	if run.build_calls > 0 then extra[#extra + 1] = run.build_calls .. " changed the world" end
	if #extra > 0 then tools = tools .. " (" .. table.concat(extra, ", ") .. ")" end
	L[1] = ("%s in %s · %d step%s · %s"):format(OUTCOME_WORDS[outcome] or outcome, fmt_duration(run.active_us),
		run.steps, run.steps == 1 and "" or "s", tools)

	if run.requests == 0 then
		L[2] = "tokens: no response"
	elseif run.usage_missing >= run.requests then
		L[2] = "tokens: not reported by the provider"
	else
		local line = ("tokens: %s in (%s cached) · %s out"):format(fmt_tokens(run.input), fmt_tokens(run.cached),
			fmt_tokens(run.output))
		if run.reasoning > 0 then line = line .. " (" .. fmt_tokens(run.reasoning) .. " reasoning)" end
		if run.usage_missing > 0 then
			line = line .. (" · %d of %d requests without usage"):format(run.usage_missing, run.requests)
		end
		L[2] = line
	end

	if #run.subtasks > 0 then
		local parts = {}
		local input, output = run.input, run.output
		for _, st in ipairs(run.subtasks) do
			input, output = input + st.input, output + st.output
			parts[#parts + 1] = ("#%d %s %s %s/%s %s"):format(st.id, st.title, st.status == "done" and "✓"
				or ("✗ " .. st.status), fmt_tokens(st.input), fmt_tokens(st.output), fmt_duration(st.active_us))
		end
		L[3] = ("subtasks: %d (%s) · total incl. subtasks: %s in · %s out"):format(#run.subtasks,
			table.concat(parts, ", "), fmt_tokens(input), fmt_tokens(output))
	end
	return table.concat(L, "\n")
end

local function finish(playername, s, status, outcome)
	stop_clock(s.run)
	if s.run and outcome ~= "question" and llm.config().run_summary then
		add(s, {role = "summary", content = run_summary(s.run, outcome)})
	end
	s.busy = false
	s.cancel = nil
	s.on_cancel = nil
	s.subtask_wait = nil
	s.tool = nil
	s.status = status or ""
	session.save(playername)
	notify(playername, s, {finished = outcome})
end

local step

-- a note on the last tool result of a batch when the tool steps of this message run low, so the model
-- wraps up and writes its report instead of being cut off without one
local function budget_note(s, iteration)
	local max = llm.config().max_tool_iterations
	local left = max - iteration
	local warn_at = math.max(3, math.floor(max * 0.2))
	local text
	local reply = s.task and "your report (what you built, key coordinates, what is left open)"
		or "a short summary of what is done and what is left"
	if left == warn_at then
		text = ("[budget: %d tool steps left for this message. Wrap up: finish the essential parts, skip extras, "
			.. "check once, then reply with %s.]"):format(left, reply)
	elseif left == 1 then
		text = ("[budget: 1 tool step left. Reply now with %s, without tool calls: tool calls in the next step "
			.. "are the last ones and leave no step for a reply.]"):format(reply)
	end
	if not text then return end
	for i = #s.messages, 1, -1 do
		local m = s.messages[i]
		if m.role == "tool" then
			if type(m.content) == "string" then m.content = m.content .. "\n" .. text end
			return
		end
		if m.role == "assistant" or m.role == "user" then return end
	end
end

-- runs the tool calls one per server step, so the status (formspec and HUD) reaches the client
-- before each tool blocks the server, and a stop request is honoured between tools
local function run_tools(playername, s, calls, i, iteration)
	if s.closed then return end
	if s.cancel then
		-- tool calls without a result are sent as "not executed"
		add(s, {role = "info", content = "stopped"})
		return finish(playername, s, nil, "stopped")
	end

	local tc = calls[i]
	if not tc then
		s.tool = nil
		session.save(playername)
		if iteration >= llm.config().max_tool_iterations then
			add(s, {role = "info", content = "tool iteration limit reached; send a message to continue"})
			return finish(playername, s, nil, "limit")
		end
		budget_note(s, iteration)
		return step(playername, s, iteration + 1)
	end

	local name = tc["function"].name
	s.tool = name
	s.status = "running " .. name .. "…"
	notify(playername, s)

	core.after(0, function()
		if s.closed then return end
		if s.cancel then
			return run_tools(playername, s, calls, i, iteration)
		end
		local ctx = {session = s}
		llm.run_tool_async(playername, name, tc["function"].arguments, ctx, function(result, failed, image)
			if s.closed then return end
			if ctx.await and not failed then
				-- ask_user: the answer becomes this call's result; later calls of the batch are not run
				for k = i + 1, #calls do
					add(s, {role = "tool", tool_call_id = calls[k].id, name = calls[k]["function"].name, failed = true,
						content = "error: not executed: ask_user must be the last tool call"})
				end
				s.tool = nil
				s.last_tool = name
				s.last_tool_failed = nil
				s.waiting = {call_id = tc.id, question = ctx.await.question, options = ctx.await.options,
					iteration = iteration}
				return finish(playername, s, "waiting for your answer", "question")
			end
			if image then
				-- core.encode_base64 omits the "=" padding, which strict decoders reject
				image = core.encode_base64(image)
				image = image .. ("="):rep((4 - #image % 4) % 4)
			end
			-- images stay in memory only (not stored)
			add(s, {role = "tool", tool_call_id = tc.id, name = name, content = result, failed = failed or nil,
				image = image})
			-- counted for the run summary and subtask reports
			s.run = s.run or new_run()
			s.run.tool_calls = s.run.tool_calls + 1
			if failed then s.run.failed_tools = s.run.failed_tools + 1 end
			if ctx.changed then s.run.build_calls = s.run.build_calls + 1 end
			s.tool = nil
			s.last_tool = name
			s.last_tool_failed = failed and true or nil
			core.after(0, run_tools, playername, s, calls, i + 1, iteration)
		end)
	end)
end

function step(playername, s, iteration)
	s.step = iteration
	s.status = iteration > 1 and ("thinking (step " .. iteration .. ")…") or "thinking…"
	notify(playername, s)

	local model = s.task and llm.config().subtask_model or ""
	llm.chat_completion(request_messages(playername, s), llm.get_tool_defs(playername, s), function(msg, err, usage)
		if s.closed then return end
		local run = s.run or new_run()
		s.run = run
		run.steps = iteration
		if msg then
			run.requests = run.requests + 1
			if usage then
				run.input = run.input + usage.input
				run.cached = run.cached + usage.cached
				run.output = run.output + usage.output
				run.reasoning = run.reasoning + usage.reasoning
			else
				run.usage_missing = run.usage_missing + 1
			end
		end
		if s.cancel then
			add(s, {role = "info", content = "stopped"})
			return finish(playername, s, nil, "stopped")
		end
		if not msg then
			add(s, {role = "error", content = err})
			return finish(playername, s, "error", "error")
		end

		local content = type(msg.content) == "string" and msg.content or nil
		local calls = normalize_tool_calls(msg.tool_calls)
		-- reasoning models expect their reasoning back alongside tool calls, in the field they returned it in:
		-- reasoning_content (deepseek API) or reasoning (opencode, openrouter and others).
		-- kept only on tool-calling messages, never displayed
		local reasoning, reasoning_key
		if calls then
			for _, key in ipairs({"reasoning_content", "reasoning"}) do
				if type(msg[key]) == "string" and msg[key] ~= "" then
					reasoning, reasoning_key = msg[key], key
					break
				end
			end
		end
		add(s, {role = "assistant", content = content, tool_calls = calls, reasoning_content = reasoning,
			reasoning_key = reasoning_key ~= "reasoning_content" and reasoning_key or nil})

		if not calls then
			return finish(playername, s, nil, "done")
		end

		run_tools(playername, s, calls, 1, iteration)
	end, {session = s.uid, player = playername, step = iteration, model = model ~= "" and model or nil})
end

-- send a user message in a session and run the agent loop.
-- opts.context: [context: ...] line to use instead of the player's current one (subtasks get their parent's)
function session.send(playername, s, text, opts)
	if s.busy then
		return false, "this session is still busy"
	end
	text = text:trim()
	if text == "" then
		return false, "empty message"
	end
	local cfg_err = llm.config_error()
	if cfg_err then
		add(s, {role = "error", content = cfg_err})
		notify(playername, s)
		return false, cfg_err
	end
	if s.waiting then
		return session.answer(playername, s, text)
	end
	if #s.messages == 0 and s.title:find("^Chat %d+$") then
		s.title = text:gsub("%s+", " "):sub(1, 24)
	end
	if #s.messages == 0 and not s.origin then
		s.origin = chat_origin(playername)
	end
	-- skills whose keywords occur in the message: hinted at or attached (llm.skill_mode)
	local mode = llm.config().skill_mode
	local matched = {}
	-- subtasks get only the skills their parent named, to keep their context small
	if mode ~= "tool" and llm.tools.load_skill and not s.task then
		s.skills = s.skills or {}
		for _, name in ipairs(llm.match_skills(playername, text, s)) do
			if not s.skills[name] then matched[#matched + 1] = name end
		end
	end
	-- skills the player loaded with /llm skills are attached in every mode
	local pending = s.pending_skills or {}
	local is_pending = {}
	for _, name in ipairs(pending) do is_pending[name] = true end
	local hints = {}
	for _, name in ipairs(matched) do
		if not is_pending[name] then hints[#hints + 1] = name end
	end
	local attached = {}
	for _, name in ipairs(pending) do
		if llm.skill_available(playername, name, s) then attached[#attached + 1] = name end
	end
	if mode == "auto" then
		for _, name in ipairs(hints) do attached[#attached + 1] = name end
		hints = {}
	end
	-- loaded skills the player changed since (a revision recorded before revisions existed is left alone)
	local updated = {}
	for name, rev in pairs(s.skills or {}) do
		local skill = llm.get_skill(playername, name)
		if type(rev) == "string" and skill and skill.rev ~= rev and llm.skill_available(playername, name, s)
				and table.indexof(attached, name) < 0 then
			updated[#updated + 1] = name
		end
	end
	table.sort(updated)
	for _, name in ipairs(updated) do attached[#attached + 1] = name end
	local skill_texts
	if #attached == 0 then
		attached = nil
	else
		s.skills = s.skills or {}
		skill_texts = {}
		for _, name in ipairs(attached) do
			local skill = llm.get_skill(playername, name)
			s.skills[name] = skill.rev
			skill_texts[name] = llm.skill_text(skill)
		end
	end
	s.pending_skills = nil
	local removed = s.dropped_skills
	s.dropped_skills = nil
	add(s, {role = "user", content = text, context = opts and opts.context or player_context(playername, hints),
		skills = attached, skill_texts = skill_texts, skills_removed = removed,
		skills_updated = #updated > 0 and updated or nil})
	if attached then
		add(s, {role = "info", content = "skills attached: " .. table.concat(attached, ", ")
			.. (#updated > 0 and (" (changed: " .. table.concat(updated, ", ") .. ")") or "")})
	end
	s.busy = true
	s.cancel = nil
	s.started = core.get_us_time()
	-- where this run is happening (HUD waypoint): the player's position until a tool changes the world
	local player = core.get_player_by_name(playername)
	s.anchor = player and vector.round(player:get_pos()) or nil
	s.work_area = nil
	s.tool = nil
	s.last_tool = nil
	s.last_tool_failed = nil
	s.run = new_run()
	s.subtasks_started = 0 -- run_subtask calls for this message (llm.max_subtasks)
	session.save(playername)
	step(playername, s, 1)
	return true
end

-- /llm skills load: the skill is attached to the player's next message in this session
function session.load_skill(playername, s, name)
	if llm.skill_off(s, name) then
		return false, "skill '" .. name .. "' is turned off in this chat (/llm skills auto " .. name .. ")"
	end
	if not llm.skill_available(playername, name) then
		return false, "unknown skill '" .. name .. "' (/llm skills lists them)"
	end
	s.skills = s.skills or {}
	s.pending_skills = s.pending_skills or {}
	if s.skills[name] or table.indexof(s.pending_skills, name) > 0 then
		return false, "skill '" .. name .. "' is already loaded in this chat"
	end
	s.pending_skills[#s.pending_skills + 1] = name
	if s.dropped_skills then
		local i = table.indexof(s.dropped_skills, name)
		if i > 0 then table.remove(s.dropped_skills, i) end
		if #s.dropped_skills == 0 then s.dropped_skills = nil end
	end
	add(s, {role = "info", content = "skill " .. name .. " is sent with your next message"})
	session.save(playername)
	notify(playername, s)
	return true, "Skill '" .. name .. "' is sent with your next message in '" .. s.title .. "'."
end

-- /llm skills unload: its build_script functions stop working at once, the model is told with the next message
function session.unload_skill(playername, s, name)
	local i = s.pending_skills and table.indexof(s.pending_skills, name) or -1
	if i > 0 then
		table.remove(s.pending_skills, i)
		if #s.pending_skills == 0 then s.pending_skills = nil end
	elseif s.skills and s.skills[name] then
		s.skills[name] = nil
		s.dropped_skills = s.dropped_skills or {}
		s.dropped_skills[#s.dropped_skills + 1] = name
	else
		return false, "skill '" .. name .. "' is not loaded in this chat"
	end
	add(s, {role = "info", content = "skill " .. name .. " unloaded"})
	session.save(playername)
	notify(playername, s)
	return true, "Skill '" .. name .. "' unloaded from '" .. s.title .. "'."
end

-- state of a skill in a chat: "on" (loaded or sent with the next message), "off" (turned off by the player:
-- not listed, matched or loadable) or "auto" (the model or llm.skill_mode decides)
function session.skill_state(s, name)
	if llm.skill_off(s, name) then return "off" end
	if (s.skills or {})[name] or table.indexof(s.pending_skills or {}, name) > 0 then return "on" end
	return "auto"
end

-- sets the state of a skill in a chat (see session.skill_state); returns ok, message
function session.set_skill_state(playername, s, name, state)
	local current = session.skill_state(s, name)
	if state == current then
		return false, ("skill '%s' is already %s in this chat"):format(name,
			state == "on" and "loaded" or (state == "off" and "turned off" or "on auto"))
	end
	if state == "on" then
		if current == "off" then
			if not llm.skill_available(playername, name) then
				return false, "skill '" .. name .. "' is no longer available"
			end
			s.skills_off[name] = nil
			if not next(s.skills_off) then s.skills_off = nil end
		end
		return session.load_skill(playername, s, name)
	end
	if state ~= "off" and state ~= "auto" then
		return false, "unknown skill state '" .. tostring(state) .. "'"
	end
	if state == "off" and not llm.get_skill(playername, name) then
		return false, "unknown skill '" .. name .. "' (/llm skills lists them)"
	end
	if current == "on" then
		session.unload_skill(playername, s, name)
	end
	if state == "off" then
		s.skills_off = s.skills_off or {}
		s.skills_off[name] = true
		add(s, {role = "info", content = "skill " .. name .. " turned off"})
	else
		if s.skills_off then
			s.skills_off[name] = nil
			if not next(s.skills_off) then s.skills_off = nil end
		end
		if current == "off" then
			add(s, {role = "info", content = "skill " .. name .. " turned back on (auto)"})
		end
	end
	session.save(playername)
	notify(playername, s)
	return true, ("Skill '%s' is %s in '%s'."):format(name, state == "off" and "turned off" or "on auto", s.title)
end

-- the player's defaults for new chats: the skills turned off in chat s
function session.save_skill_defaults(playername, s)
	local pdata = session.get_pdata(playername)
	pdata.skills_off_default = s.skills_off and table.copy(s.skills_off) or nil
	session.save(playername)
	local names = {}
	for name in pairs(pdata.skills_off_default or {}) do names[#names + 1] = name end
	table.sort(names)
	return true, #names > 0 and ("New chats start with these skills turned off: " .. table.concat(names, ", "))
		or "New chats start with all skills on auto."
end

-- the skills shown for a chat: the available ones in registration order, then loaded or turned off ones that are
-- no longer available (with unavailable = true). List of {name =, description =, state =, unavailable =,
-- source = "built-in" | "world" | "mod" | "shared" | "mine", replaces = source of the skill a shared or personal
-- one replaces, author =, updated = (shared and personal skills), script = true when it has a helper script}
function session.skill_rows(playername, s)
	local rows, listed = {}, {}
	for _, skill in ipairs(llm.list_skills(playername)) do
		listed[skill.name] = true
		local replaced = llm.replaced_skill(playername, skill.name)
		rows[#rows + 1] = {name = skill.name, description = skill.description,
			state = session.skill_state(s, skill.name), source = skill.source,
			replaces = replaced and replaced.source or nil, author = skill.author, updated = skill.updated,
			script = skill.script ~= nil}
	end
	local extra = {}
	for name in pairs(s.skills or {}) do extra[name] = true end
	for _, name in ipairs(s.pending_skills or {}) do extra[name] = true end
	for name in pairs(s.skills_off or {}) do extra[name] = true end
	local names = {}
	for name in pairs(extra) do
		if not listed[name] then names[#names + 1] = name end
	end
	table.sort(names)
	for _, name in ipairs(names) do
		rows[#rows + 1] = {name = name, description = "no longer available", state = session.skill_state(s, name),
			unavailable = true}
	end
	return rows
end

-- text for /llm skills: the available skills and their state in the session
function session.skills_list(playername, s)
	local labels = {on = " [loaded]", off = " [off]", auto = ""}
	local L = {("Skills for '%s' (llm.skill_mode = %s):"):format(s.title, llm.config().skill_mode)}
	for _, row in ipairs(session.skill_rows(playername, s)) do
		local label = labels[row.state]
		if row.state == "on" and not (s.skills or {})[row.name] then label = " [next message]" end
		if row.source == "mine" or row.source == "shared" then
			local who = row.source == "mine" and "yours" or ("shared by " .. tostring(row.author))
			label = label .. " (" .. who .. (row.replaces and (", replaces " .. row.replaces) or "") .. ")"
		end
		if row.script then label = label .. " [helper script]" end
		L[#L + 1] = "  " .. row.name .. label .. ": " .. row.description
	end
	if #L == 1 then L[#L + 1] = "  (none)" end
	L[#L + 1] = "/llm skills load|unload|off|auto <name> | /llm skills edit [name] | /llm skills draft"
	return table.concat(L, "\n")
end

-- answer the open ask_user question: the answer is its tool result and the agent loop resumes.
-- Skills loaded with /llm skills wait for the next real user message.
function session.answer(playername, s, text)
	local w = s.waiting
	s.waiting = nil
	add(s, {role = "tool", tool_call_id = w.call_id, name = "ask_user", content = text, answer = true,
		context = player_context(playername)})
	s.busy = true
	s.cancel = nil
	s.started = core.get_us_time()
	s.tool = nil
	-- the run goes on; the time spent waiting for the answer is not counted
	s.run = s.run or new_run()
	s.run.segment_start = core.get_us_time()
	session.save(playername)
	step(playername, s, w.iteration + 1)
	return true
end

-- close the open question without an answer; the model learns it with the next message
function session.dismiss(playername, s)
	local w = s.waiting
	if not w then return end
	s.waiting = nil
	add(s, {role = "tool", tool_call_id = w.call_id, name = "ask_user", failed = true,
		content = "the player dismissed the question without answering"})
	add(s, {role = "info", content = "question dismissed"})
	s.status = ""
	session.save(playername)
	notify(playername, s)
end

function session.stop(playername, s)
	if s.waiting then
		return session.dismiss(playername, s)
	end
	if s.busy then
		s.cancel = true
		s.status = "stopping…"
		notify(playername, s)
		-- e.g. stops the subtask it waits for
		if s.on_cancel then s.on_cancel() end
	end
end
