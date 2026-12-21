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
--   available = function(s) return bool end, -- optional, whether the tool is offered in chat session s
--   func = function(playername, args, ctx) return result_table_or_string end, -- error() to fail
--   async = true, -- optional: func(playername, args, ctx, done) calls done(result, failed) later (once);
--                 -- the agent loop waits for it before the next tool call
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

-- whether the player may use a tool in chat session s (s may be nil)
function llm.tool_usable(playername, name, s)
	local def = llm.tools[name]
	return def ~= nil and has_privs(playername, def) and (not def.available or def.available(s or {}))
end

-- OpenAI "tools" array for the given player and chat session
function llm.get_tool_defs(playername, s)
	local defs = {}
	for _, name in ipairs(order) do
		local def = llm.tools[name]
		if llm.tool_usable(playername, name, s) then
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

-- checks the call and decodes its arguments: returns def, args or nil, error
local function prepare(playername, name, arguments, ctx)
	local def = llm.tools[name]
	if not def then
		return nil, "error: unknown tool '" .. tostring(name) .. "'"
	end
	if not has_privs(playername, def) then
		return nil, "error: missing privileges for tool '" .. name .. "'"
	end
	if def.available and not def.available(ctx and ctx.session or {}) then
		return nil, "error: tool '" .. name .. "' is not available in this chat"
	end

	local args = arguments
	if type(args) == "string" then
		if args:trim() == "" then
			args = {}
		else
			args = json.decode(args)
			if type(args) ~= "table" then
				return nil, "error: tool arguments are not a valid JSON object"
			end
		end
	elseif type(args) ~= "table" then
		args = {}
	end
	return def, args
end

-- tool return value -> result string, image
local function result_string(res)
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
	return llm.util.truncate(res, MAX_RESULT), image
end

-- calls func with llm.tool_ctx set: the context of the running tool, for code deeper down (undo.commit
-- records the session's work area)
local function call(playername, name, def, args, ctx, ...)
	local prev_ctx = llm.tool_ctx
	llm.tool_ctx = ctx
	local ok, res = pcall(def.func, playername, args, ctx, ...)
	llm.tool_ctx = prev_ctx
	if not ok then
		core.log("action", "[llm] tool " .. name .. " failed for " .. playername .. ": " .. tostring(res))
		return false, "error: " .. tostring(res)
	end
	return true, res
end

-- run a (synchronous) tool, returns result string, whether it failed and an optional PNG
function llm.run_tool(playername, name, arguments, ctx)
	local def, args = prepare(playername, name, arguments, ctx)
	if not def then return args, true end
	if def.async then
		return "error: tool '" .. name .. "' only runs in the agent loop", true
	end
	local ok, res = call(playername, name, def, args, ctx)
	if not ok then return res, true end
	local text, image = result_string(res)
	return text, false, image
end

-- run any tool; cb(result, failed, image) is called once, right away for synchronous tools
function llm.run_tool_async(playername, name, arguments, ctx, cb)
	local def, args = prepare(playername, name, arguments, ctx)
	if not def then return cb(args, true) end
	if not def.async then
		return cb(llm.run_tool(playername, name, arguments, ctx))
	end
	local called = false
	local function done(res, failed)
		if called then return end
		called = true
		if failed then
			local text = type(res) == "string" and res or select(1, result_string(res))
			if not text:find("^error") then text = "error: " .. text end
			return cb(text, true)
		end
		local text, image = result_string(res)
		cb(text, false, image)
	end
	local ok, res = call(playername, name, def, args, ctx, done)
	if not ok then done(res, true) end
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
dofile(MP .. "/color.lua")
dofile(MP .. "/footprint.lua")
dofile(MP .. "/write_hooks.lua")
dofile(MP .. "/undo.lua")
dofile(MP .. "/vm.lua")
dofile(MP .. "/query.lua")
dofile(MP .. "/build.lua")
dofile(MP .. "/place.lua")
dofile(MP .. "/configure.lua")
dofile(MP .. "/shapes.lua")
dofile(MP .. "/script.lua")
dofile(MP .. "/render.lua")
dofile(MP .. "/palette.lua")
dofile(MP .. "/lua.lua")
dofile(MP .. "/ask.lua")
dofile(MP .. "/plan.lua")
dofile(MP .. "/schematic.lua")
dofile(MP .. "/plants.lua")
