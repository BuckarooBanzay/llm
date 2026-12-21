-- update_plan: the model keeps a checklist of its steps in the chat session (s.plan). The chat window shows it
-- above the history; when history trimming drops the last update_plan result, the plan goes into the system prompt
-- (see request_messages in session.lua).
local util = llm.util

local MAX_ITEMS = 30
local MAX_TITLE = 50
local STATUSES = {todo = true, doing = true, done = true, failed = true}
local MARKS = {todo = "[ ]", doing = "[>]", done = "[x]", failed = "[!]"}

local plan = {}
llm.plan = plan

plan.MARKS = MARKS

-- the plan as text, one line per item
function plan.text(items)
	local L = {}
	for _, it in ipairs(items or {}) do
		local line = ("%s %s: %s"):format(MARKS[it.status] or "[ ]", it.id, it.title)
		if it.area then
			line = line .. " (" .. util.area_string(it.area) .. ")"
		end
		L[#L + 1] = line
	end
	return table.concat(L, "\n")
end

local function parse_item(v, i)
	if type(v) ~= "table" then util.fail("items[%d] must be an object", i) end
	local id = v.id
	if type(id) == "number" then id = tostring(math.floor(id)) end
	if type(id) ~= "string" or id:trim() == "" then id = tostring(i) end
	local title = type(v.title) == "string" and v.title:gsub("%s+", " "):trim() or ""
	if title == "" then util.fail("items[%d].title is empty", i) end
	local status = type(v.status) == "string" and v.status:trim():lower() or "todo"
	if not STATUSES[status] then
		util.fail("items[%d].status must be todo, doing, done or failed", i)
	end
	if #title > MAX_TITLE then
		-- cut at a word boundary, never inside a UTF-8 character
		title = title:sub(1, MAX_TITLE + 1):match("^(.*)%s") or title:sub(1, MAX_TITLE):gsub("[\192-\255][\128-\191]*$", "")
	end
	local item = {id = id:trim():sub(1, 20), title = title, status = status}
	if type(v.area) == "table" and v.area.pos1 and v.area.pos2 then
		local minp, maxp = vector.sort(util.pos(v.area.pos1, "area.pos1"), util.pos(v.area.pos2, "area.pos2"))
		item.area = {minp = minp, maxp = maxp}
	end
	return item
end

llm.register_tool("update_plan", {
	description = "Write down or update your plan for a larger job as a checklist the player sees. Send the "
		.. "whole list each time (it replaces the previous one) and update item statuses as you go. Use it for "
		.. "jobs with several parts (e.g. a house: foundation, walls, roof, interior), not for small tasks. "
		.. "Keep titles short labels (2-6 words); put details in your reply instead.",
	parameters = {
		type = "object",
		properties = {
			items = {
				type = "array",
				description = "the plan steps in order (at most " .. MAX_ITEMS .. ")",
				items = {
					type = "object",
					properties = {
						id = {type = "string", description = "short id, e.g. 1, 2, roof"},
						title = {type = "string", description = "short label of the step, 2-6 words (max " .. MAX_TITLE
							.. " chars), e.g. 'East wing walls'"},
						status = {type = "string", enum = {"todo", "doing", "done", "failed"}},
						area = {
							type = "object",
							description = "optional box the step builds in",
							properties = {pos1 = llm.schema.pos(), pos2 = llm.schema.pos()},
						},
					},
					required = {"title", "status"},
				},
			},
		},
		required = {"items"},
	},
	func = function(_, args, ctx)
		local s = ctx and ctx.session
		if not s then util.fail("update_plan only works in a chat session") end
		if type(args.items) ~= "table" then util.fail("'items' must be a list") end
		if #args.items > MAX_ITEMS then util.fail("at most %d items", MAX_ITEMS) end
		local items = {}
		for i, v in ipairs(args.items) do
			items[i] = parse_item(v, i)
		end
		s.plan = #items > 0 and items or nil
		if not s.plan then return "plan cleared" end
		return "# Plan\n" .. plan.text(items)
	end,
})
