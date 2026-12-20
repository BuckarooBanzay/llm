-- HUD status lines for running chat sessions, and a notification when one finishes
local session = llm.session

local UPDATE_INTERVAL = 0.5
local DONE_TIME = 6      -- seconds a finished session stays in the HUD
local LINE_HEIGHT = 20
local MAX_TITLE = 24
local MAX_REPLY = 120
local SPINNER = {"|", "/", "-", "\\"}

local COLOR_BUSY = 0xE6DB74
local COLOR_QUESTION = 0x66D9EF
local COLORS = {
	done = 0xA6E22E,
	error = 0xFF5555,
	stopped = 0x9A9A9A,
	limit = 0xFFA040,
	question = COLOR_QUESTION,
	closed = 0x9A9A9A,
}
local LABELS = {
	done = "done",
	error = "error",
	stopped = "stopped",
	limit = "tool limit reached",
	question = "asks",
	closed = "closed",
}

-- playername -> {ids = {hud ids}, lines = {{text, color}}, done = {{s, text, color, label, expires}},
--   wps = {[session uid] = {id = hud id, pos, name, color}}}
local players = {}
local tick = 0

local function shorten(s, max)
	s = tostring(s or ""):gsub("%s+", " ")
	if #s > max then
		return s:sub(1, max) .. "…"
	end
	return s
end

local function elapsed(s)
	local sec = s.started and math.floor((core.get_us_time() - s.started) / 1e6) or 0
	if sec < 60 then
		return sec .. "s"
	end
	return ("%dm%02ds"):format(math.floor(sec / 60), sec % 60)
end

-- subtasks are indented under their parent (their titles start with "↳")
local function prefix(s)
	return s.parent_uid and "   " or "llm: "
end

