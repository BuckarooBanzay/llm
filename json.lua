-- Minimal JSON encoder (core.write_json cannot distinguish empty objects from empty arrays).
-- Decoding uses core.parse_json.
local json = {}
llm.json = json

-- sentinels
json.null = setmetatable({}, {__tostring = function() return "null" end})
json.empty_object = setmetatable({}, {__newindex = function() error("json.empty_object is read-only") end})

local escapes = {
	['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
	["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function escape_string(s)
	return '"' .. s:gsub('[%c"\\]', function(c)
		return escapes[c] or string.format("\\u%04x", c:byte())
	end) .. '"'
end

local function is_array(t)
	local n = 0
	for k in pairs(t) do
		if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then
			return false
		end
		n = n + 1
	end
	for i = 1, n do
		if t[i] == nil then
			return false
		end
	end
	return true
end

local encode

local function encode_table(t, out)
	if t == json.null then
		out[#out + 1] = "null"
		return
	elseif t == json.empty_object then
		out[#out + 1] = "{}"
		return
	end
	if is_array(t) then
		out[#out + 1] = "["
		for i, v in ipairs(t) do
			if i > 1 then out[#out + 1] = "," end
			encode(v, out)
		end
		out[#out + 1] = "]"
	else
		local keys = {}
		for k in pairs(t) do
			keys[#keys + 1] = tostring(k)
		end
		table.sort(keys)
		out[#out + 1] = "{"
		for i, k in ipairs(keys) do
			if i > 1 then out[#out + 1] = "," end
			out[#out + 1] = escape_string(k)
			out[#out + 1] = ":"
			local v = t[k]
			if v == nil then v = t[tonumber(k)] end
			encode(v, out)
		end
		out[#out + 1] = "}"
	end
end

encode = function(v, out)
	local tv = type(v)
	if tv == "nil" then
		out[#out + 1] = "null"
	elseif tv == "boolean" then
		out[#out + 1] = tostring(v)
	elseif tv == "number" then
		if v ~= v or v == math.huge or v == -math.huge then
			out[#out + 1] = "null"
		elseif v % 1 == 0 and math.abs(v) < 2^53 then
			out[#out + 1] = string.format("%d", v)
		else
			out[#out + 1] = string.format("%.14g", v)
		end
	elseif tv == "string" then
		out[#out + 1] = escape_string(v)
	elseif tv == "table" then
		encode_table(v, out)
	else
		out[#out + 1] = escape_string(tostring(v))
	end
end

function json.encode(v)
	local out = {}
	encode(v, out)
	return table.concat(out)
end

function json.decode(s)
	if type(s) ~= "string" or s == "" then
		return nil
	end
	local ok, res = pcall(core.parse_json, s)
	if ok then
		return res
	end
end
