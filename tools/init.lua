local json = llm.json
local MP = core.get_modpath("llm") .. "/tools"

llm.tools = {}
local order = {}

local MAX_RESULT = 8000

-- Register a tool callable by the model.
-- def = {
--   description = "...",
--   parameters = { JSON schema object, properties = {...}, required = {...} },
--   privs = { server = true }, -- optional, required privs (tool hidden otherwise)
--   func = function(playername, args, ctx) return result_table_or_string end, -- error() to fail
-- }
-- ctx = {session = <chat session>} when called by the agent loop (may be nil)
function llm.register_tool(name, def)
	assert(type(def.func) == "function", "tool " .. name .. " needs a func")
	def.name = name
	if not llm.tools[name] then
		order[#order + 1] = name
	end
	llm.tools[name] = def
end

local function has_privs(playername, def)
	return not def.privs or core.check_player_privs(playername, def.privs)
end

-- OpenAI "tools" array for the given player
function llm.get_tool_defs(playername)
	local defs = {}
	for _, name in ipairs(order) do
		local def = llm.tools[name]
		if has_privs(playername, def) then
			local params = def.parameters or {type = "object"}
			params.type = params.type or "object"
			if not params.properties or next(params.properties) == nil then
				params.properties = json.empty_object
			end
			if params.required and #params.required == 0 then
				params.required = nil
			end
			defs[#defs + 1] = {
				type = "function",
				["function"] = {
					name = name,
					description = def.description or "",
					parameters = params,
				},
			}
		end
	end
	return defs
end

-- run a tool, returns result string and whether it failed
function llm.run_tool(playername, name, arguments, ctx)
	local def = llm.tools[name]
	if not def then
		return "error: unknown tool '" .. tostring(name) .. "'", true
	end
	if not has_privs(playername, def) then
		return "error: missing privileges for tool '" .. name .. "'", true
	end

	local args = arguments
	if type(args) == "string" then
		if args:trim() == "" then
			args = {}
		else
			args = json.decode(args)
			if type(args) ~= "table" then
				return "error: tool arguments are not a valid JSON object", true
			end
		end
	elseif type(args) ~= "table" then
		args = {}
	end

	-- the context of the running tool, for code deeper down (undo.commit records the session's work area)
	local prev_ctx = llm.tool_ctx
	llm.tool_ctx = ctx
	local ok, res = pcall(def.func, playername, args, ctx)
	llm.tool_ctx = prev_ctx
	if not ok then
		core.log("action", "[llm] tool " .. name .. " failed for " .. playername .. ": " .. tostring(res))
		return "error: " .. tostring(res), true
	end
	-- a PNG for the model travels separately from the text result
	local image
	if type(res) == "table" and type(res._image) == "string" then
		image = res._image
		res._image = nil
	end
	if res == nil then
		res = "ok"
	elseif type(res) ~= "string" then
		res = json.encode(res)
	end
	return llm.util.truncate(res, MAX_RESULT), false, image
end

-- shared JSON schema snippets
llm.schema = {
	pos = function(desc)
		return {
			type = "object",
			description = desc,
			properties = {x = {type = "integer"}, y = {type = "integer"}, z = {type = "integer"}},
			required = {"x", "y", "z"},
		}
	end,
	node = function(desc)
		return {type = "string", description = desc or "node name, e.g. default:stone"}
	end,
}

dofile(MP .. "/rotation.lua")
dofile(MP .. "/footprint.lua")
dofile(MP .. "/undo.lua")
dofile(MP .. "/vm.lua")
dofile(MP .. "/query.lua")
dofile(MP .. "/build.lua")
dofile(MP .. "/place.lua")
dofile(MP .. "/shapes.lua")
dofile(MP .. "/script.lua")
dofile(MP .. "/render.lua")
dofile(MP .. "/palette.lua")
dofile(MP .. "/lua.lua")
dofile(MP .. "/ask.lua")
