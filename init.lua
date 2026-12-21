llm = {}

local MP = core.get_modpath("llm")

-- must be requested at load time
llm.http = core.request_http_api and core.request_http_api()
if not llm.http then
	core.log("error", "[llm] HTTP API not available: add 'llm' to secure.http_mods in minetest.conf")
end

dofile(MP .. "/json.lua")
dofile(MP .. "/util.lua")
dofile(MP .. "/settings.lua")
dofile(MP .. "/privs.lua")
dofile(MP .. "/api.lua")
dofile(MP .. "/tools/init.lua")
dofile(MP .. "/skills/init.lua")

-- integrations with other mods
if core.get_modpath("advtrains") then
	dofile(MP .. "/compat/advtrains.lua")
end
if core.get_modpath("pipeworks") then
	dofile(MP .. "/compat/pipeworks.lua")
end
if core.get_modpath("technic") then
	dofile(MP .. "/compat/technic.lua")
end

if core.get_modpath("mtt") and mtt.enabled then
	dofile(MP .. "/tools/undo.spec.lua")
	dofile(MP .. "/skills/skills.spec.lua")
	if core.get_modpath("advtrains") then
		dofile(MP .. "/compat/advtrains.spec.lua")
	end
	if core.get_modpath("pipeworks") then
		dofile(MP .. "/compat/pipeworks.spec.lua")
	end
	if core.get_modpath("technic") then
		dofile(MP .. "/compat/technic.spec.lua")
	end
end
dofile(MP .. "/notes.lua")
dofile(MP .. "/storage.lua")
dofile(MP .. "/session.lua")
dofile(MP .. "/seam.lua")
dofile(MP .. "/subtask.lua")
dofile(MP .. "/ui.lua")
dofile(MP .. "/hud.lua")
