local s = core.settings

local function num(key, default)
	return tonumber(s:get(key)) or default
end

local SKILL_MODES = {tool = true, hint = true, auto = true}

local SUBTASK_MODES = {off = true, sequential = true, parallel = true}

local function subtasks()
	local mode = (s:get("llm.subtasks") or ""):trim():lower()
	return SUBTASK_MODES[mode] and mode or "sequential"
end

local function skill_mode()
	local mode = (s:get("llm.skill_mode") or ""):trim():lower()
	return SKILL_MODES[mode] and mode or "hint"
end

-- settings are read on each call so changes via /set apply immediately
function llm.config()
	local endpoint = (s:get("llm.endpoint") or "https://api.openai.com/v1"):trim()
	local url = endpoint
	if url ~= "" and not url:find("/chat/completions$") then
		url = url:gsub("/+$", "") .. "/chat/completions"
	end
	return {
		endpoint = endpoint,
		url = url,
		api_key = (s:get("llm.api_key") or ""):trim(),
		model = (s:get("llm.model") or ""):trim(),
		max_tool_iterations = num("llm.max_tool_iterations", 100),
		max_tokens = num("llm.max_tokens", 0),
		temperature = num("llm.temperature", -1),
		reasoning_effort = (s:get("llm.reasoning_effort") or ""):trim():lower(),
		system_prompt = s:get("llm.system_prompt") or "",
		timeout = num("llm.timeout", 300),
		max_volume = num("llm.max_volume", 32768),
		max_history = num("llm.max_history", 100),
		extra_headers = s:get("llm.extra_headers") or "",
		script_timeout = num("llm.script_timeout", 5),
		vision = s:get_bool("llm.vision", false),
		max_images = num("llm.max_images", 2),
		script_max_nodes = num("llm.script_max_nodes", 262144),
		hud = s:get_bool("llm.hud", true),
		hud_waypoints = s:get_bool("llm.hud_waypoints", true),
		notify_sound = (s:get("llm.notify_sound") or ""):trim(),
		skill_mode = skill_mode(),
		subtasks = subtasks(),
		max_subtasks = num("llm.max_subtasks", 8),
		subtask_model = (s:get("llm.subtask_model") or ""):trim(),
		run_summary = s:get_bool("llm.run_summary", true),
	}
end

function llm.config_error()
	local cfg = llm.config()
	if not llm.http then
		return "HTTP API unavailable: add 'llm' to secure.http_mods in minetest.conf and restart"
	elseif cfg.endpoint == "" then
		return "llm.endpoint is not set"
	elseif cfg.model == "" then
		return "llm.model is not set (use /set llm.model <name> or minetest.conf)"
	end
end
