-- Game and world notes (BUILD_AGENT.md) for the system prompt.
-- Read once at load time, so the system prompt stays the same between requests (prompt caching).

local MAX_BYTES = 8000
local FILENAME = "BUILD_AGENT.md"

local function read(path)
	local f = io.open(path, "r")
	if not f then return end
	local text = f:read("*a"):gsub("\r\n", "\n"):gsub("^%s+", ""):gsub("%s+$", "")
	f:close()
	if text == "" then return end
	if #text > MAX_BYTES then
		core.log("warning", "[llm] " .. path .. " is longer than " .. MAX_BYTES .. " bytes, cutting it")
		local cut = text:sub(1, MAX_BYTES)
		text = cut:match("^(.*)\n") or cut
	end
	core.log("action", "[llm] using " .. path)
	return text
end

local notes = {}

-- the game's own file, or this mod's fallback for the game
local game = core.get_game_info and core.get_game_info()
if game then
	notes.game = game.path and read(game.path .. "/" .. FILENAME)
	if not notes.game and game.id then
		notes.game = read(core.get_modpath("llm") .. "/games/" .. game.id .. ".md")
	end
end

notes.world = read(core.get_worldpath() .. "/" .. FILENAME)

-- {game = text or nil, world = text or nil}
function llm.notes()
	return notes
end
