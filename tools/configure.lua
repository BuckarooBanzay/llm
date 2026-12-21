-- configure_device: set up a node the way a player does in its formspec. Buttons, text fields, checkboxes
-- and dropdowns go to the node's own on_receive_fields, configuration slots (sorting tube rows, filter
-- lists, autocrafter recipes) to its own allow_metadata_inventory_put/take with the player as sender, so the
-- mod's permission checks apply. Only slots the node fills itself (returning 0, like pipeworks' "virtual"
-- item lists) can be set: slots that would take real items from the player are refused.
local util = llm.util
local S = llm.schema

local MAX_SLOTS = 64
local MAX_FIELDS = 32

-- formspec elements: list of {type =, args = {...}} (args split at unescaped ';', escapes kept out)
local function parse_formspec(fs)
	local elements = {}
	local i, n = 1, #fs
	while i <= n do
		local s, e, typ = fs:find("([%w_]+)%[", i)
		if not s then break end
		local args, cur = {}, {}
		local j = e + 1
		while j <= n do
			local c = fs:sub(j, j)
			if c == "\\" then
				cur[#cur + 1] = fs:sub(j + 1, j + 1)
				j = j + 2
			elseif c == ";" then
				args[#args + 1] = table.concat(cur)
				cur = {}
				j = j + 1
			elseif c == "]" then
				break
			else
				cur[#cur + 1] = c
				j = j + 1
			end
		end
		args[#args + 1] = table.concat(cur)
		elements[#elements + 1] = {type = typ, args = args}
		i = j + 1
	end
	return elements
end

local function text(s)
	s = core.get_translated_string("en", s or "")
	return core.strip_colors(s):gsub("%s+", " "):trim()
end

-- ${key} defaults of fields read the node's metadata
local function default(meta, s)
	return (s or ""):gsub("%${([%w_]+)}", function(k) return meta:get_string(k) end)
end

-- the controls of the node's formspec: fields (name -> current value), buttons, checkboxes, dropdowns, lists
local function controls(pos, meta)
	local fs = meta:get_string("formspec")
	if fs == "" then return nil end
	local c = {fields = {}, buttons = {}, checkboxes = {}, dropdowns = {}, lists = {}}
	for _, el in ipairs(parse_formspec(fs)) do
		local a, t = el.args, el.type
		if t == "field" or t == "pwdfield" or t == "textarea" then
			-- field[X,Y;W,H;name;label;default] or field[name;label;default]
			local off = #a >= 4 and 2 or 0
			local name = a[1 + off]
			if name and name ~= "" then
				c.fields[#c.fields + 1] = {name = name, label = text(a[2 + off]), value = default(meta, a[3 + off])}
			end
		elseif t == "button" or t == "button_exit" then
			c.buttons[#c.buttons + 1] = {name = a[3], label = text(a[4])}
		elseif t == "image_button" or t == "image_button_exit" or t == "item_image_button" then
			c.buttons[#c.buttons + 1] = {name = a[4], label = text(a[5]), image = a[3]}
		elseif t == "checkbox" then
			c.checkboxes[#c.checkboxes + 1] = {name = a[2], label = text(a[3]), selected = a[4] == "true"}
		elseif t == "dropdown" then
			c.dropdowns[#c.dropdowns + 1] = {name = a[3], options = a[4] and a[4]:split(",") or {},
				selected = tonumber(a[5])}
		elseif t == "list" and (a[1] == "context" or (a[1] or ""):match("^nodemeta:")) then
			c.lists[#c.lists + 1] = a[2]
		end
	end
	return c
end

local function list_items(inv, listname)
	local items, last = {}, 0
	for i, stack in ipairs(inv:get_list(listname) or {}) do
		items[i] = stack:is_empty() and "" or stack:to_string()
		if items[i] ~= "" then last = i end
	end
	for i = #items, last + 1, -1 do items[i] = nil end
	return items
end

-- what the model sees: settings, controls and the content of the formspec's lists
local function describe(pos)
	local node = core.get_node(pos)
	local meta = core.get_meta(pos)
	local res = {pos = util.pos_table(pos), name = node.name}
	local infotext = text(meta:get_string("infotext"))
	if infotext ~= "" then res.infotext = util.truncate(infotext, 200) end
	local settings = {}
	for k, v in pairs(meta:to_table().fields or {}) do
		if k ~= "formspec" and k ~= "infotext" then settings[k] = util.truncate(tostring(v), 200) end
	end
	if next(settings) then res.settings = settings end
	local c = controls(pos, meta)
	if not c then
		res.note = "no formspec in the node's metadata: its controls are unknown (fields can still be sent)"
		return res
	end
	local inv = meta:get_inventory()
	local lists = {}
	for _, l in ipairs(c.lists) do
		if inv:get_size(l) > 0 then
			lists[l] = {size = inv:get_size(l), items = list_items(inv, l)}
		end
	end
	for k, v in pairs({fields = c.fields, buttons = c.buttons, checkboxes = c.checkboxes, dropdowns = c.dropdowns}) do
		if #v > 0 then res[k] = v end
	end
	if next(lists) then res.lists = lists end
	return res
end

local function item_stack(v, where)
	if v == nil or v == "" or v == false then return ItemStack("") end
	if type(v) ~= "string" then util.fail("%s must be an item string", where) end
	local stack = ItemStack(v)
	local name = stack:get_name()
	if not core.registered_items[name] then
		util.fail("%s: unknown item '%s' (use search_items)", where, name)
	end
	return stack
end

-- set one configuration slot through the node's callbacks; returns an error text or nil
local function set_slot(pos, def, inv, player, listname, i, want)
	local cur = inv:get_stack(listname, i)
	if cur:to_string() == want:to_string() then return end
	if not cur:is_empty() then
		local take = def.allow_metadata_inventory_take
		if not take or take(pos, listname, i, cur, player) ~= 0 then
			return ("%s[%d] holds real items: only the player can take them out"):format(listname, i)
		end
		if not inv:get_stack(listname, i):is_empty() then
			return ("%s[%d]: the device did not let you clear it"):format(listname, i)
		end
	end
	if not want:is_empty() then
		local put = def.allow_metadata_inventory_put
		if not put or put(pos, listname, i, want, player) ~= 0 then
			return ("%s[%d] takes real items: only the player can put %s there"):format(listname, i, want:get_name())
		end
		if inv:get_stack(listname, i):get_name() ~= want:get_name() then
			return ("%s[%d]: the device did not accept %s"):format(listname, i, want:get_name())
		end
	end
end

llm.register_tool("configure_device", {
	description = "Configure a device like a player in its menu (sorting tubes, filter injectors, autocrafters, "
		.. "teleport tubes, quarries, ...). Without lists/fields it only describes the device: settings, its "
		.. "menu's text fields (with current values), buttons, checkboxes, dropdowns and item lists. "
		.. "lists = {listname = [item strings]} sets a configuration list slot by slot (\"\" = empty, missing "
		.. "slots are cleared); only lists the device fills itself (sorting rows, filters, recipes) work, never "
		.. "real items. fields = {name = value} submits the menu once: a button is pressed by giving its name "
		.. "(any value), text fields not given keep their current value. Lists are set before fields. Not "
		.. "undoable. Returns the description afterwards.",
	parameters = {
		type = "object",
		properties = {
			pos = S.pos(),
			lists = {
				type = "object",
				description = "listname -> array of item strings (\"default:cobble\", \"default:dirt 5\", \"\")",
				additionalProperties = {type = "array", items = {type = "string"}},
			},
			fields = {
				type = "object",
				description = "formspec field name -> value (buttons: their name, value \"\")",
				additionalProperties = {type = "string"},
			},
		},
		required = {"pos"},
	},
	func = function(playername, args)
		local pos = util.pos(args.pos)
		core.load_area(pos)
		local node = core.get_node(pos)
		local def = core.registered_nodes[node.name]
		if not def or node.name == "air" or node.name == "ignore" then
			util.fail("no device at %s (%s)", core.pos_to_string(pos), node.name)
		end
		local lists = args.lists ~= nil and args.lists ~= "" and args.lists or nil
		local fields = args.fields ~= nil and args.fields ~= "" and args.fields or nil
		if not lists and not fields then
			return describe(pos)
		end

		local meta = core.get_meta(pos)
		if core.is_protected(pos, playername) and meta:get_string("owner") ~= playername then
			util.fail("%s is protected", core.pos_to_string(pos))
		end
		local player = util.get_player(playername)
		local errors = {}

		if lists then
			if type(lists) ~= "table" then util.fail("'lists' must be an object") end
			local inv = meta:get_inventory()
			local count = 0
			for listname, items in pairs(lists) do
				if type(items) ~= "table" then util.fail("lists.%s must be an array", tostring(listname)) end
				local size = inv:get_size(listname)
				if size == 0 then util.fail("%s has no list '%s'", node.name, tostring(listname)) end
				if #items > size then util.fail("lists.%s: the list has only %d slots", listname, size) end
				count = count + size
				if count > MAX_SLOTS then util.fail("too many slots (max %d)", MAX_SLOTS) end
				for i = 1, size do
					local want = item_stack(items[i], ("lists.%s[%d]"):format(listname, i))
					local err = set_slot(pos, def, inv, player, listname, i, want)
					if err then errors[#errors + 1] = err end
				end
			end
		end

		if fields then
			if type(fields) ~= "table" then util.fail("'fields' must be an object") end
			if not def.on_receive_fields then
				util.fail("%s has no menu to submit fields to", node.name)
			end
			-- like a client: every text field is sent with its current value
			local submit, n = {}, 0
			local c = controls(pos, meta)
			for _, f in ipairs(c and c.fields or {}) do
				submit[f.name] = f.value
			end
			local entered
			for k, v in pairs(fields) do
				n = n + 1
				if n > MAX_FIELDS then util.fail("too many fields (max %d)", MAX_FIELDS) end
				submit[tostring(k)] = tostring(v)
				if c and not entered then
					for _, f in ipairs(c.fields) do
						if f.name == k then entered = k end
					end
				end
			end
			-- a changed text field without a button: submitted with Enter in that field
			local pressed = false
			for k in pairs(fields) do
				for _, b in ipairs(c and c.buttons or {}) do
					if b.name == k then pressed = true end
				end
				if tostring(k):match("^fs_helpers_cycling:") then pressed = true end
			end
			if entered and not pressed then submit.key_enter_field = entered end
			local ok, err = pcall(def.on_receive_fields, pos, "", submit, player)
			if not ok then errors[#errors + 1] = "the device's menu failed: " .. tostring(err) end
		end

		local res = describe(pos)
		if #errors > 0 then res.errors = errors end
		return res
	end,
})
