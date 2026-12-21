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
