-- Formspec chat interface
local session = llm.session
local FORMNAME = "llm:main"

local W, H = 18, 13
local HIST_X, HIST_Y, HIST_W, HIST_H = 0.3, 1.25, 17.0, 10.0
local TEXT_W = HIST_W - 0.4
local CHARS_PER_LINE = 100  -- conservative estimate for TEXT_W
local PARA_H = 0.55       -- height of a line after a hard line break
local WRAP_H = 0.4        -- height of a soft-wrapped continuation line
local MAX_RENDERED = 80     -- most recent messages shown
local INPUT_BOTTOM = 12.8   -- bottom edge of the prompt input
local INPUT_H_SMALL = 0.8   -- one-line prompt field
local INPUT_H_BIG = 2.6     -- expanded multi-line prompt textarea
local SCROLL_FACTOR = 0.1

local state = {} -- playername -> {open = bool, follow = bool, scroll = n, scroll_max = n,
--                                  input_big = bool, draft = string}

local function get_state(name)
	local st = state[name]
	if not st then
		st = {follow = true, scroll = 0, scroll_max = 0}
		state[name] = st
	end
	return st
end

local function esc(s)
	return core.formspec_escape(s)
end

-- escape for hypertext markup and apply a little markdown
local function ht(s, markdown)
	s = s:gsub("\\", "\\\\"):gsub("<", "\\<")
	if markdown then
		s = s:gsub("```[%w_-]*\n?(.-)```", "<mono>%1</mono>")
		s = s:gsub("`([^`\n]+)`", "<mono>%1</mono>")
		s = s:gsub("%*%*([^*\n]+)%*%*", "<b>%1</b>")
		s = s:gsub("\n#+ ([^\n]+)", "\n<b>%1</b>")
		s = s:gsub("^#+ ([^\n]+)", "<b>%1</b>")
	end
	return s
end

local function shorten(s, max)
	s = tostring(s or "")
	if #s > max then
		return s:sub(1, max) .. "…"
	end
	return s
end

-- estimated display height of a plain text: hard line breaks start a new
-- paragraph (taller) than soft-wrapped continuation lines
local function text_height(text)
	local h = 0
	for line in (text .. "\n"):gmatch("(.-)\n") do
		local len = #line:gsub("[\128-\191]", "")
		h = h + PARA_H + math.max(0, math.ceil(len / CHARS_PER_LINE) - 1) * WRAP_H
	end
	return h
end

-- add spaces after JSON separators (not inside node names) so long results can wrap
local function spaced_json(s)
	s = s:gsub('([%]}"%d]),([^%s])', "%1, %2")
	s = s:gsub('":([^%s])', '": %1')
	return s
end

