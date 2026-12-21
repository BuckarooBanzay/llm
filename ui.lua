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
--                                  input_big = bool, draft = string, view = nil | "skills" | "skill_edit",
--                                  skills_uid = uid, skills_rows = {name}, skills_scroll = n, skills_msg = string,
--                                  edit = {old_name, title, name, description, keywords, requires, body, script,
--                                          error, preview, confirm_delete}}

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

-- the skills panel: the state of each skill in one chat, see session.skill_state
local SKILL_ROW_H = 0.75
local SKILL_LIST_Y, SKILL_LIST_H = 1.6, 9.9
local SKILL_STATES = {
	{id = "off", label = "Off", color = "#7a2a2a", tip = "Turned off: not listed, matched or loadable in this chat"},
	{id = "auto", label = "Auto", color = "#1f5a6e", tip = "The model (and llm.skill_mode) decides when to load it"},
	{id = "on", label = "On", color = "#2f6a3c", tip = "Loaded: sent with your next message"},
}

local function skills_formspec(name, s)
	local st = get_state(name)
	local rows = session.skill_rows(name, s)
	local fs = {
		"formspec_version[7]",
		("size[%f,%f]"):format(W, H),
		("label[0.3,0.5;%s]"):format(esc("Skills of '" .. s.title .. "'")),
		("label[0.3,1.05;%s]"):format(core.colorize("#9a9a9a", esc(
			"Off: hidden from the model. Auto: loaded when the task matches (llm.skill_mode = "
			.. llm.config().skill_mode .. "). On: loaded, sent with your next message."))),
		("box[0.3,%f;%f,%f;#00000060]"):format(SKILL_LIST_Y, W - 0.6, SKILL_LIST_H),
		("scroll_container[0.3,%f;%f,%f;skills_scroll;vertical;%f]"):format(SKILL_LIST_Y, W - 1.0, SKILL_LIST_H,
			SCROLL_FACTOR),
	}
	st.skills_rows = {}
	local y = 0.15
	for i, row in ipairs(rows) do
		st.skills_rows[i] = row.name
		for j, def in ipairs(SKILL_STATES) do
			-- a skill that is no longer available can only be unloaded or kept off
			if not (row.unavailable and def.id == "on" and row.state ~= "on") then
				local btn = "sk_" .. def.id .. "_" .. i
				if row.state == def.id then
					fs[#fs + 1] = ("style[%s;bgcolor=%s;textcolor=#ffffff]"):format(btn, def.color)
				else
					fs[#fs + 1] = ("style[%s;bgcolor=#3a3d44;textcolor=#9a9a9a]"):format(btn)
				end
				fs[#fs + 1] = ("button[%f,%f;1.05,0.6;%s;%s]"):format(0.1 + (j - 1) * 1.1, y, btn, def.label)
				fs[#fs + 1] = ("tooltip[%s;%s]"):format(btn, esc(def.tip))
			end
		end
		local title_color = row.unavailable and "#9a9a9a" or (row.state == "off" and "#b07070" or "#e8e8e8")
		fs[#fs + 1] = ("label[3.6,%f;%s]"):format(y + 0.3, core.colorize(title_color, esc(shorten(row.name, 22))))
		if row.source then
			local source, color = row.source, "#808080"
			if row.source == "mine" then
				source, color = row.replaces and "mine (custom)" or "mine", "#a6e22e"
			elseif row.source == "shared" then
				source, color = "shared: " .. tostring(row.author), "#66d9ef"
			end
			fs[#fs + 1] = ("label[6.3,%f;%s]"):format(y + 0.3, core.colorize(color, esc(shorten(source, 16))))
		end
		-- a helper script runs in build_script while the skill is loaded: worth knowing for shared skills
		local description = (row.script and "[script] " or "") .. row.description
		fs[#fs + 1] = ("label[8.1,%f;%s]"):format(y + 0.3,
			core.colorize("#b8b8b8", esc(shorten(description, 62))))
		if not row.unavailable then
			local editable = row.source == "mine" or (row.source == "shared" and llm.can_edit_skills(name, "shared"))
			local tip = row.source == "mine" and "Change your skill"
				or (editable and "Change this shared skill (for every player)")
				or "Make your own copy of this skill: it replaces the original for you only"
			if row.updated then
				tip = tip .. "\nLast changed " .. os.date("%Y-%m-%d %H:%M", row.updated)
					.. (row.author and (" by " .. row.author) or "")
			end
			fs[#fs + 1] = ("button[15.1,%f;1.75,0.6;sk_edit_%d;%s]"):format(y, i, editable and "Edit" or "Customize")
			fs[#fs + 1] = ("tooltip[sk_edit_%d;%s]"):format(i, esc(tip))
		end
		y = y + SKILL_ROW_H
	end
	if #rows == 0 then
		fs[#fs + 1] = ("label[0.2,0.5;%s]"):format(esc("No skills are available."))
		y = 1
	end
	fs[#fs + 1] = "scroll_container_end[]"
	local max = math.max(0, math.ceil((y + 0.1 - SKILL_LIST_H) / SCROLL_FACTOR))
	st.skills_scroll = math.min(st.skills_scroll or 0, max)
	fs[#fs + 1] = ("scrollbaroptions[min=0;max=%d;smallstep=10;largestep=%d;thumbsize=%d]"):format(
		max, math.floor(SKILL_LIST_H / SCROLL_FACTOR * 0.8), math.floor(SKILL_LIST_H / SCROLL_FACTOR))
	fs[#fs + 1] = ("scrollbar[%f,%f;0.35,%f;vertical;skills_scroll;%d]"):format(W - 0.7, SKILL_LIST_Y,
		SKILL_LIST_H, st.skills_scroll)

	if st.skills_msg then
		fs[#fs + 1] = ("label[0.3,%f;%s]"):format(SKILL_LIST_Y + SKILL_LIST_H + 0.35,
			core.colorize("#e6db74", esc(st.skills_msg)))
	end
	local btn_y = INPUT_BOTTOM - INPUT_H_SMALL
	fs[#fs + 1] = ("button[0.3,%f;2.6,%f;skills_new;New skill]"):format(btn_y, INPUT_H_SMALL)
	fs[#fs + 1] = ("tooltip[skills_new;%s]"):format(esc(llm.can_edit_skills(name, "shared")
		and "Write a skill for yourself or, shared, for every player" or "Write a skill of your own (only you see it)"))
	fs[#fs + 1] = ("button[3.1,%f;6,%f;skills_default;Use these off-states for new chats]"):format(btn_y,
		INPUT_H_SMALL)
	fs[#fs + 1] = "tooltip[skills_default;New chat tabs start with the skills that are off here turned off]"
	fs[#fs + 1] = ("button[15.2,%f;2.5,%f;skills_back;Back to chat]"):format(btn_y, INPUT_H_SMALL)
	return table.concat(fs)
end

-- the skill editor (st.edit): a new skill, one of the player's own, a shared one, a copy of any skill, or a draft
-- the model wrote (draft_skill)
local EDIT_FIELDS = {"name", "description", "keywords", "requires", "body", "script"}
local SCOPES = {"mine", "shared"}

-- copies the editor fields a form sent into st.edit
local function read_edit_fields(e, fields)
	for _, f in ipairs(EDIT_FIELDS) do
		if fields["edit_" .. f] then e[f] = fields["edit_" .. f] end
	end
	local scope = SCOPES[tonumber(fields.edit_scope or "")]
	if scope then e.scope = scope end
end

local function new_edit(fields, key, title)
	local e = fields or {name = "", description = "", keywords = "", requires = "", body = "", script = ""}
	e.key, e.title, e.scope = key, title, "mine"
	return e
end

local function open_editor(name, skill_name)
	local st = get_state(name)
	-- the unsaved draft of the same skill (the window was closed with Esc)
	if st.edit and st.edit.key == (skill_name or "") then
		st.edit.confirm_delete = nil
		st.view = "skill_edit"
		return
	end
	local fields = skill_name and llm.skill_fields(name, skill_name)
	local skill = skill_name and llm.get_skill(name, skill_name)
	local e
	if fields and llm.is_personal_skill(name, skill_name) then
		e = new_edit(fields, skill_name, "Edit your skill '" .. skill_name .. "'")
		e.old = {scope = "mine", name = skill_name}
	elseif fields and skill.source == "shared" and llm.can_edit_skills(name, "shared") then
		e = new_edit(fields, skill_name, ("Edit the shared skill '%s' (last changed by %s)"):format(skill_name,
			tostring(skill.author)))
		e.old = {scope = "shared", name = skill_name}
		e.scope = "shared"
	elseif fields then
		e = new_edit(fields, skill_name, ("Customize '%s' (%s): your copy replaces it"):format(skill_name,
			skill.source))
	else
		e = new_edit(nil, skill_name or "", "New skill")
		e.name = skill_name or ""
	end
	st.edit = e
	st.view = "skill_edit"
end

-- the skill draft the model wrote in chat s
local function open_draft(name, s)
	local st = get_state(name)
	if not s.skill_draft then return false end
	if st.edit and st.edit.draft == s.skill_draft then
		st.view = "skill_edit"
		return true
	end
	local fields = {}
	for _, f in ipairs(EDIT_FIELDS) do fields[f] = s.skill_draft[f] or "" end
	local e = new_edit(fields, "draft:" .. s.uid, "Skill draft from '" .. s.title .. "': check it, then save")
	e.draft, e.draft_uid = s.skill_draft, s.uid
	st.edit = e
	st.skills_uid = st.skills_uid or s.uid
	st.view = "skill_edit"
	return true
end

local function editor_formspec(name)
	local st = get_state(name)
	local e = st.edit
	local fs = {
		"formspec_version[7]",
		("size[%f,%f]"):format(W, H),
		"style[edit_save;bgcolor=#2f6a3c]",
		"style[edit_delete;bgcolor=#7a2a2a]",
		("label[0.3,0.5;%s]"):format(esc(shorten(e.title, 95))),
	}
	if llm.can_edit_skills(name, "shared") then
		fs[#fs + 1] = ("dropdown[12.1,0.2;5.6,0.6;edit_scope;Only me,Every player (shared);%d;true]"):format(
			e.scope == "shared" and 2 or 1)
		fs[#fs + 1] = ("tooltip[edit_scope;%s]"):format(esc("Who gets the skill when you save it"))
	end
	if e.preview then
		local text, err = llm.preview_skill(e)
		fs[#fs + 1] = ("label[0.3,1.1;%s]"):format(core.colorize("#9a9a9a",
			esc("What the model gets when the skill is loaded (the list in the system prompt shows only "
				.. "the name and the description):")))
		fs[#fs + 1] = ("textarea[0.3,1.5;17.4,9.9;;;%s]"):format(esc(text or ""))
		e.error = err
	else
		-- labels are escaped like the values: a ";" in them would end the element's label
		local function input(kind, pos, field, label)
			fs[#fs + 1] = ("%s[%s;edit_%s;%s;%s]"):format(kind, pos, field, esc(label), esc(e[field] or ""))
		end
		input("field", "0.3,1.3;4,0.7", "name", "Name")
		input("field", "4.5,1.3;7.4,0.7", "keywords", "Keywords (comma separated: they select the skill for a message)")
		input("field", "12.1,1.3;5.6,0.7", "requires", "Required mods (comma separated)")
		input("field", "0.3,2.5;17.4,0.7", "description",
			"Description (one line: which tasks it is for; listed to the model)")
		input("textarea", "0.3,3.7;17.4,5.3", "body",
			"Instructions (Markdown; or paste a whole skill file and press Read file)")
		input("textarea", "0.3,9.5;17.4,1.9", "script", "Helper script (optional Lua: global functions build_script "
			.. "can call while the skill is loaded; '--' lines above a function describe it)")
		for _, f in ipairs(EDIT_FIELDS) do
			fs[#fs + 1] = ("field_close_on_enter[edit_%s;false]"):format(f)
		end
	end
	if e.error then
		fs[#fs + 1] = ("label[0.3,11.75;%s]"):format(core.colorize("#ff5555", esc(shorten(e.error, 150))))
	elseif e.info then
		fs[#fs + 1] = ("label[0.3,11.75;%s]"):format(core.colorize("#a6e22e", esc(shorten(e.info, 150))))
	end
	local btn_y = INPUT_BOTTOM - INPUT_H_SMALL
	fs[#fs + 1] = ("button[0.3,%f;2.4,%f;edit_save;Save]"):format(btn_y, INPUT_H_SMALL)
	fs[#fs + 1] = ("button[2.9,%f;3,%f;edit_preview;%s]"):format(btn_y, INPUT_H_SMALL,
		e.preview and "Back to editing" or "Preview")
	local delete_label, delete_tip
	if e.draft then
		delete_label, delete_tip = "Discard draft", "Throw the draft away"
	elseif e.old and e.old.scope == "shared" then
		delete_label, delete_tip = "Delete for all", "Delete the shared skill for every player"
	elseif e.old then
		delete_label = "Delete"
		local replaced = llm.replaced_skill(name, e.old.name)
		delete_tip = replaced and "Delete your copy: the " .. replaced.source .. " skill is used again"
			or "Delete this skill"
	end
	if delete_label then
		fs[#fs + 1] = ("button[6.1,%f;3.2,%f;edit_delete;%s]"):format(btn_y, INPUT_H_SMALL,
			e.confirm_delete and "Really?" or delete_label)
		fs[#fs + 1] = ("tooltip[edit_delete;%s]"):format(esc(delete_tip))
	end
	if not e.preview then
		fs[#fs + 1] = ("button[9.5,%f;2.6,%f;edit_import;Read file]"):format(btn_y, INPUT_H_SMALL)
		fs[#fs + 1] = ("tooltip[edit_import;%s]"):format(esc("Fill in all fields from a skill file (Markdown with "
			.. "a --- header) pasted into Instructions"))
	end
	if core.check_player_privs(name, {server = true}) then
		fs[#fs + 1] = ("button[12.3,%f;2.7,%f;edit_export;To world folder]"):format(btn_y, INPUT_H_SMALL)
		fs[#fs + 1] = ("tooltip[edit_export;%s]"):format(esc("Write the skill as a file into <world>/llm_skills "
			.. "(read at the next server start; a shared or personal skill of the same name still comes first)"))
	end
	fs[#fs + 1] = ("button[15.2,%f;2.5,%f;edit_cancel;Cancel]"):format(btn_y, INPUT_H_SMALL)
	return table.concat(fs)
end

-- the chat whose skills the panel shows; nil (back to the chat) when it was closed
local function skills_session(name)
	local st = get_state(name)
	return st.skills_uid and session.by_uid(name, st.skills_uid)
end

local function formspec(name)
	local st = get_state(name)
	if st.view == "skill_edit" and st.edit then
		return editor_formspec(name)
	end
	if st.view == "skills" or st.view == "skill_edit" then
		local ss = skills_session(name)
		if ss then
			st.view = "skills"
			return skills_formspec(name, ss)
		end
		st.view = nil
	end
	local s, pdata = session.current(name)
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
	local loaded = #(s.pending_skills or {})
	for _ in pairs(s.skills or {}) do loaded = loaded + 1 end
	fs[#fs + 1] = ("button[7.4,0.35;2,0.7;skills;%s]"):format(loaded > 0 and ("Skills (" .. loaded .. ")") or "Skills")
	fs[#fs + 1] = "tooltip[skills;Choose which skills (building guides) this chat uses]"
	if s.skill_draft then
		fs[#fs + 1] = "style[skill_draft;bgcolor=#1f5a6e]"
		fs[#fs + 1] = "button[9.5,0.35;1.8,0.7;skill_draft;Skill draft]"
		fs[#fs + 1] = "tooltip[skill_draft;The assistant wrote a skill draft: check it and save it]"
	end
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
		if st.view == "skill_edit" and st.edit then
			-- an unsaved skill stays: /llm skills edit, or the panel, opens it again
			read_edit_fields(st.edit, fields)
		end
		st.view = nil -- /llm opens the chat again, not the skills panel
		return true
	end
	if not core.check_player_privs(name, {llm = true}) then
		return true
	end

	if st.view == "skill_edit" and st.edit then
		local e = st.edit
		read_edit_fields(e, fields)
		if not fields.edit_delete then e.confirm_delete = nil end
		local back = function(msg)
			st.edit = nil
			st.view = "skills"
			st.skills_msg = msg
		end
		if fields.edit_cancel then
			back(nil)
		elseif fields.edit_preview then
			e.preview = not e.preview
			e.error, e.info = nil, nil
		elseif fields.edit_save then
			local skill, err = llm.save_skill(name, e.scope, e, e.old)
			if skill then
				local ds = e.draft_uid and session.by_uid(name, e.draft_uid)
				if ds and ds.skill_draft == e.draft then
					ds.skill_draft = nil
					session.save(name)
				end
				back(("Saved %s '%s' (version %d). Chats that loaded it get the new text with their next "
					.. "message."):format(skill.source == "shared" and "the shared skill" or "your skill", skill.name,
					skill.version))
			else
				e.error, e.info = err, nil
			end
		elseif fields.edit_delete then
			if not e.confirm_delete then
				e.confirm_delete = true
			elseif e.draft then
				local ds = e.draft_uid and session.by_uid(name, e.draft_uid)
				if ds and ds.skill_draft == e.draft then
					ds.skill_draft = nil
					session.save(name)
				end
				back("Discarded the skill draft.")
			elseif e.old then
				local ok, err = llm.delete_skill(name, e.old.scope, e.old.name)
				if ok then
					local now = llm.get_skill(name, e.old.name)
					back("Deleted '" .. e.old.name .. "'."
						.. (now and (" The " .. now.source .. " skill of that name is used again.") or ""))
				else
					e.error = err
				end
			end
		elseif fields.edit_import then
			local def = llm.parse_skill_markdown(e.body or "")
			if def.description or def.name then
				for _, f in ipairs(EDIT_FIELDS) do
					if def[f] then e[f] = f == "body" and def.body:trim() or def[f] end
				end
				e.script = def.script or ""
				e.error, e.info = nil, "Read the skill file: check the fields, then save."
			else
				e.error = "Instructions do not start with a skill file header (--- name: ... description: ... ---)."
			end
		elseif fields.edit_export then
			local path, err = llm.export_skill(name, e)
			if path then
				e.error, e.info = nil, "Written to " .. path .. " (read at the next server start)."
			else
				e.error = err
			end
		else
			return true
		end
		llm.show(name)
		return true
	end

	if st.view == "skills" then
		local ss = skills_session(name)
		if fields.skills_scroll and not (fields.skills_back or fields.skills_default) then
			local value = tonumber(fields.skills_scroll:match(":(%d+)"))
			local changed = false
			for field in pairs(fields) do
				if field:match("^sk_") then changed = true end
			end
			if value and not changed then
				st.skills_scroll = value
				return true
			end
		end
		if not ss or fields.skills_back then
			st.view = nil
			st.skills_msg = nil
			llm.show(name)
			return true
		end
		if fields.skills_default then
			local _, msg = session.save_skill_defaults(name, ss)
			st.skills_msg = msg
		elseif fields.skills_new then
			open_editor(name)
		end
		for field in pairs(fields) do
			local id, i = field:match("^sk_(%a+)_(%d+)$")
			local skill = i and st.skills_rows and st.skills_rows[tonumber(i)]
			if skill and id == "edit" then
				open_editor(name, skill)
				break
			elseif skill then
				local _, msg = session.set_skill_state(name, ss, skill, id)
				st.skills_msg = msg
				break
			end
		end
		llm.show(name)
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
			or fields.close_session or fields.stop or fields.plan_toggle or fields.input_toggle or fields.skills
			or fields.skill_draft or option) then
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
	elseif fields.skill_draft then
		st.skills_uid = s.uid
		st.skills_msg = nil
		open_draft(name, s)
	elseif fields.skills then
		st.view = "skills"
		st.skills_uid = s.uid
		st.skills_scroll = 0
		st.skills_msg = nil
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
	params = "[message] | skills [load|unload|off|auto <name>] | skills edit [name] | skills draft "
		.. "| task <instructions>",
	description = "Open the LLM chat assistant (optionally sending a message); skills: list, load, unload, turn "
		.. "off or back to auto the skills of the current chat, or write and edit your own; task: start a "
		.. "background subtask of the current chat in a new tab",
	privs = {llm = true},
	func = function(name, param)
		if not core.get_player_by_name(name) then
			return false, "You must be online to use the chat window"
		end
		param = param:trim()
		-- exactly "skills" or "skills load|unload|off|auto <name>"; anything else is a message
		local sub_cmd, skill = param:match("^skills%s+(%a+)%s+([%w_%-]+)$")
		local task = param:match("^task%s+(.+)$")
		if task then
			return llm.subtask.start_background(name, task)
		end
		local edit_name = param:match("^skills%s+edit%s+([%w_%-]+)$")
		if param == "skills" then
			return true, session.skills_list(name, session.current(name))
		elseif param == "skills draft" then
			local s = session.current(name)
			get_state(name).skills_uid = s.uid
			if not open_draft(name, s) then
				return false, "There is no skill draft in '" .. s.title .. "': ask the assistant to write one."
			end
			llm.show(name)
			return true
		elseif edit_name or param == "skills edit" then
			local st = get_state(name)
			st.skills_uid = session.current(name).uid
			st.skills_msg = nil
			open_editor(name, edit_name)
			llm.show(name)
			return true
		elseif skill and (sub_cmd == "load" or sub_cmd == "unload") then
			local s = session.current(name)
			if sub_cmd == "load" then
				return session.load_skill(name, s, skill)
			end
			return session.unload_skill(name, s, skill)
		elseif skill and (sub_cmd == "off" or sub_cmd == "auto") then
			return session.set_skill_state(name, session.current(name), skill, sub_cmd)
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
