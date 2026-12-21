-- mtt tests of the per-chat skill states (run with mtt_enable = true, mtt_filter = llm)
local session -- llm.session is set later than this file runs
local NAME = "llm_spec_skills"

-- a fresh player without stored sessions, with two skills that need no mods
local function setup()
	session = llm.session
	llm.register_skill("spec_alpha", {description = "spec skill alpha", body = "alpha body", keywords = "alphaword"})
	llm.register_skill("spec_beta", {description = "spec skill beta", body = "beta body"})
	local pdata = session.get_pdata(NAME)
	pdata.sessions = {}
	pdata.skills_off_default = nil
	return session.new(NAME, pdata), pdata
end

local function names(list)
	local res = {}
	for _, skill in ipairs(list) do res[skill.name] = true end
	return res
end

mtt.register("skills: off hides a skill from listing, matching and load_skill", function(callback)
	local s = setup()
	assert(session.skill_state(s, "spec_alpha") == "auto")
	assert(session.set_skill_state(NAME, s, "spec_alpha", "off"))
	assert(session.skill_state(s, "spec_alpha") == "off")
	assert(not names(llm.list_skills(NAME, s)).spec_alpha)
	assert(names(llm.list_skills(NAME)).spec_alpha, "still available without a session")
	assert(#llm.match_skills(NAME, "an alphaword here", s) == 0)
	assert(#llm.match_skills(NAME, "an alphaword here") == 1)
	local ok, err = pcall(llm.tools.load_skill.func, NAME, {name = "spec_alpha"}, {session = s})
	assert(not ok and tostring(err):find("turned skill 'spec_alpha' off"), tostring(err))
	assert(not session.load_skill(NAME, s, "spec_alpha"))
	-- back to auto
	assert(session.set_skill_state(NAME, s, "spec_alpha", "auto"))
	assert(s.skills_off == nil)
	assert(names(llm.list_skills(NAME, s)).spec_alpha)
	callback()
end)

mtt.register("skills: on, then off unloads and tells the model", function(callback)
	local s = setup()
	assert(session.set_skill_state(NAME, s, "spec_beta", "on"))
	assert(session.skill_state(s, "spec_beta") == "on")
	assert(table.indexof(s.pending_skills, "spec_beta") == 1)
	-- loaded by the model
	assert(llm.tools.load_skill.func(NAME, {name = "spec_beta"}, {session = s}):find("^# Skill: spec_beta"))
	assert(s.skills.spec_beta and not s.pending_skills)
	assert(session.set_skill_state(NAME, s, "spec_beta", "off"))
	assert(not s.skills.spec_beta)
	assert(s.dropped_skills and s.dropped_skills[1] == "spec_beta")
	assert(not session.set_skill_state(NAME, s, "spec_beta", "off"), "already off")
	-- straight from off to on
	assert(session.set_skill_state(NAME, s, "spec_beta", "on"))
	assert(not s.skills_off and table.indexof(s.pending_skills, "spec_beta") == 1)
	callback()
end)

mtt.register("skills: new chats start with the saved off-states, subtasks with their parent's", function(callback)
	local s, pdata = setup()
	session.set_skill_state(NAME, s, "spec_alpha", "off")
	assert(session.new(NAME, pdata).skills_off == nil, "no defaults saved yet")
	session.save_skill_defaults(NAME, s)
	local s2 = session.new(NAME, pdata)
	assert(s2.skills_off and s2.skills_off.spec_alpha)
	s2.skills_off.spec_alpha = nil -- a copy, not shared
	assert(pdata.skills_off_default.spec_alpha)
	session.set_skill_state(NAME, s, "spec_beta", "off")
	local child = session.new(NAME, pdata, s)
	assert(child.skills_off.spec_alpha and child.skills_off.spec_beta)
	callback()
end)

-- runs fn with the API replaced: returns the messages of each request (the request never completes)
local function capture_requests(fn)
	local requests = {}
	local orig_err, orig_chat = llm.config_error, llm.chat_completion
	llm.config_error = function() return nil end
	llm.chat_completion = function(msgs) requests[#requests + 1] = msgs end
	local ok, err = pcall(fn)
	llm.config_error, llm.chat_completion = orig_err, orig_chat
	assert(ok, err)
	return requests
end

-- the user messages of a request, joined
local function user_text(msgs)
	local res = {}
	for _, m in ipairs(msgs) do
		if m.role == "user" then res[#res + 1] = m.content end
	end
	return table.concat(res, "\n")
end

local function system_text(msgs)
	return msgs[1].content
end

local function clear_personal()
	for _, n in ipairs({"spec_alpha", "spec_mine", "spec_renamed"}) do
		if llm.is_personal_skill(NAME, n) then llm.delete_personal_skill(NAME, n) end
	end
end

mtt.register("skills: personal skills are saved, listed and replace global ones for their owner only",
		function(callback)
	setup()
	clear_personal()
	local skill, err = llm.save_personal_skill(NAME, {name = "spec_mine", description = "my own",
		keywords = "mineword", body = "mine body", script = "-- says hi\nfunction spec_hi(a) end"})
	assert(skill, err)
	assert(skill.version == 1 and skill.rev == "mine:1" and skill.helpers[1].sig == "spec_hi(a)")
	local listed = names(llm.list_skills(NAME))
	assert(listed.spec_mine and listed.spec_alpha)
	assert(not names(llm.list_skills("someone_else")).spec_mine, "only the owner sees it")
	assert(llm.match_skills(NAME, "a mineword")[1] == "spec_mine")
	-- a copy of a global skill replaces it for the owner
	assert(llm.save_personal_skill(NAME, {name = "spec_alpha", description = "my alpha", body = "my alpha body"}))
	assert(llm.get_skill(NAME, "spec_alpha").body == "my alpha body")
	assert(llm.get_skill("someone_else", "spec_alpha").body == "alpha body")
	assert(llm.skill_text("spec_alpha", NAME):find("my alpha body", 1, true))
	-- invalid input is refused with a message
	assert(not llm.save_personal_skill(NAME, {name = "bad name", description = "x", body = "x"}))
	assert(not llm.save_personal_skill(NAME, {name = "spec_x", description = "", body = "x"}))
	local ok, msg = llm.save_personal_skill(NAME, {name = "spec_x", description = "x", body = "x",
		script = "function ("})
	assert(not ok and msg:find("spec_x"), msg)
	assert(not llm.save_personal_skill(NAME, {name = "spec_mine", description = "x", body = "x"}, "spec_alpha"),
		"renaming onto another own skill")
	-- rename keeps counting versions, deleting the copy brings the original back
	local renamed = llm.save_personal_skill(NAME, {name = "spec_renamed", description = "x", body = "y"},
		"spec_mine")
	assert(renamed.version == 2 and not llm.is_personal_skill(NAME, "spec_mine"))
	assert(llm.delete_personal_skill(NAME, "spec_alpha"))
	assert(llm.get_skill(NAME, "spec_alpha").body == "alpha body")
	-- stored: a fresh load finds them (storage round trip)
	assert(llm.storage_load_skills("player:" .. NAME).spec_renamed.body == "y")
	clear_personal()
	callback()
end)

mtt.register("skills: a changed skill is sent again with the next message, old messages keep their text",
		function(callback)
	local s = setup()
	clear_personal()
	assert(llm.save_personal_skill(NAME, {name = "spec_mine", description = "my own", body = "version one"}))
	session.set_skill_state(NAME, s, "spec_mine", "on")
	local requests = capture_requests(function()
		assert(session.send(NAME, s, "first message"))
	end)
	assert(s.skills.spec_mine == "mine:1")
	assert(user_text(requests[1]):find("version one", 1, true))
	-- the model answered; the player edits the skill
	s.busy = false
	s.messages[#s.messages + 1] = {role = "assistant", content = "ok"}
	assert(llm.save_personal_skill(NAME, {name = "spec_mine", description = "my own", body = "version two"},
		"spec_mine"))
	requests = capture_requests(function()
		assert(session.send(NAME, s, "second message"))
	end)
	local text = user_text(requests[1])
	local first = text:find("version one", 1, true)
	local second = text:find("version two", 1, true)
	assert(first and second and first < second, text)
	assert(text:find("[skills changed by the player: spec_mine", 1, true))
	assert(s.skills.spec_mine == "mine:2")
	-- no change: not sent again
	s.busy = false
	s.messages[#s.messages + 1] = {role = "assistant", content = "ok"}
	requests = capture_requests(function()
		assert(session.send(NAME, s, "third message"))
	end)
	local _, count = user_text(requests[1]):gsub("# Skill: spec_mine", "")
	assert(count == 2, "attached twice in total, got " .. count)
	-- the model's load_skill of a changed skill returns the new text
	s.busy = false
	assert(llm.save_personal_skill(NAME, {name = "spec_mine", description = "my own", body = "version three"},
		"spec_mine"))
	local res = llm.tools.load_skill.func(NAME, {name = "spec_mine"}, {session = s})
	assert(res:find("version three", 1, true) and s.skills.spec_mine == "mine:3", res)
	assert(llm.tools.load_skill.func(NAME, {name = "spec_mine"}, {session = s}):find("already loaded"))
	assert(not system_text(requests[1]):find("version", 1, true), "skill text stays out of the system prompt")
	clear_personal()
	callback()
end)

-- number of parameters (separated by unescaped ";") each element type may have
local PARAMS = {
	field = {5}, textarea = {5}, button = {4}, label = {2}, tooltip = {2, 4}, dropdown = {5, 6}, hypertext = {4},
	box = {3}, field_close_on_enter = {2}, scrollbar = {5}, scroll_container = {4, 5}, size = {1},
	formspec_version = {1}, set_focus = {1, 2},
}

-- checks the elements of a formspec: a text with an unescaped ";" or "]" breaks its element
local function check_formspec(fs)
	local elements, cur, i = {}, {}, 1
	while i <= #fs do
		local c = fs:sub(i, i)
		if c == "\\" then
			cur[#cur + 1] = fs:sub(i, i + 1)
			i = i + 1
		elseif c == "]" then
			elements[#elements + 1] = table.concat(cur)
			cur = {}
		else
			cur[#cur + 1] = c
		end
		i = i + 1
	end
	for _, el in ipairs(elements) do
		local kind, params = el:match("^([%w_]+)%[(.*)$")
		assert(kind, "not an element: " .. el)
		local allowed = PARAMS[kind]
		if allowed then
			-- count the parameters, skipping escaped characters
			local n, j = 1, 1
			while j <= #params do
				local c = params:sub(j, j)
				if c == "\\" then j = j + 1 elseif c == ";" then n = n + 1 end
				j = j + 1
			end
			assert(table.indexof(allowed, n) > 0, ("%s with %d parameters: %s]"):format(kind, n, el))
		end
	end
end

local last_shown -- the formspec the last click showed

-- sends fields to the chat window as if the player clicked; returns the formspec shown next. Like a client, it
-- also sends the value of each scrollbar of the formspec shown before ("VAL:n": it was not scrolled).
local function click(fields)
	for scrollbar in (last_shown or ""):gmatch("scrollbar%[[^;]*;[^;]*;[^;]*;([%w_]+);") do
		fields[scrollbar] = fields[scrollbar] or "VAL:0"
	end
	local shown
	local orig = core.show_formspec
	core.show_formspec = function(_, _, fs) shown = fs end -- luacheck: ignore 122
	local player = {get_player_name = function() return NAME end, is_player = function() return true end}
	local ok, err = pcall(function()
		for _, fn in ipairs(core.registered_on_player_receive_fields) do
			if fn(player, "llm:main", fields) then break end
		end
	end)
	core.show_formspec = orig -- luacheck: ignore 122
	assert(ok, err)
	if shown then check_formspec(shown) end
	last_shown = shown
	return shown
end

mtt.register("skills: panel and editor create, customize and delete skills", function(callback)
	local s = setup()
	clear_personal()
	core.set_player_privs(NAME, {llm = true})
	session.get_pdata(NAME).current = table.indexof(session.get_pdata(NAME).sessions, s)
	local fs = click({skills = "Skills"})
	assert(fs and fs:find("Skills of", 1, true) and fs:find("spec_alpha", 1, true), fs)
	-- a new skill: an error first, then saved
	fs = click({skills_new = "New skill"})
	assert(fs:find("label[0.3,0.5;New skill]", 1, true), fs)
	fs = click({edit_save = "Save", edit_name = "spec_mine", edit_description = "", edit_body = "b",
		edit_keywords = "", edit_requires = "", edit_script = ""})
	assert(fs:find("description is empty", 1, true), fs)
	fs = click({edit_preview = "Preview", edit_name = "spec_mine", edit_description = "mine", edit_body = "b",
		edit_keywords = "", edit_requires = "", edit_script = ""})
	assert(fs:find("# Skill: spec_mine", 1, true), fs)
	fs = click({edit_save = "Save"}) -- the preview has no fields: the stored ones are saved
	assert(fs:find("Saved your skill 'spec_mine' (version 1)", 1, true), fs)
	assert(llm.get_skill(NAME, "spec_mine").body == "b")
	-- customize a global skill
	local rows = session.skill_rows(NAME, s)
	local alpha
	for i, row in ipairs(rows) do if row.name == "spec_alpha" then alpha = i end end
	fs = click({["sk_edit_" .. alpha] = "Customize"})
	assert(fs:find("Customize 'spec_alpha'", 1, true) and fs:find("alpha body", 1, true), fs)
	fs = click({edit_save = "Save", edit_name = "spec_alpha", edit_description = "spec skill alpha",
		edit_body = "custom alpha", edit_keywords = "alphaword", edit_requires = "", edit_script = ""})
	assert(fs:find("mine (custom)", 1, true), fs)
	assert(llm.get_skill(NAME, "spec_alpha").body == "custom alpha")
	-- delete needs a second click
	fs = click({["sk_edit_" .. alpha] = "Edit"})
	assert(fs:find("Edit your skill 'spec_alpha'", 1, true), fs)
	fs = click({edit_delete = "Delete"})
	assert(fs:find("Really?", 1, true) and llm.is_personal_skill(NAME, "spec_alpha"))
	fs = click({edit_delete = "Really?"})
	assert(fs:find("The mod skill of that name is used again", 1, true) and not llm.is_personal_skill(NAME, "spec_alpha"), fs)
	fs = click({skills_back = "Back to chat"})
	assert(fs:find("Skills", 1, true) and not fs:find("Skills of", 1, true))
	clear_personal()
	callback()
end)

local OTHER = "llm_spec_skills_other"

local function clear_shared()
	for _, n in ipairs({"spec_shared", "spec_alpha", "spec_moved"}) do
		if llm.is_shared_skill(n) then assert(llm.delete_skill(NAME, "shared", n)) end
	end
end

mtt.register("skills: shared skills need llm_skills, every player gets them, own skills come first",
		function(callback)
	setup()
	clear_personal()
	core.set_player_privs(NAME, {llm = true, llm_skills = true})
	core.set_player_privs(OTHER, {llm = true})
	clear_shared()
	local fields = {name = "spec_shared", description = "shared one", body = "shared body",
		script = "function spec_shared_fn() end"}
	assert(not llm.save_skill(OTHER, "shared", fields), "needs llm_skills")
	local skill, err = llm.save_skill(NAME, "shared", fields)
	assert(skill, err)
	assert(skill.rev == "shared:1" and skill.author == NAME)
	assert(llm.get_skill(OTHER, "spec_shared").body == "shared body")
	assert(names(llm.list_skills(OTHER)).spec_shared)
	-- a shared skill replaces a global one for everybody, a personal one replaces both for its owner
	assert(llm.save_skill(NAME, "shared", {name = "spec_alpha", description = "shared alpha", body = "sa"}))
	assert(llm.get_skill(OTHER, "spec_alpha").body == "sa")
	assert(llm.replaced_skill(OTHER, "spec_alpha").source == "mod")
	assert(llm.save_skill(OTHER, "mine", {name = "spec_alpha", description = "own alpha", body = "oa"}))
	assert(llm.get_skill(OTHER, "spec_alpha").body == "oa" and llm.get_skill(NAME, "spec_alpha").body == "sa")
	assert(llm.replaced_skill(OTHER, "spec_alpha").source == "shared")
	-- rows: author, helper script
	local s2 = session.new(OTHER, session.get_pdata(OTHER))
	for _, row in ipairs(session.skill_rows(OTHER, s2)) do
		if row.name == "spec_shared" then
			assert(row.source == "shared" and row.author == NAME and row.script, dump(row))
		end
	end
	assert(session.skills_list(OTHER, s2):find("shared by " .. NAME, 1, true))
	-- others cannot delete it; moving a personal skill into the shared ones removes the personal one
	assert(not llm.delete_skill(OTHER, "shared", "spec_shared"))
	assert(llm.save_skill(NAME, "mine", {name = "spec_moved", description = "m", body = "m"}))
	local moved = llm.save_skill(NAME, "shared", {name = "spec_moved", description = "m", body = "m2"},
		{scope = "mine", name = "spec_moved"})
	assert(moved and moved.version == 2 and not llm.is_personal_skill(NAME, "spec_moved")
		and llm.is_shared_skill("spec_moved"))
	assert(not llm.save_skill(NAME, "shared", {name = "spec_moved", description = "x", body = "x"}), "name taken")
	llm.delete_skill(OTHER, "mine", "spec_alpha")
	clear_shared()
	clear_personal()
	callback()
end)

mtt.register("skills: draft_skill keeps a draft for the player, the editor saves it", function(callback)
	local s = setup()
	clear_personal()
	core.set_player_privs(NAME, {llm = true})
	assert(llm.tool_usable(NAME, "draft_skill", s))
	assert(not llm.tool_usable(NAME, "draft_skill", {task = {}}), "not in subtasks")
	local ok = pcall(llm.tools.draft_skill.func, NAME, {name = "bad name", description = "d", body = "b"},
		{session = s})
	assert(not ok and not s.skill_draft)
	local res = llm.tools.draft_skill.func(NAME, {name = "spec_drafted", description = "drafted",
		keywords = "draftword", body = "draft body"}, {session = s})
	assert(res:find("Skill draft", 1, true) and s.skill_draft.name == "spec_drafted")
	assert(not llm.get_skill(NAME, "spec_drafted"), "nothing saved yet")
	local pdata = session.get_pdata(NAME)
	pdata.current = table.indexof(pdata.sessions, s)
	local fs = click({})
	assert(fs:find("skill_draft;Skill draft", 1, true), fs)
	fs = click({skill_draft = "Skill draft"})
	assert(fs:find("draft body", 1, true) and fs:find("Discard draft", 1, true), fs)
	fs = click({edit_save = "Save"})
	assert(fs:find("Saved your skill 'spec_drafted'", 1, true), fs)
	assert(llm.get_skill(NAME, "spec_drafted").body == "draft body" and not s.skill_draft)
	llm.delete_personal_skill(NAME, "spec_drafted")
	click({skills_back = "Back to chat"})
	callback()
end)

mtt.register("skills: Markdown round trip, import in the editor and export to the world folder",
		function(callback)
	setup()
	clear_personal()
	local skill = assert(llm.save_personal_skill(NAME, {name = "spec_md", description = "md skill",
		keywords = "a, b", requires = "default", body = "## Plan\n- x", script = "-- doc\nfunction spec_md_fn(p) end"}))
	local md = llm.skill_markdown(skill)
	local def = llm.parse_skill_markdown(md)
	assert(def.name == "spec_md" and def.description == "md skill" and def.keywords == "a, b"
		and def.requires == "default" and def.body:trim() == "## Plan\n- x"
		and def.script == "-- doc\nfunction spec_md_fn(p) end", md)
	llm.delete_personal_skill(NAME, "spec_md")
	-- import: a file pasted into the instructions fills in every field
	core.set_player_privs(NAME, {llm = true})
	click({skills = "Skills"})
	click({skills_new = "New skill"})
	local fs = click({edit_import = "Read file", edit_name = "", edit_description = "", edit_keywords = "",
		edit_requires = "", edit_body = md, edit_script = ""})
	assert(fs:find("edit_name;Name;spec_md]", 1, true) and fs:find("Read the skill file", 1, true), fs)
	assert(not fs:find("edit_export", 1, true), "export needs the server privilege")
	assert(not llm.export_skill(NAME, {name = "spec_md", description = "d", body = "b"}))
	-- export
	core.set_player_privs(NAME, {llm = true, server = true})
	fs = click({edit_export = "To world folder"})
	local path = core.get_worldpath() .. "/llm_skills/spec_md.md"
	assert(fs:find("Written to", 1, true), fs)
	local f = assert(io.open(path, "r"))
	local written = f:read("*a")
	f:close()
	os.remove(path)
	assert(llm.parse_skill_markdown(written).script == def.script, written)
	click({edit_cancel = "Cancel"})
	click({skills_back = "Back to chat"})
	core.set_player_privs(NAME, {llm = true})
	callback()
end)