local function busy_line(s, max_steps)
	local parts = {prefix(s) .. shorten(s.title, MAX_TITLE)}
	if s.cancel then
		parts[#parts + 1] = "stopping"
	else
		parts[#parts + 1] = ("step %d/%d"):format(s.step or 1, max_steps)
	end
	if s.subtask_wait then
		parts[#parts + 1] = "waiting for subtask: " .. shorten(s.subtask_wait, MAX_TITLE)
	elseif s.tool then
		parts[#parts + 1] = "running " .. s.tool
	elseif s.last_tool then
		parts[#parts + 1] = s.last_tool .. (s.last_tool_failed and " (failed)" or "")
	end
	parts[#parts + 1] = elapsed(s)
	return SPINNER[tick % #SPINNER + 1] .. " " .. table.concat(parts, " · ")
end

local function get_entry(name)
	local e = players[name]
	if not e then
		e = {ids = {}, lines = {}, done = {}, wps = {}}
		players[name] = e
	end
	return e
end

-- where a session's waypoint goes: above the area its tools changed, else where the player was
local function waypoint_pos(s)
	local a = s.work_area
	if a then
		return {
			x = math.floor((a.minp.x + a.maxp.x) / 2 + 0.5),
			y = a.maxp.y + 1,
			z = math.floor((a.minp.z + a.maxp.z) / 2 + 0.5),
		}
	end
	return s.anchor
end

-- brings the session waypoints of a player in line with the given list of {s, name, color}
local function render_waypoints(player, e, wanted)
	local keep = {}
	for _, w in ipairs(wanted) do
		local pos = waypoint_pos(w.s)
		if pos and not keep[w.s.uid] then
			keep[w.s.uid] = true
			local wp = e.wps[w.s.uid]
			if not wp then
				e.wps[w.s.uid] = {
					id = player:hud_add({
						type = "waypoint",
						hud_elem_type = "waypoint", -- before 5.9
						name = w.name,
						text = "m",
						precision = 1,
						number = w.color,
						world_pos = pos,
						z_index = 90,
					}),
					pos = pos, name = w.name, color = w.color,
				}
			else
				if not vector.equals(wp.pos, pos) then
					player:hud_change(wp.id, "world_pos", pos)
					wp.pos = pos
				end
				if wp.name ~= w.name then
					player:hud_change(wp.id, "name", w.name)
					wp.name = w.name
				end
				if wp.color ~= w.color then
					player:hud_change(wp.id, "number", w.color)
					wp.color = w.color
				end
			end
		end
	end
	for uid, wp in pairs(e.wps) do
		if not keep[uid] then
			player:hud_remove(wp.id)
			e.wps[uid] = nil
		end
	end
end

-- brings the HUD elements of a player in line with the running and recently finished sessions
local function render(name)
	local e = players[name]
	local player = core.get_player_by_name(name)
	if not e or not player then
		players[name] = nil
		return
	end
	local cfg = llm.config()
	local now = core.get_us_time()

	local lines = {}
	local wanted = {}
	if cfg.hud then
		for _, s in ipairs(session.get_pdata(name).sessions) do
			if s.busy then
				lines[#lines + 1] = {busy_line(s, cfg.max_tool_iterations), COLOR_BUSY}
				wanted[#wanted + 1] = {
					s = s, color = COLOR_BUSY,
					name = ("%s · %s"):format(shorten(s.title, MAX_TITLE),
						s.cancel and "stopping" or ("step %d"):format(s.step or 1)),
				}
			elseif s.waiting then
				-- stays until answered or dismissed
				lines[#lines + 1] = {("? llm: %s · waiting for your answer"):format(shorten(s.title, MAX_TITLE)),
					COLOR_QUESTION}
				wanted[#wanted + 1] = {s = s, color = COLOR_QUESTION,
					name = ("%s · question"):format(shorten(s.title, MAX_TITLE))}
			end
		end
		for _, d in ipairs(e.done) do
			if d.expires > now then
				lines[#lines + 1] = {d.text, d.color}
				if not d.s.closed then
					wanted[#wanted + 1] = {s = d.s, color = d.color,
						name = ("%s · %s"):format(shorten(d.s.title, MAX_TITLE), d.label)}
				end
			end
		end
	end
	if not cfg.hud_waypoints then
		wanted = {}
	end
	render_waypoints(player, e, wanted)
	for i = #e.done, 1, -1 do
		if e.done[i].expires <= now then
			table.remove(e.done, i)
		end
	end

	for i, line in ipairs(lines) do
		local old = e.lines[i]
		if not e.ids[i] then
			e.ids[i] = player:hud_add({
				type = "text",
				hud_elem_type = "text", -- before 5.9
				position = {x = 1, y = 0.3},
				offset = {x = -12, y = (i - 1) * LINE_HEIGHT},
				alignment = {x = -1, y = 1},
				scale = {x = 100, y = 100},
				text = line[1],
				number = line[2],
				z_index = 100,
			})
		else
			if old[1] ~= line[1] then
				player:hud_change(e.ids[i], "text", line[1])
			end
			if old[2] ~= line[2] then
				player:hud_change(e.ids[i], "number", line[2])
			end
		end
	end
	for i = #e.ids, #lines + 1, -1 do
		player:hud_remove(e.ids[i])
		e.ids[i] = nil
	end
	e.lines = lines

	if #lines == 0 and #e.done == 0 then
		players[name] = nil -- nothing to show: stop updating until the next session event
	end
end

-- the text that ended the run: the last reply or error
local function result_text(s, outcome)
	if outcome == "question" then
		return s.waiting and s.waiting.question
	end
	for i = #s.messages, 1, -1 do
		local m = s.messages[i]
		if outcome == "error" and m.role == "error" then
			return m.content
		elseif outcome == "done" and m.role == "assistant" and m.content and m.content:trim() ~= "" then
			return m.content:trim():match("^[^\n]*")
		elseif m.role == "user" then
			break
		end
	end
end

local function on_finished(name, s, outcome)
	local e = get_entry(name)
	local color = COLORS[outcome] or COLORS.done
	local label = LABELS[outcome] or outcome
	local text = ("%s%s · %s · %s"):format(prefix(s), shorten(s.title, MAX_TITLE), label, elapsed(s))
	for i = #e.done, 1, -1 do
		if e.done[i].s == s then
			table.remove(e.done, i)
		end
	end
	-- an open question has its own HUD line until it is answered
	if outcome ~= "question" then
		e.done[#e.done + 1] = {s = s, text = text, color = color, label = label,
			expires = core.get_us_time() + DONE_TIME * 1e6}
	end

	-- the chat window shows the result itself; a subtask's report goes to the chat that waited for it
	if llm.ui_is_open(name) or not core.get_player_by_name(name) or (s.task and s.task.delivered)
			or outcome == "closed" then
		return
	end
	local msg = "[llm] " .. shorten(s.title, MAX_TITLE) .. " " .. label
	local reply = result_text(s, outcome)
	if reply and reply ~= "" then
		msg = msg .. ": " .. shorten(reply, MAX_REPLY)
	end
	local hint = outcome == "question" and " (/llm <answer>, or /llm to open)" or " (/llm to open)"
	core.chat_send_player(name, core.colorize(("#%06X"):format(color), msg) .. hint)
	local sound = llm.config().notify_sound
	if sound ~= "" then
		core.sound_play(sound, {to_player = name, gain = 0.7}, true)
	end
end

llm.register_on_session_update(function(name, s, event)
	if event and event.finished then
		on_finished(name, s, event.finished)
	else
		get_entry(name)
	end
	render(name)
end)

local timer = 0
core.register_globalstep(function(dtime)
	timer = timer + dtime
	if timer < UPDATE_INTERVAL then return end
	timer = 0
	tick = tick + 1
	for name in pairs(players) do
		render(name)
	end
end)

-- open questions survive a reconnect or restart: show them again
core.register_on_joinplayer(function(player)
	local name = player:get_player_name()
	core.after(1, function()
		if not core.get_player_by_name(name) or not core.check_player_privs(name, {llm = true}) then return end
		for _, s in ipairs(session.get_pdata(name).sessions) do
			if s.waiting then
				get_entry(name)
				render(name)
				return
			end
		end
	end)
end)

core.register_on_leaveplayer(function(player)
	-- hud ids are gone after a reconnect; the next session event recreates the entry
	players[player:get_player_name()] = nil
end)
