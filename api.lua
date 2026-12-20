local json = llm.json

-- parse "Name: value; Name2: value2", fill in {session}/{player} placeholders.
-- returns list of {name, value}
function llm.parse_headers(spec, ctx)
	ctx = ctx or {}
	local headers = {}
	for _, pair in ipairs((spec or ""):split(";")) do
		local name, value = pair:match("^%s*([^:]-)%s*:%s*(.-)%s*$")
		if name and name ~= "" and name:match("^[%w%-_]+$") then
			value = value:gsub("{(%w+)}", function(key)
				return ctx[key] and tostring(ctx[key]) or ""
			end)
			-- no header injection via placeholder values
			if not value:find("[\r\n]") then
				headers[#headers + 1] = {name, value}
			end
		end
	end
	return headers
end

local function is_opencode(url)
	local host = url:match("^%a+://([^/:]+)")
	host = host and host:lower() or ""
	return host == "opencode.ai" or host:sub(-#".opencode.ai") == ".opencode.ai"
end

-- one line per request in debug.txt: duration, size and token usage (when the provider reports it)
local function log_request(cfg, ctx, res, bytes, seconds)
	ctx = ctx or {}
	local parts = {("%.1fs"):format(seconds), ("%d KB sent"):format(math.ceil(bytes / 1024))}
	if res.timeout then
		parts[#parts + 1] = "timed out"
	elseif not res.code or res.code == 0 then
		parts[#parts + 1] = "connection failed"
	elseif res.code < 200 or res.code >= 300 then
		parts[#parts + 1] = "HTTP " .. res.code
	end
	local ok, data = pcall(json.decode, res.data or "")
	local usage = ok and type(data) == "table" and type(data.usage) == "table" and data.usage
	if usage then
		local num = function(v) return tonumber(v) or 0 end
		local pd = type(usage.prompt_tokens_details) == "table" and usage.prompt_tokens_details or {}
		local cd = type(usage.completion_tokens_details) == "table" and usage.completion_tokens_details or {}
		local out = num(usage.completion_tokens)
		parts[#parts + 1] = ("tokens in %d (cached %d), out %d (reasoning %d)"):format(
			num(usage.prompt_tokens), num(pd.cached_tokens), out, num(cd.reasoning_tokens))
		if seconds > 0 and out > 0 then
			parts[#parts + 1] = ("%.0f tok/s"):format(out / seconds)
		end
	end
	core.log("action", ("[llm] request %s, player %s, session %s, step %s: %s"):format(
		ctx.model or cfg.model, tostring(ctx.player or "?"), tostring(ctx.session or "?"), tostring(ctx.step or "?"),
		table.concat(parts, ", ")))
end

-- POST a chat completion request.
-- ctx = {session = <chat tab id>, player = <playername>} (optional, for header placeholders);
-- ctx.model replaces llm.model
-- cb(message, err): message is choices[1].message of the response
function llm.chat_completion(messages, tools, cb, ctx)
	local cfg_err = llm.config_error()
	if cfg_err then
		return cb(nil, cfg_err)
	end
	local cfg = llm.config()

	local body = {
		model = ctx and ctx.model or cfg.model,
		messages = messages,
	}
	if tools and #tools > 0 then
		body.tools = tools
	end
	if cfg.max_tokens > 0 then
		body.max_tokens = cfg.max_tokens
	end
	if cfg.temperature >= 0 then
		body.temperature = cfg.temperature
	end
	if cfg.reasoning_effort ~= "" then
		body.reasoning_effort = cfg.reasoning_effort
	end

	local headers = {"Content-Type: application/json"}
	if cfg.api_key ~= "" then
		headers[#headers + 1] = "Authorization: Bearer " .. cfg.api_key
	end
	local extra = llm.parse_headers(cfg.extra_headers, ctx)
	local present = {}
	for _, h in ipairs(extra) do
		present[h[1]:lower()] = true
	end
	if is_opencode(cfg.url) and not present["x-opencode-session"] and ctx and ctx.session then
		extra[#extra + 1] = {"x-opencode-session", ctx.session}
	end
	for _, h in ipairs(extra) do
		headers[#headers + 1] = h[1] .. ": " .. h[2]
	end

	local payload = json.encode(body)
	local started = core.get_us_time()
	llm.http.fetch({
		url = cfg.url,
		method = "POST",
		data = payload,
		extra_headers = headers,
		timeout = cfg.timeout,
	}, function(res)
		log_request(cfg, ctx, res, #payload, (core.get_us_time() - started) / 1e6)
		if res.timeout then
			return cb(nil, "request timed out after " .. cfg.timeout .. "s")
		end
		if not res.code or res.code == 0 then
			return cb(nil, "request failed: could not connect to " .. cfg.url)
		end
		local data = json.decode(res.data)
		if res.code < 200 or res.code >= 300 then
			local msg
			if type(data) == "table" and data.error then
				msg = type(data.error) == "table" and (data.error.message or json.encode(data.error))
					or tostring(data.error)
			else
				msg = llm.util.truncate(res.data or "", 500)
			end
			return cb(nil, "HTTP " .. res.code .. ": " .. msg)
		end
		local choice = type(data) == "table" and type(data.choices) == "table" and data.choices[1]
		if type(choice) ~= "table" or type(choice.message) ~= "table" then
			return cb(nil, "unexpected response: " .. llm.util.truncate(res.data or "", 500))
		end
		cb(choice.message)
	end)
end
