-- Chat sessions and the agent (tool calling) loop
local json = llm.json
local util = llm.util

local session = {}
llm.session = session

local players = {} -- playername -> {sessions = {}, current = n, next_id = n}

-- callbacks run whenever a session changes: fn(playername, s, event)
-- event is nil, or {finished = "done" | "error" | "stopped" | "limit"} when the agent loop ends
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

local function system_prompt(playername)
	local cfg = llm.config()
	local lines = {
		"You are a helpful building assistant inside the voxel game Luanti (formerly Minetest), "
			.. "chatting with the player '" .. playername .. "' through a small in-game chat window.",
		"Coordinates: x = east, z = north, y = up. Every node (block) is a 1x1x1 cube at integer coordinates. "
			.. "A player's position is their feet; the node they stand on is at y - 1.",
	}
	local player = core.get_player_by_name(playername)
	if player then
		lines[#lines + 1] = ("The player is at %s and facing %s."):format(
			core.pos_to_string(vector.round(player:get_pos())), util.cardinal(player:get_look_dir()))
	end
	local game = core.get_game_info and core.get_game_info()
	if game then
		lines[#lines + 1] = "Game: " .. (game.title or game.id) .. "."
	end
	lines[#lines + 1] = "Use the tools to inspect and change the world. Node names differ between games: "
		.. "always look them up with search_items or list_nodes before building, never guess; "
		.. "suggest_palette lists the building materials with matching stairs, slabs, glass and lights. "
		.. "Prefer the bulk tools (fill_area, walls, roof, build_layers, shapes) over many single set_node calls; "
			.. "for anything larger or with repetition (houses, towers, patterns) write a build_script. "
			.. "Orientation (instead of raw param2): stairs climbs = direction you walk going up (+ upside_down); "
			.. "fence gates/panes along = x or z, the fence line; torches/signs/ladders attach = direction of the solid "
			.. "node they hang on (down = floor; wall/ceiling torch nodes are picked for you); logs axis; chests and "
			.. "furnaces facing = their front; fences and walls connect by themselves and need nothing. "
			.. "Build results list what was placed in which orientation ('oriented') and warn about stairs and "
			.. "furniture that look backwards: check them and fix what is wrong. "
		.. "Build next to the player (not on top of them) unless told otherwise. "
		.. "After building something larger, look at it with render_view and fix what is wrong. "
		.. "Every change can be reverted with the undo tool. Keep answers short."
	if cfg.system_prompt ~= "" then
		lines[#lines + 1] = cfg.system_prompt
	end
	return table.concat(lines, "\n")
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

	local out = {{role = "system", content = system_prompt(playername)}}
	local i = start
	while i <= #msgs do
		local m = msgs[i]
		if m.role == "assistant" and m.tool_calls then
			out[#out + 1] = {role = "assistant", content = (m.content and m.content ~= "") and m.content or json.null,
				tool_calls = m.tool_calls, reasoning_content = m.reasoning_content}
			-- make sure every tool call has a result
			local results = {}
			local images = {}
			local j = i + 1
			while msgs[j] and msgs[j].role == "tool" do
				results[msgs[j].tool_call_id] = msgs[j].content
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
		local result, failed, image = llm.run_tool(playername, name, tc["function"].arguments)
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
		-- reasoning models (e.g. deepseek) expect their reasoning back alongside tool calls;
		-- kept only on tool-calling messages, never displayed
		local reasoning = calls and type(msg.reasoning_content) == "string" and msg.reasoning_content ~= ""
			and msg.reasoning_content or nil
		add(s, {role = "assistant", content = content, tool_calls = calls, reasoning_content = reasoning})

		if not calls then
			return finish(playername, s, nil, "done")
		end

		run_tools(playername, s, calls, 1, iteration)
	end, {session = s.uid, player = playername})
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
	if #s.messages == 0 and s.title:find("^Chat %d+$") then
		s.title = text:gsub("%s+", " "):sub(1, 24)
	end
	add(s, {role = "user", content = text})
	s.busy = true
	s.cancel = nil
	s.started = core.get_us_time()
	s.tool = nil
	s.last_tool = nil
	s.last_tool_failed = nil
	session.save(playername)
	step(playername, s, 1)
	return true
end

function session.stop(playername, s)
	if s.busy then
		s.cancel = true
		s.status = "stopping…"
		notify(playername, s)
	end
end
