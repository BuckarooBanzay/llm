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
-- }
function llm.register_skill(name, def)
	assert(type(name) == "string" and name:match("^[%w_%-]+$"), "invalid skill name '" .. tostring(name) .. "'")
	assert(type(def.description) == "string" and def.description ~= "", "skill " .. name .. " needs a description")
	assert(type(def.body) == "string" and def.body:trim() ~= "", "skill " .. name .. " needs a body")
	local skill = {
		name = name,
		description = def.description:gsub("%s+", " "):trim(),
		body = def.body:trim(),
		keywords = list_field(def.keywords),
		requires = list_field(def.requires),
		privs = type(def.privs) == "string" and core.string_to_privs(def.privs) or def.privs,
	}
	-- keyword patterns: whole words, case-insensitive, optional plural ending, spaces match any whitespace
	skill.patterns = {}
	for _, kw in ipairs(skill.keywords) do
		local pat = kw:lower():gsub("%p", "%%%0"):gsub("%s+", "%%s+")
		skill.patterns[#skill.patterns + 1] = "%f[%w]" .. pat .. "e?s?%f[^%w]"
	end
	if not llm.skills[name] then
		order[#order + 1] = name
	end
	llm.skills[name] = skill
end

-- skill available to the player: its mods are installed and the player has its privs
function llm.skill_available(playername, name)
	local skill = llm.skills[name]
	if not skill then return false end
	for _, mod in ipairs(skill.requires) do
		if not core.get_modpath(mod) then return false end
	end
	return not skill.privs or core.check_player_privs(playername, skill.privs)
end

-- available skills in registration order
function llm.list_skills(playername)
	local res = {}
	for _, name in ipairs(order) do
		if llm.skill_available(playername, name) then
			res[#res + 1] = llm.skills[name]
		end
	end
	return res
end

-- names of the available skills whose keywords occur in text
function llm.match_skills(playername, text)
	local lower = " " .. (text or ""):lower() .. " "
	local res = {}
	for _, skill in ipairs(llm.list_skills(playername)) do
		for _, pat in ipairs(skill.patterns) do
			if lower:find(pat) then
				res[#res + 1] = skill.name
				break
			end
		end
	end
	return res
end

-- the text the model gets for a skill
function llm.skill_text(name)
	local skill = llm.skills[name]
	return skill and ("# Skill: " .. name .. "\n" .. skill.body)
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
local function load_file(path, filename)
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

	local name = fields.name or filename:gsub("%.md$", "")
	local ok, err = pcall(llm.register_skill, name, {
		description = fields.description,
		body = body,
		keywords = fields.keywords,
		requires = fields.requires,
		privs = fields.privs,
	})
	if not ok then
		core.log("warning", "[llm] skipping skill file " .. path .. ": " .. tostring(err))
	end
end

local function load_dir(dir)
	local files = core.get_dir_list(dir, false) or {}
	table.sort(files)
	for _, filename in ipairs(files) do
		if filename:match("%.md$") then
			load_file(dir .. "/" .. filename, filename)
		end
	end
end

-- built-in skills, then the world's (which replace built-in skills of the same name)
load_dir(core.get_modpath("llm") .. "/skills")
load_dir(core.get_worldpath() .. "/llm_skills")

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
		if not llm.skill_available(playername, name) then
			local names = {}
			for _, skill in ipairs(llm.list_skills(playername)) do
				names[#names + 1] = skill.name
			end
			util.fail("unknown skill '%s' (available: %s)", name,
				#names > 0 and table.concat(names, ", ") or "none")
		end
		local s = ctx and ctx.session
		if s then
			s.skills = s.skills or {}
			if s.skills[name] then
				return "skill '" .. name .. "' is already loaded in this chat: follow its instructions above"
			end
			s.skills[name] = true
		end
		return llm.skill_text(name)
	end,
})
