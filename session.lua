-- Chat sessions and the agent (tool calling) loop
local json = llm.json
local util = llm.util

local session = {}
llm.session = session

local players = {} -- playername -> {sessions = {}, current = n, next_id = n}

-- callbacks run whenever a session changes: fn(playername, s, event)
-- event is nil, or {finished = "done" | "error" | "stopped" | "limit" | "question"} when the agent loop ends
-- ("question": paused by ask_user, s.waiting = {call_id, question, options, iteration} until answered)
local update_callbacks = {}

function llm.register_on_session_update(fn)
	update_callbacks[#update_callbacks + 1] = fn
end

local function notify(playername, s, event)
	for _, fn in ipairs(update_callbacks) do
		fn(playername, s, event)
	end
end

local function new_uid()
	return string.format("llm_%x%06x%08x", os.time(), core.get_us_time() % 0x1000000, math.random(0, 0x7fffffff))
end

function session.new(playername, pdata)
	pdata = pdata or session.get_pdata(playername)
	local s = {
		id = pdata.next_id,
		uid = new_uid(),
		title = "Chat " .. pdata.next_id,
		messages = {},
		skills = {}, -- names of the skills loaded in this chat -> true
	}
	pdata.next_id = pdata.next_id + 1
	pdata.sessions[#pdata.sessions + 1] = s
	pdata.current = #pdata.sessions
	return s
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

function session.close(playername, index)
	local pdata = session.get_pdata(playername)
	local s = table.remove(pdata.sessions, index)
	if s then s.closed = true end
	if #pdata.sessions == 0 then
		session.new(playername, pdata)
	end
	pdata.current = math.max(1, math.min(pdata.current, #pdata.sessions))
	session.save(playername)
end

-- The system prompt is kept stable (no player position etc.) so providers with prompt caching can reuse
-- the request prefix; changing state goes into the [context: ...] line of each user message instead.
-- The chat's starting point (s.origin) is fixed for the whole chat, so it does not break caching between turns.
-- reloaded: names of loaded skills whose text was trimmed from the history (added at the end)
local function system_prompt(playername, s, reloaded)
	local cfg = llm.config()
	local game = core.get_game_info and core.get_game_info()
	local game_name = game and (game.title or game.id) or "unknown"
	local vision = cfg.vision and core.get_modpath("isogen") ~= nil
	local has_tool = function(name)
		local def = llm.tools[name]
		return def and (not def.privs or core.check_player_privs(playername, def.privs))
	end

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

	add_line("")
	add_line("# Building sense")
	add_line("- Build next to the player, not on or inside them, and never over existing builds unless asked.")
	add_line("- Rooms: at least 3 nodes headroom, doors 1 wide and 2 high with a way in, windows on each wall, "
		.. "a light about every 6 nodes.")
	add_line("- Use 2-3 contrasting materials (foundation, walls, trim/corners); avoid flat featureless walls. "
		.. "Roofs overhang by 1.")
	if has_tool("ask_user") then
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
	if has_tool("run_lua") then
		extras[#extras + 1] = "- run_lua is unsandboxed: use it only when no other tool can do the job; its direct "
			.. "core.* calls cannot be undone."
	end
	if #extras > 0 then
		add_line("")
		add_line("# Extras")
		for _, e in ipairs(extras) do add_line(e) end
	end

	local skills = has_tool("load_skill") and llm.list_skills(playername) or {}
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
	add_line("- undo reverts the player's last build step (shared with their other chats). Only undo your own "
		.. "mistakes, and say so.")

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
			add_line(llm.skill_text(name))
		end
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

	add_line("")
	add_line("# Replies")
	add_line("Plain text, 1-3 short sentences: say what you built and where (coordinates). No long lists. "
		.. "Only **bold** and `code` are rendered.")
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
			if not seen[name] and llm.skills[name] then
				reloaded[#reloaded + 1] = name
			end
		end
		table.sort(reloaded)
	end

	local out = {{role = "system", content = system_prompt(playername, s, reloaded)}}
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
			for _, name in ipairs(m.skills or {}) do
				local text = llm.skill_text(name)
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

local function finish(playername, s, status, outcome)
	s.busy = false
	s.cancel = nil
	s.tool = nil
	s.status = status or ""
	session.save(playername)
	notify(playername, s, {finished = outcome})
end

local step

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
		local result, failed, image = llm.run_tool(playername, name, tc["function"].arguments, ctx)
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
		s.tool = nil
		s.last_tool = name
		s.last_tool_failed = failed and true or nil
		core.after(0, run_tools, playername, s, calls, i + 1, iteration)
	end)
end

function step(playername, s, iteration)
	s.step = iteration
	s.status = iteration > 1 and ("thinking (step " .. iteration .. ")…") or "thinking…"
	notify(playername, s)

	llm.chat_completion(request_messages(playername, s), llm.get_tool_defs(playername), function(msg, err)
		if s.closed then return end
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
	end, {session = s.uid, player = playername, step = iteration})
end

-- send a user message in a session and run the agent loop
function session.send(playername, s, text)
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
	if mode ~= "tool" and llm.tools.load_skill then
		s.skills = s.skills or {}
		for _, name in ipairs(llm.match_skills(playername, text)) do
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
		if llm.skill_available(playername, name) then attached[#attached + 1] = name end
	end
	if mode == "auto" then
		for _, name in ipairs(hints) do attached[#attached + 1] = name end
		hints = {}
	end
	if #attached == 0 then attached = nil end
	if attached then
		s.skills = s.skills or {}
		for _, name in ipairs(attached) do s.skills[name] = true end
	end
	s.pending_skills = nil
	local removed = s.dropped_skills
	s.dropped_skills = nil
	add(s, {role = "user", content = text, context = player_context(playername, hints),
		skills = attached, skills_removed = removed})
	if attached then
		add(s, {role = "info", content = "skills attached: " .. table.concat(attached, ", ")})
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
	session.save(playername)
	step(playername, s, 1)
	return true
end

-- /llm skills load: the skill is attached to the player's next message in this session
function session.load_skill(playername, s, name)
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

-- text for /llm skills: the available skills and their state in the session
function session.skills_list(playername, s)
	local pending = {}
	for _, name in ipairs(s.pending_skills or {}) do pending[name] = true end
	local L = {("Skills for '%s' (llm.skill_mode = %s):"):format(s.title, llm.config().skill_mode)}
	local listed = {}
	for _, skill in ipairs(llm.list_skills(playername)) do
		listed[skill.name] = true
		local state = (s.skills or {})[skill.name] and " [loaded]" or (pending[skill.name] and " [next message]" or "")
		L[#L + 1] = "  " .. skill.name .. state .. ": " .. skill.description
	end
	for name in pairs(s.skills or {}) do
		if not listed[name] then L[#L + 1] = "  " .. name .. " [loaded, no longer available]" end
	end
	if #L == 1 then L[#L + 1] = "  (none)" end
	L[#L + 1] = "/llm skills load <name> | /llm skills unload <name>"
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
	end
end