-- one line for an update_plan call in the history, the plan itself is shown above it
local function plan_call_text(arguments)
	local args = llm.json.decode(arguments)
	if type(args) ~= "table" or type(args.items) ~= "table" then return nil end
	local done, current = 0, nil
	for _, it in ipairs(args.items) do
		if type(it) == "table" then
			if it.status == "done" then done = done + 1 end
			if it.status == "doing" and not current and type(it.title) == "string" then current = it.title end
		end
	end
	local text = ("%d/%d done"):format(done, #args.items)
	if current then text = text .. ", now: " .. shorten(current, 60) end
	return text
end

-- returns markup and plain text (for height estimation) of a message
local function render_message(m)
	if m.role == "user" then
		local text = m.content or ""
		return "<b><style color=#7fd4ff>You:</style></b> " .. ht(text), "You: " .. text
	elseif m.role == "assistant" then
		local parts, plain = {}, {}
		if m.content and m.content:trim() ~= "" then
			local text = m.content:trim()
			parts[#parts + 1] = "<b><style color=#a6e22e>Assistant:</style></b> " .. ht(text, true)
			plain[#plain + 1] = "Assistant: " .. text
		end
		for _, tc in ipairs(m.tool_calls or {}) do
			local q = tc["function"].name == "ask_user" and llm.json.decode(tc["function"].arguments)
			local plan_text = tc["function"].name == "update_plan" and plan_call_text(tc["function"].arguments)
			if type(q) == "table" and type(q.question) == "string" then
				local text = q.question:trim()
				if type(q.options) == "table" and #q.options > 0 then
					local opts = {}
					for _, o in ipairs(q.options) do opts[#opts + 1] = tostring(o) end
					text = text .. "\n(" .. table.concat(opts, " / ") .. ")"
				end
				parts[#parts + 1] = "<b><style color=#66d9ef>Assistant asks:</style></b> " .. ht(text, true)
				plain[#plain + 1] = "Assistant asks: " .. text
			elseif plan_text then
				local text = plan_text
				parts[#parts + 1] = "<style color=#e6db74>→ <b>update_plan</b></style> <style color=#c8c0a0>"
					.. ht(text) .. "</style>"
				plain[#plain + 1] = "→ update_plan " .. text
			else
				local args = spaced_json(shorten(tc["function"].arguments, 240))
				parts[#parts + 1] = "<style color=#e6db74>→ <b>" .. ht(tc["function"].name) .. "</b></style> "
					.. "<style color=#c8c0a0>" .. ht(args) .. "</style>"
				plain[#plain + 1] = "→ " .. tc["function"].name .. " " .. args
			end
		end
		return table.concat(parts, "\n"), table.concat(plain, "\n")
	elseif m.role == "tool" and m.answer then
		local text = m.content or ""
		return "<b><style color=#7fd4ff>You:</style></b> " .. ht(text), "You: " .. text
	elseif m.role == "tool" and m.name == "update_plan" and not m.failed then
		-- the plan is shown above the history
		return "", ""
	elseif m.role == "tool" then
		local text = spaced_json(shorten(m.content, 300):gsub("\n", " "))
		local color = m.failed and "#ff7070" or "#9a9a9a"
		return "<style color=" .. color .. ">   ↳ " .. ht(text) .. "</style>", "   ↳ " .. text
	elseif m.role == "error" then
		local text = m.content or ""
		return "<b><style color=#ff5555>Error:</style></b> <style color=#ff9090>" .. ht(text) .. "</style>",
			"Error: " .. text
	elseif m.role == "summary" then
		local text = m.content or ""
		return "<style color=#7a8a9a>" .. ht(text) .. "</style>", text
	else
		local text = m.content or ""
		return "<style color=#9a9a9a><i>" .. ht(text) .. "</i></style>", text
	end
end

-- background tint and left accent strip of a message, by role; nil: drawn without a card
local CARDS = {
	user = {bg = "#1e3a5048", accent = "#7fd4ff"},
	assistant = {bg = "#ffffff0c", accent = "#a6e22e"},
	error = {bg = "#5a1e1e60", accent = "#ff5555"},
}

local function message_card(m)
	if m.role == "tool" and m.answer then return CARDS.user end
	return CARDS[m.role]
end

local PLAN_COLORS = {done = "#a6e22e", doing = "#e6db74", failed = "#ff7070", todo = "#c8c8c8"}
local PLAN_HEAD_H = 0.6       -- height of the one-line plan header
local PLAN_HEAD_CHARS = 80    -- characters that fit next to the expand button
local PLAN_LINE_H = 0.45      -- height of one line of the expanded plan
local PLAN_LIST_LINES = 8     -- expanded plan lines shown before it scrolls

-- done and total item counts of a plan
local function plan_progress(items)
	local done = 0
	for _, it in ipairs(items) do
		if it.status == "done" then done = done + 1 end
	end
	return done, #items
end

-- the plan in one line: progress, the current and failed steps and the next one; what does not fit
-- is counted as "+N more"
local function plan_header(items)
	local done, total = plan_progress(items)
	local color = done == total and PLAN_COLORS.done or "#ffffff"
	local head = ("Plan %d/%d"):format(done, total)
	local parts, len = {}, #head
	local open, shown = total - done, 0
	local function add(text, c)
		local room = PLAN_HEAD_CHARS - len - 4
		if #text > room then
			if room < 16 then return end
			text = shorten(text, room - 1)
		end
		parts[#parts + 1] = "<style color=" .. c .. ">" .. ht(text) .. "</style>"
		len = len + 4 + #text
		shown = shown + 1
	end
	for _, it in ipairs(items) do
		if it.status == "doing" then add("> " .. it.title, PLAN_COLORS.doing) end
	end
	for _, it in ipairs(items) do
		if it.status == "failed" then add("! " .. it.title, PLAN_COLORS.failed) end
	end
	for _, it in ipairs(items) do
		if it.status == "todo" then
			add("next: " .. it.title, "#9a9a9a")
			break
		end
	end
	if open == 0 then
		parts[#parts + 1] = "<style color=" .. PLAN_COLORS.done .. ">all done</style>"
	elseif open > shown then
		parts[#parts + 1] = "<style color=#9a9a9a>+" .. (open - shown) .. " more</style>"
	end
	return "<b><style color=" .. color .. ">" .. head .. "</style></b>    " .. table.concat(parts, "  ·  ")
end

-- the whole plan, one step per line: markup and its height
local function plan_list(items)
	local L = {}
	for _, it in ipairs(items) do
		local line = "<style color=" .. (PLAN_COLORS[it.status] or "#c8c8c8") .. ">"
			.. ht(llm.plan.MARKS[it.status] .. " " .. it.title) .. "</style>"
		if it.area then
			line = line .. "  <style color=#7a8a9a>" .. ht(llm.util.area_string(it.area)) .. "</style>"
		end
		L[#L + 1] = line
	end
	return table.concat(L, "\n"), 0.15 + math.min(#items, PLAN_LIST_LINES) * PLAN_LINE_H
end

local function formspec(name)
	local s, pdata = session.current(name)
	local st = get_state(name)
	local fs = {
		"formspec_version[7]",
		("size[%f,%f]"):format(W, H),
		-- send is the primary action, close deletes the session, stop interrupts the assistant
		"style[send;bgcolor=#2f6a3c]",
		"style[stop;bgcolor=#8a6a1e]",
		"style[close_session;bgcolor=#7a2a2a]",
		"style[opt1,opt2,opt3,opt4,opt5,opt6,opt7,opt8;bgcolor=#1f5a6e]",
		-- the prompt input draws no box of its own, it sits on the dark box drawn below
		"style[input;border=false;textcolor=#e8e8e8]",
	}

	-- tabs
	local titles = {}
	for i, sess in ipairs(pdata.sessions) do
		titles[i] = esc((sess.busy and "* " or "") .. sess.title)
	end
	titles[#titles + 1] = "+"
	fs[#fs + 1] = ("tabheader[0,0;tabs;%s;%d;false;true]"):format(table.concat(titles, ","), pdata.current)

	-- toolbar
	fs[#fs + 1] = ("field[0.3,0.35;5,0.7;title;;%s]"):format(esc(s.title))
	fs[#fs + 1] = "field_close_on_enter[title;false]"
	fs[#fs + 1] = "button[5.4,0.35;1.8,0.7;rename;Rename]"
	if s.busy then
		fs[#fs + 1] = "button[11.4,0.35;2,0.7;stop;Stop]"
	elseif s.waiting then
		fs[#fs + 1] = "button[11.4,0.35;2,0.7;stop;Dismiss]"
		fs[#fs + 1] = "tooltip[stop;Close the question without answering]"
	end
	fs[#fs + 1] = "button[13.5,0.35;2,0.7;clear;Clear]"
	fs[#fs + 1] = "button[15.6,0.35;2.1,0.7;close_session;Close]"
	fs[#fs + 1] = "tooltip[close_session;Delete this chat session]"
	fs[#fs + 1] = "tooltip[clear;Clear the history of this chat session]"

	-- the expanded prompt input takes its room from the history
	local input_h = st.input_big and INPUT_H_BIG or INPUT_H_SMALL
	local input_y = INPUT_BOTTOM - input_h
	local hist_full_h = HIST_H - (input_h - INPUT_H_SMALL)

	-- plan checklist, above the history
	local hist_y, hist_h = HIST_Y, hist_full_h
	if s.plan then
		local bw = 1.6
		fs[#fs + 1] = ("hypertext[%f,%f;%f,%f;plan;%s]"):format(HIST_X, HIST_Y + 0.1, HIST_W + 0.3 - bw,
			PLAN_HEAD_H - 0.1, esc(plan_header(s.plan)))
		fs[#fs + 1] = ("button[%f,%f;%f,0.5;plan_toggle;%s]"):format(HIST_X + HIST_W + 0.4 - bw, HIST_Y, bw,
			st.plan_open and "Hide plan" or "Show plan")
		fs[#fs + 1] = "tooltip[plan_toggle;Show or hide all steps of the plan]"
		local h = PLAN_HEAD_H
		if st.plan_open then
			local markup, list_h = plan_list(s.plan)
			fs[#fs + 1] = ("box[%f,%f;%f,%f;#00000040]"):format(HIST_X, HIST_Y + h, HIST_W + 0.4, list_h)
			fs[#fs + 1] = ("hypertext[%f,%f;%f,%f;plan_list;%s]"):format(HIST_X + 0.1, HIST_Y + h + 0.05,
				HIST_W + 0.2, list_h - 0.05, esc(markup))
			h = h + list_h
		end
		hist_y, hist_h = HIST_Y + h + 0.05, hist_full_h - h - 0.05
	end

	-- history
	fs[#fs + 1] = ("box[%f,%f;%f,%f;#00000060]"):format(HIST_X, hist_y, HIST_W + 0.4, hist_h)
	fs[#fs + 1] = ("scroll_container[%f,%f;%f,%f;hist;vertical;%f]"):format(
		HIST_X, hist_y, HIST_W, hist_h, SCROLL_FACTOR)
	local y = 0.1
	local first = math.max(1, #s.messages - MAX_RENDERED + 1)
	if first > 1 then
		fs[#fs + 1] = ("label[0.2,%f;%s]"):format(y + 0.2, esc("(" .. (first - 1) .. " older messages hidden)"))
		y = y + 0.5
	end
	if #s.messages == 0 then
		local cfg_err = llm.config_error()
		local text = cfg_err and ("<style color=#ff5555>" .. ht(cfg_err) .. "</style>")
			or ("<style color=#9a9a9a><i>Ask me to build or find something, e.g. "
				.. "\"build a small stone house next to me\".</i></style>")
		fs[#fs + 1] = ("hypertext[0.2,%f;%f,1.5;msg_hint;%s]"):format(y, TEXT_W, esc(text))
		y = y + 1.5
	end
	for i = first, #s.messages do
		local m = s.messages[i]
		local markup, plain = render_message(m)
		if markup ~= "" then
			local h = text_height(plain) + 0.1
			local card = message_card(m)
			if card then
				-- the card is a little taller than the text so it does not touch the first and last line
				fs[#fs + 1] = ("box[0.1,%f;%f,%f;%s]"):format(y, TEXT_W + 0.1, h + 0.1, card.bg)
				fs[#fs + 1] = ("box[0.1,%f;0.06,%f;%s]"):format(y, h + 0.1, card.accent)
				fs[#fs + 1] = ("hypertext[0.3,%f;%f,%f;msg%d;%s]"):format(y + 0.05, TEXT_W - 0.1, h, i, esc(markup))
				y = y + h + 0.25
			else
				fs[#fs + 1] = ("hypertext[0.3,%f;%f,%f;msg%d;%s]"):format(y, TEXT_W - 0.1, h, i, esc(markup))
				y = y + h + 0.1
			end
		end
	end
	fs[#fs + 1] = "scroll_container_end[]"

	local max = math.max(0, math.ceil((y + 0.2 - hist_h) / SCROLL_FACTOR))
	st.scroll_max = max
	if st.follow or st.scroll > max then
		st.scroll = max
	end
	fs[#fs + 1] = ("scrollbaroptions[min=0;max=%d;smallstep=10;largestep=%d;thumbsize=%d]"):format(
		max, math.floor(hist_h / SCROLL_FACTOR * 0.8), math.floor(hist_h / SCROLL_FACTOR))
	fs[#fs + 1] = ("scrollbar[%f,%f;0.35,%f;vertical;hist;%d]"):format(HIST_X + HIST_W + 0.05, hist_y, hist_h, st.scroll)

	-- status + input
	local status = s.status or ""
	if s.busy and status == "" then status = "working…" end
	local options = s.waiting and s.waiting.options
	if options then
		-- answers offered by ask_user, as buttons in place of the status line
		local gap = 0.15
		local bw = math.min(5, (W - 0.6 - gap * (#options - 1)) / #options)
		for i, o in ipairs(options) do
			fs[#fs + 1] = ("button[%f,%f;%f,0.55;%s;%s]"):format(0.3 + (i - 1) * (bw + gap), input_y - 0.65, bw,
				"opt" .. i, esc(o))
		end
	else
		if s.waiting then status = "waiting for your answer" end
		local color = status == "error" and "#ff5555" or (s.waiting and "#66d9ef" or "#e6db74")
		fs[#fs + 1] = ("label[0.3,%f;%s]"):format(input_y - 0.35, core.colorize(color, esc(status)))
	end
	local draft = esc(st.draft or "")
	-- a thin light outline around a dark input area
	fs[#fs + 1] = ("box[0.3,%f;14.3,%f;#5a606a]"):format(input_y, input_h)
	fs[#fs + 1] = ("box[0.325,%f;14.25,%f;#101216]"):format(input_y + 0.025, input_h - 0.05)
	if st.input_big then
		-- Enter adds a line here, so only the Send button sends
		fs[#fs + 1] = ("textarea[0.45,%f;14.05,%f;input;;%s]"):format(input_y + 0.1, input_h - 0.2, draft)
	else
		fs[#fs + 1] = ("field[0.45,%f;14.05,%f;input;;%s]"):format(input_y, input_h, draft)
		fs[#fs + 1] = "field_close_on_enter[input;false]"
	end
	local btn_y = INPUT_BOTTOM - INPUT_H_SMALL
	fs[#fs + 1] = ("button[14.75,%f;0.55,%f;input_toggle;%s]"):format(btn_y, INPUT_H_SMALL,
		st.input_big and "v" or "^")
	fs[#fs + 1] = ("tooltip[input_toggle;%s]"):format(st.input_big
		and "Back to a one-line input (Enter sends)"
		or "Multi-line input (Enter adds a line, send with the button)")
	fs[#fs + 1] = ("button[15.4,%f;2.3,%f;send;%s]"):format(btn_y, INPUT_H_SMALL, s.busy and "Busy…" or "Send")
	fs[#fs + 1] = "set_focus[input;true]"

	return table.concat(fs)
end

function llm.show(name)
	local st = get_state(name)
	st.open = true
	core.show_formspec(name, FORMNAME, formspec(name))
end

local function refresh(name)
	local st = state[name]
	if st and st.open and core.get_player_by_name(name) then
		core.show_formspec(name, FORMNAME, formspec(name))
	end
end

llm.register_on_session_update(function(name)
	refresh(name)
end)

-- whether the chat window is (probably) open for a player
function llm.ui_is_open(name)
	local st = state[name]
	return st ~= nil and st.open == true
end

core.register_on_player_receive_fields(function(player, formname, fields)
	if formname ~= FORMNAME then return end
	local name = player:get_player_name()
	local st = get_state(name)

	if fields.quit then
		st.open = false
		return true
	end
	if not core.check_player_privs(name, {llm = true}) then
		return true
	end

	local s, pdata = session.current(name)

	-- keep what was typed so far: a redraw would otherwise empty the input
	if fields.input then
		st.draft = fields.input
	end

	-- an ask_user option button: its text is the answer
	local option
	if s.waiting and s.waiting.options then
		for i, o in ipairs(s.waiting.options) do
			if fields["opt" .. i] then option = o end
		end
	end

	-- scrollbar movement: remember position, no redraw
	if fields.hist and not (fields.send or fields.key_enter_field or fields.rename or fields.clear
			or fields.close_session or fields.stop or fields.plan_toggle or fields.input_toggle or option) then
		local value = tonumber(fields.hist:match(":(%d+)"))
		local tab = tonumber(fields.tabs)
		if value and (not tab or tab == pdata.current) then
			st.scroll = value
			st.follow = value >= st.scroll_max
			return true
		end
	end

	local tab = tonumber(fields.tabs)
	if tab and tab ~= pdata.current then
		if tab > #pdata.sessions then
			session.new(name, pdata)
			session.save(name)
		else
			pdata.current = tab
		end
		st.follow = true
		llm.show(name)
		return true
	end

	if option then
		st.follow = true
		session.send(name, s, option)
	elseif fields.send or fields.key_enter_field == "input" then
		local text = fields.input or ""
		if text:trim() ~= "" then
			st.follow = true
			local ok, err = session.send(name, s, text)
			if ok then
				st.draft = nil
			elseif err then
				s.status = err
			end
		end
	elseif fields.rename or fields.key_enter_field == "title" then
		local title = (fields.title or ""):trim()
		if title ~= "" then
			s.title = title:sub(1, 40)
			session.save(name)
		end
	elseif fields.input_toggle then
		st.input_big = not st.input_big
	elseif fields.plan_toggle then
		st.plan_open = not st.plan_open
	elseif fields.stop then
		session.stop(name, s)
	elseif fields.clear then
		if not s.busy then
			s.messages = {}
			s.plan = nil
			s.waiting = nil
			s.status = ""
			session.save(name)
		end
	elseif fields.close_session then
		session.close(name, pdata.current)
		st.follow = true
	end

	llm.show(name)
	return true
end)

core.register_on_leaveplayer(function(player)
	state[player:get_player_name()] = nil
end)

core.register_chatcommand("llm", {
	params = "[message] | skills [load|unload <name>] | task <instructions>",
	description = "Open the LLM chat assistant (optionally sending a message); skills: list, load or unload "
		.. "the skills of the current chat; task: start a background subtask of the current chat in a new tab",
	privs = {llm = true},
	func = function(name, param)
		if not core.get_player_by_name(name) then
			return false, "You must be online to use the chat window"
		end
		param = param:trim()
		-- exactly "skills", "skills load <name>" or "skills unload <name>"; anything else is a message
		local sub_cmd, skill = param:match("^skills%s+(%a+)%s+([%w_%-]+)$")
		local task = param:match("^task%s+(.+)$")
		if task then
			return llm.subtask.start_background(name, task)
		end
		if param == "skills" then
			return true, session.skills_list(name, session.current(name))
		elseif skill and (sub_cmd == "load" or sub_cmd == "unload") then
			local s = session.current(name)
			if sub_cmd == "load" then
				return session.load_skill(name, s, skill)
			end
			return session.unload_skill(name, s, skill)
		end
		if param ~= "" then
			local s = session.current(name)
			local ok, err = session.send(name, s, param)
			if not ok then
				return false, err
			end
		end
		llm.show(name)
		return true
	end,
})
