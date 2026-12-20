-- ask_user: the agent loop pauses until the player answers; the answer becomes the tool result
-- (see run_tools and session.send in session.lua)

local MAX_OPTIONS = 6
local MAX_OPTION_LEN = 60

llm.register_tool("ask_user", {
	description = "Ask the player a question and wait for the answer, which is returned as the result. Use it only "
		.. "when the answer changes what you build and you cannot find it out yourself, or before huge or destructive "
		.. "changes. Must be the last tool call of a step. Ask one short question and say what you would do by "
		.. "default.",
	parameters = {
		type = "object",
		properties = {
			question = {type = "string", description = "the question, one or two short sentences"},
			options = {
				type = "array",
				items = {type = "string"},
				description = "optional short answers shown as buttons (at most " .. MAX_OPTIONS .. "); the player "
					.. "can always type something else",
			},
		},
		required = {"question"},
	},
	-- subtasks run unattended
	available = function(s) return not s.task end,
	func = function(_, args, ctx)
		if not ctx or not ctx.session then
			error("ask_user only works in a chat session")
		end
		local question = type(args.question) == "string" and args.question:trim() or ""
		if question == "" then
			error("question is empty")
		end
		local options
		if type(args.options) == "table" then
			options = {}
			for _, o in ipairs(args.options) do
				o = tostring(o):gsub("%s+", " "):trim()
				if o ~= "" and #options < MAX_OPTIONS then
					options[#options + 1] = o:sub(1, MAX_OPTION_LEN)
				end
			end
			if #options == 0 then options = nil end
		end
		ctx.await = {question = question, options = options}
		return "waiting for the player's answer"
	end,
})
