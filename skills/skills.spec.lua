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
	assert(llm.storage_load_skills(NAME).spec_renamed.body == "y")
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

-- sends fields to the chat window as if the player clicked; returns the formspec shown next
local function click(fields)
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
	assert(fs:find("New skill (only you see it)", 1, true), fs)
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
	assert(fs:find("Really delete?", 1, true) and llm.is_personal_skill(NAME, "spec_alpha"))
	fs = click({edit_delete = "Really delete?"})
	assert(fs:find("The original is used again", 1, true) and not llm.is_personal_skill(NAME, "spec_alpha"), fs)
	fs = click({skills_back = "Back to chat"})
	assert(fs:find("Skills", 1, true) and not fs:find("Skills of", 1, true))
	clear_personal()
	callback()
end)
