-- Persist chat sessions per player in mod storage
local storage = core.get_mod_storage()

local MAX_STORED_MESSAGES = 400

local function key(playername)
	return "player:" .. playername
end

function llm.storage_load(playername)
	local s = storage:get_string(key(playername))
	if s == "" then return nil end
	local data = core.deserialize(s, true)
	if type(data) ~= "table" or type(data.sessions) ~= "table" then
		core.log("warning", "[llm] could not load sessions of " .. playername)
		return nil
	end
	return data
end

-- only persistent fields are stored (no busy/status flags)
function llm.storage_save(playername, pdata)
	local sessions = {}
	for i, s in ipairs(pdata.sessions) do
		local msgs = s.messages
		if #msgs > MAX_STORED_MESSAGES then
			local start = #msgs - MAX_STORED_MESSAGES + 1
			while msgs[start] and msgs[start].role ~= "user" do start = start + 1 end
			local trimmed = {}
			for j = start, #msgs do trimmed[#trimmed + 1] = msgs[j] end
			s.messages = trimmed
			msgs = trimmed
		end
		-- images (render_view) are kept in memory only
		local stored = msgs
		for j, m in ipairs(msgs) do
			if m.image then
				if stored == msgs then
					stored = {}
					for k, v in ipairs(msgs) do stored[k] = v end
				end
				local c = {}
				for k, v in pairs(m) do c[k] = v end
				c.image = nil
				stored[j] = c
			end
		end
		sessions[i] = {id = s.id, uid = s.uid, title = s.title, messages = stored, skills = s.skills,
			pending_skills = s.pending_skills, dropped_skills = s.dropped_skills, skills_off = s.skills_off,
			waiting = s.waiting, origin = s.origin, plan = s.plan, parent_uid = s.parent_uid, task = s.task,
			depth = s.depth, subtasks = s.subtasks, skill_draft = s.skill_draft}
	end
	storage:set_string(key(playername), core.serialize({
		sessions = sessions,
		current = pdata.current,
		next_id = pdata.next_id,
		skills_off_default = pdata.skills_off_default,
	}))
end

-- skills written in game (see llm.save_skill), store "player:<name>" or "shared": name -> {description, body,
-- keywords, requires, script, version, updated, author}
function llm.storage_load_skills(store)
	local s = storage:get_string("skills:" .. store)
	if s == "" then return nil end
	local data = core.deserialize(s, true)
	if type(data) ~= "table" then
		core.log("warning", "[llm] could not load the skills " .. store)
		return nil
	end
	return data
end

function llm.storage_save_skills(store, defs)
	storage:set_string("skills:" .. store, next(defs) and core.serialize(defs) or "")
end
