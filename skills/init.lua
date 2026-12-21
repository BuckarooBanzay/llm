-- Skills: task-specific building guides. Only their names and descriptions are in the (cached) system
-- prompt; the body reaches the model through load_skill, a [context: ...] hint or is attached to the
-- user message (llm.skill_mode).
local util = llm.util

llm.skills = {}
local order = {}

local function list_field(v)
	if type(v) == "string" then
		local res = {}
		for _, part in ipairs(v:split(",")) do
			part = part:trim()
			if part ~= "" then res[#res + 1] = part end
		end
		return res
	end
	return type(v) == "table" and v or {}
end

-- Register a skill.
-- def = {
--   description = "one line: what tasks it covers", -- listed in the system prompt
--   body = "markdown instructions",                  -- returned by load_skill (keep it below ~6000 bytes)
--   keywords = {"house", "cottage"},                 -- optional, for hint/auto selection (or comma separated)
--   requires = {"stairs"},                           -- optional, mods that must be installed
--   privs = {server = true},                         -- optional, privs the player needs
--   script = "function helper(...) ... end",         -- optional Lua run in build_script (same sandbox) before
--                                                    -- the model's code while the skill is loaded; the "--"
--                                                    -- comment lines above each global function are listed
--                                                    -- with the skill text
-- }
-- global functions of a helper script with the comment lines directly above them
local function parse_helpers(script)
	local helpers, comment = {}, {}
	for line in (script .. "\n"):gmatch("(.-)\n") do
		local c = line:match("^%-%-%s?(.*)$")
		if c and not line:find("^%-%-%[") then
			comment[#comment + 1] = c:trim()
		else
			local fname, params = line:match("^function%s+([%w_]+)%s*%(([^)]*)%)")
			if fname then
				helpers[#helpers + 1] = {
					sig = fname .. "(" .. params:gsub("%s+", "") .. ")",
					doc = table.concat(comment, " "):trim(),
				}
			end
			comment = {}
		end
	end
	return helpers
end

-- a skill table from a definition (see register_skill); raises an error when the definition is invalid
local function compile(name, def)
	assert(type(name) == "string" and name:match("^[%w_%-]+$"), "invalid skill name '" .. tostring(name) .. "'")
	assert(type(def.description) == "string" and def.description:trim() ~= "",
		"skill " .. name .. " needs a description")
	assert(type(def.body) == "string" and def.body:trim() ~= "", "skill " .. name .. " needs a body")
	local skill = {
		name = name,
		description = def.description:gsub("%s+", " "):trim(),
		body = def.body:trim(),
		keywords = list_field(def.keywords),
		requires = list_field(def.requires),
		privs = type(def.privs) == "string" and core.string_to_privs(def.privs) or def.privs,
	}
	if def.script ~= nil and tostring(def.script):trim() ~= "" then
		assert(type(def.script) == "string", "skill " .. name .. ": script must be a string")
		local fn, err = loadstring(def.script, "=skill " .. name)
		assert(fn, "skill " .. name .. ": " .. tostring(err))
		skill.script = def.script
		skill.helpers = parse_helpers(def.script)
	end
	-- keyword patterns: whole words, case-insensitive, optional plural ending, spaces match any whitespace
	skill.patterns = {}
	for _, kw in ipairs(skill.keywords) do
		local pat = kw:lower():gsub("%p", "%%%0"):gsub("%s+", "%%s+")
		skill.patterns[#skill.patterns + 1] = "%f[%w]" .. pat .. "e?s?%f[^%w]"
	end
	return skill
end

-- def.source: where it comes from, shown to players ("built-in", "world"; default "mod")
function llm.register_skill(name, def)
	local skill = compile(name, def)
	skill.source = def.source or "mod"
	-- revision: what a chat records when it loads the skill, to notice later changes (personal skills: "mine:<n>")
	skill.rev = "global"
	if not llm.skills[name] then
		order[#order + 1] = name
	end
	llm.skills[name] = skill
end

-- Personal skills: written by a player in game, seen only by that player. One with the name of a global skill
-- replaces it for that player.
local MAX_PERSONAL = 30
local MAX_SKILL_BYTES = 6000 -- body + script
local MAX_DESCRIPTION = 300
local personal = {} -- playername -> {defs = {name -> stored def}, skills = {name -> skill}}

local function compile_personal(name, def)
	local skill = compile(name, def)
	skill.source = "mine"
	skill.version = def.version or 1
	skill.updated = def.updated
	skill.rev = "mine:" .. skill.version
	return skill
end

local function personal_of(playername)
	local p = personal[playername]
	if p then return p end
	p = {defs = llm.storage_load_skills(playername) or {}, skills = {}}
	for name, def in pairs(p.defs) do
		local ok, skill = pcall(compile_personal, name, def)
		if ok then
			p.skills[name] = skill
		else
			core.log("warning", "[llm] skipping personal skill " .. name .. " of " .. playername .. ": "
				.. tostring(skill))
		end
	end
	personal[playername] = p
	return p
end

-- the skill a player gets for a name: their own, else the global one
function llm.get_skill(playername, name)
	if playername then
		local skill = personal_of(playername).skills[name]
		if skill then return skill end
	end
	return llm.skills[name]
end

-- the editable fields of a skill (the player's own or a global one), for the editor: {name, description,
-- keywords, requires, body, script} with keywords and requires as comma separated text; nil if unknown
function llm.skill_fields(playername, name)
	local skill = llm.get_skill(playername, name)
	if not skill then return nil end
	return {
		name = skill.name,
		description = skill.description,
		keywords = table.concat(skill.keywords, ", "),
		requires = table.concat(skill.requires, ", "),
		body = skill.body,
		script = skill.script or "",
	}
end

-- checks editor fields and builds the skill they describe; returns skill or nil, error message
local function check_fields(fields)
	local name = (fields.name or ""):trim()
	if not name:match("^[%w_%-]+$") or #name > 40 then
		return nil, "The name may only use letters, digits, _ and - (at most 40 characters)."
	end
	local description = (fields.description or ""):gsub("%s+", " "):trim()
	if description == "" then return nil, "The description is empty." end
	if #description > MAX_DESCRIPTION then
		return nil, "The description is longer than " .. MAX_DESCRIPTION .. " characters."
	end
	if (fields.body or ""):trim() == "" then return nil, "The skill text is empty." end
	local size = #(fields.body or "") + #(fields.script or "")
	if size > MAX_SKILL_BYTES then
		return nil, ("Text and helper script are %d bytes, at most %d are allowed."):format(size, MAX_SKILL_BYTES)
	end
	local def = {
		description = description,
		body = fields.body,
		keywords = fields.keywords or "",
		requires = fields.requires or "",
		script = (fields.script or ""):trim() ~= "" and fields.script or nil,
	}
	local ok, skill = pcall(compile_personal, name, def)
	if not ok then
		return nil, tostring(skill)
	end
	return skill, nil, def
end

-- the text the model would get for editor fields; nil, error message if they are invalid
function llm.preview_skill(fields)
	local skill, err = check_fields(fields)
	if not skill then return nil, err end
	return llm.skill_text(skill)
end

-- saves editor fields as a personal skill. old_name: the personal skill being edited (renamed when the name
-- differs). Returns the saved skill, or nil and an error message.
function llm.save_personal_skill(playername, fields, old_name)
	local skill, err, def = check_fields(fields)
	if not skill then return nil, err end
	local name = skill.name
	local p = personal_of(playername)
	if name ~= old_name and p.defs[name] then
		return nil, "You already have a skill named '" .. name .. "'."
	end
	local count = 0
	for _ in pairs(p.defs) do count = count + 1 end
	if not p.defs[name] and not (old_name and p.defs[old_name]) and count >= MAX_PERSONAL then
		return nil, "You have " .. MAX_PERSONAL .. " skills already: delete one first."
	end
	local prev = p.defs[name] or (old_name and p.defs[old_name])
	def.version = (prev and prev.version or 0) + 1
	def.updated = os.time()
	if old_name and old_name ~= name then
		p.defs[old_name] = nil
		p.skills[old_name] = nil
	end
	p.defs[name] = def
	skill = compile_personal(name, def)
	p.skills[name] = skill
	llm.storage_save_skills(playername, p.defs)
	return skill
end

-- deletes a personal skill (a global skill of the same name is used again); returns true or false, message
function llm.delete_personal_skill(playername, name)
	local p = personal_of(playername)
	if not p.defs[name] then
		return false, "You have no skill named '" .. name .. "'."
	end
	p.defs[name] = nil
	p.skills[name] = nil
	llm.storage_save_skills(playername, p.defs)
	return true
end

-- whether a player has a personal skill of that name
function llm.is_personal_skill(playername, name)
	return personal_of(playername).defs[name] ~= nil
end

-- whether the player turned a skill off in a chat session
function llm.skill_off(s, name)
	return s ~= nil and s.skills_off ~= nil and s.skills_off[name] == true
end

-- skill available to the player: its mods are installed and the player has its privs. With a chat session s,
-- also not turned off there.
function llm.skill_available(playername, name, s)
	local skill = llm.get_skill(playername, name)
	if not skill or llm.skill_off(s, name) then return false end
	for _, mod in ipairs(skill.requires) do
		if not core.get_modpath(mod) then return false end
	end
	return not skill.privs or core.check_player_privs(playername, skill.privs)
end

-- available skills: the global ones in registration order (the player's own in place of global ones of the
-- same name), then the player's other skills by name. With s: without the ones turned off in that chat.
function llm.list_skills(playername, s)
	local res = {}
	for _, name in ipairs(order) do
		if llm.skill_available(playername, name, s) then
			res[#res + 1] = llm.get_skill(playername, name)
		end
	end
	local own = {}
	for name in pairs(playername and personal_of(playername).skills or {}) do
		if not llm.skills[name] and llm.skill_available(playername, name, s) then own[#own + 1] = name end
	end
	table.sort(own)
	for _, name in ipairs(own) do
		res[#res + 1] = llm.get_skill(playername, name)
	end
	return res
end

-- names of the available skills whose keywords occur in text (with s: not turned off in that chat)
function llm.match_skills(playername, text, s)
	local lower = " " .. (text or ""):lower() .. " "
	local res = {}
	for _, skill in ipairs(llm.list_skills(playername, s)) do
		for _, pat in ipairs(skill.patterns) do
			if lower:find(pat) then
				res[#res + 1] = skill.name
				break
			end
		end
	end
	return res
end

-- the text the model gets for a skill: skill_text(name, playername) (the player's own skill of that name if
-- there is one) or skill_text(skill)
function llm.skill_text(name, playername)
	local skill = type(name) == "table" and name or llm.get_skill(playername, name)
	if not skill then return nil end
	local text = "# Skill: " .. skill.name .. "\n" .. skill.body
	if skill.helpers and #skill.helpers > 0 then
		local L = {"", "## build_script functions (available in every build_script while this skill is loaded; "
			.. "relative coordinates, like set/fill)"}
		for _, h in ipairs(skill.helpers) do
			L[#L + 1] = "- " .. h.sig .. (h.doc ~= "" and (": " .. h.doc) or "")
		end
		text = text .. "\n" .. table.concat(L, "\n")
	end
	return text
end

-- helper scripts of the skills loaded in a chat session: list of {name =, script =}, sorted by name
function llm.skill_scripts(playername, s)
	local res = {}
	for name in pairs(s and s.skills or {}) do
		local skill = llm.get_skill(playername, name)
		if skill and skill.script and llm.skill_available(playername, name, s) then
			res[#res + 1] = {name = name, script = skill.script}
		end
	end
	table.sort(res, function(a, b) return a.name < b.name end)
	return res
end

-- Markdown skill files:
-- ---
-- name: house                 (default: file name without .md)
-- description: ...
-- keywords: house, cottage
-- requires: stairs
-- privs: server
-- ---
-- body
-- ```lua helpers
-- (optional helper script, see register_skill; removed from the body)
-- ```
local function load_file(path, filename, source)
	local f = io.open(path, "r")
	if not f then return end
	local text = f:read("*a"):gsub("\r\n", "\n")
	f:close()

	local fields = {}
	local head, body = text:match("^%-%-%-\n(.-)\n%-%-%-\n?(.*)$")
	if head then
		for _, line in ipairs(head:split("\n")) do
			local k, v = line:match("^%s*([%w_]+)%s*:%s*(.-)%s*$")
			if k then fields[k:lower()] = v end
		end
	else
		body = text
	end
	local script
	body = body:gsub("\n?```lua helpers\n(.-)\n```[ \t]*", function(code)
		script = (script and (script .. "\n") or "") .. code
		return ""
	end)

	local name = fields.name or filename:gsub("%.md$", "")
	local ok, err = pcall(llm.register_skill, name, {
		description = fields.description,
		body = body,
		keywords = fields.keywords,
		requires = fields.requires,
		privs = fields.privs,
		script = script,
		source = source,
	})
	if not ok then
		core.log("warning", "[llm] skipping skill file " .. path .. ": " .. tostring(err))
	end
end

local function load_dir(dir, source)
	local files = core.get_dir_list(dir, false) or {}
	table.sort(files)
	for _, filename in ipairs(files) do
		if filename:match("%.md$") then
			load_file(dir .. "/" .. filename, filename, source)
		end
	end
end

-- built-in skills, then the world's (which replace built-in skills of the same name)
load_dir(core.get_modpath("llm") .. "/skills", "built-in")
load_dir(core.get_worldpath() .. "/llm_skills", "world")

llm.register_tool("load_skill", {
	description = "Load a skill: building instructions for one kind of task, listed under '# Skills' in the "
		.. "system prompt. Load the matching skills before you start building and follow them. A skill stays "
		.. "loaded for the whole chat.",
	parameters = {
		type = "object",
		properties = {
			name = {type = "string", description = "skill name from the '# Skills' list"},
		},
		required = {"name"},
	},
	func = function(playername, args, ctx)
		local name = type(args.name) == "string" and args.name:trim() or ""
		local s = ctx and ctx.session
		if llm.skill_off(s, name) and llm.skill_available(playername, name) then
			util.fail("the player turned skill '%s' off in this chat: do without it", name)
		end
		if not llm.skill_available(playername, name, s) then
			local names = {}
			for _, skill in ipairs(llm.list_skills(playername, s)) do
				names[#names + 1] = skill.name
			end
			util.fail("unknown skill '%s' (available: %s)", name,
				#names > 0 and table.concat(names, ", ") or "none")
		end
		local skill = llm.get_skill(playername, name)
		local updated = false
		if s then
			s.skills = s.skills or {}
			local rev = s.skills[name]
			-- loaded before: only a version the player changed since then is sent again
			if rev == true or rev == skill.rev then
				return "skill '" .. name .. "' is already loaded in this chat: follow its instructions above"
			end
			updated = rev ~= nil
			-- loaded by the player for the next message: deliver it now instead
			local i = s.pending_skills and table.indexof(s.pending_skills, name) or -1
			if i > 0 then
				table.remove(s.pending_skills, i)
				if #s.pending_skills == 0 then s.pending_skills = nil end
			end
			s.skills[name] = skill.rev
		end
		local text = llm.skill_text(skill)
		if updated then
			-- the next message would attach it again otherwise
			return text .. "\n\n(The player changed this skill since you loaded it: follow this version.)"
		end
		return text
	end,
})
