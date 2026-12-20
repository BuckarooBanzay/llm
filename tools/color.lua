-- Colors of nodes with a unifieddyes palette, by dye name ("dark_blue", "pink", "light_grey").
-- Palettes (def.palette):
--   unifieddyes_palette_extended.png        paramtype2 color: 256 colors, param2 = color index
--   unifieddyes_palette_colorwallmounted.png paramtype2 colorwallmounted: 32 colors, param2 = color * 8 + rotation
--   unifieddyes_palette_<hue>s.png          paramtype2 colorfacedir: split palette, one node per hue
--                                           (<base>_<hue>), 8 shades: param2 = shade * 32 + rotation;
--                                           the neutral <base> node uses unifieddyes_palette_greys.png
-- The color index comes from unifieddyes itself (getpaletteidx, color_to_name), so it always matches what
-- dyeing by hand gives.
local util = llm.util
local color = {}
llm.color = color

color.available = core.get_modpath("unifieddyes") ~= nil

local function ud()
	local u = rawget(_G, "unifieddyes")
	if type(u) ~= "table" or not u.getpaletteidx then
		util.fail("colors need the unifieddyes mod")
	end
	return u
end

-- palette kind of a node: "extended", "wallmounted", "split" or nil (the engine only colors with the
-- palette for the matching paramtype2)
local function palette_kind(def)
	local p = def and def.palette
	if type(p) ~= "string" then return nil end
	local t = def.paramtype2
	if p == "unifieddyes_palette_extended.png" and t == "color" then return "extended" end
	if p == "unifieddyes_palette_colorwallmounted.png" and t == "colorwallmounted" then return "wallmounted" end
	if p:match("^unifieddyes_palette_.+s%.png$") and t == "colorfacedir" then return "split" end
	return nil
end

-- the node that carries the color: the node itself, or the node unifieddyes' airbrush turns it into
-- (scifi_nodes:white -> scifi_nodes:white_colored). Returns name, def, kind or nil.
local function color_target(name)
	name = core.registered_aliases[name] or name
	local def = core.registered_nodes[name]
	local kind = palette_kind(def)
	if kind then return name, def, kind end
	local r = def and def.airbrush_replacement_node
	local rdef = type(r) == "string" and core.registered_nodes[r]
	kind = palette_kind(rdef)
	if kind then return r, rdef, kind end
	return nil
end

-- split palette: base node name of a node's hue family (nil if it is not one)
local function split_base(name, def)
	local hue = def.palette:match("^unifieddyes_palette_(.+)s%.png$")
	if not hue then return nil end
	local suffix = "_" .. hue
	if name:sub(-#suffix) == suffix then
		return name:sub(1, -#suffix - 1)
	end
	-- the neutral node (greys palette) is the base itself
	return name
end

local SHADES = {"faint_", "pastel_", "light_", "bright_", "medium_", "dark_"}

-- everyday names -> dye names to try, in order
local SYNONYMS = {
	purple = {"violet"},
	lilac = {"light_violet", "violet"},
	lavender = {"pastel_violet", "light_violet", "violet"},
	navy = {"dark_blue"},
	sky_blue = {"light_blue", "azure"},
	teal = {"dark_cyan"},
	turquoise = {"turquoise", "cyan"},
	olive = {"dark_yellow"},
	gold = {"amber", "yellow"},
	golden = {"amber", "yellow"},
	beige = {"pastel_orange", "faint_orange", "white"},
	cream = {"faint_yellow", "faint_orange", "white"},
	tan = {"light_orange_s50", "light_orange", "orange"},
	maroon = {"dark_red"},
	burgundy = {"dark_crimson", "dark_red"},
	silver = {"light_grey"},
	charcoal = {"dark_grey"},
	lime_green = {"lime", "green"},
	dark_brown = {"dark_orange"},
	light_brown = {"orange_s50", "orange"},
}

-- extended hues -> the closest of the 8 wallmounted hues
local NEAREST_HUE = {
	vermilion = "red", crimson = "red", amber = "yellow", lime = "yellow", chartreuse = "green",
	harlequin = "green", malachite = "green", spring = "green", aqua = "green", turquoise = "cyan",
	cerulean = "cyan", azure = "blue", skyblue = "blue", sapphire = "blue", indigo = "blue",
	mulberry = "violet", fuchsia = "magenta", rose = "magenta", redviolet = "magenta",
}

local function normalize(c)
	c = c:lower():trim():gsub("[%s%-]+", "_"):gsub("gray", "grey")
	c = c:gsub("^dye:", ""):gsub("^unifieddyes:", "")
	return c
end

-- split "dark_blue_s50" into shade "dark_", hue "blue", sat "_s50"
local function split_name(c)
	local shade, sat = "", ""
	if c:sub(-4) == "_s50" then
		sat = "_s50"
		c = c:sub(1, -5)
	end
	for _, s in ipairs(SHADES) do
		if c:sub(1, #s) == s and #c > #s then
			shade = s
			c = c:sub(#s + 1)
			break
		end
	end
	return shade, c, sat
end

-- candidates for a dye name, best first: exact, without _s50, without the shade, closest wallmounted hue
local function candidates(c, kind)
	local list, seen = {}, {}
	local function add(v)
		if v and v ~= "" and not seen[v] then
			seen[v] = true
			list[#list + 1] = v
		end
	end
	local base = SYNONYMS[c] or {c}
	for _, b in ipairs(base) do add(b) end
	for _, b in ipairs(base) do
		local shade, hue, sat = split_name(b)
		if sat ~= "" then add(shade .. hue) end
		if shade ~= "" then add(hue .. sat) add(hue) end
		local near = kind == "wallmounted" and NEAREST_HUE[hue]
		if near then add(shade .. near) add(near) end
		if hue == "grey" or hue:find("^grey_%d+$") then add("grey") end
	end
	return list
end

local VALID = {
	wallmounted = "white, light_grey, grey, dark_grey, black, pink, brown, light_green, light_blue, and "
		.. "red, orange, yellow, green, cyan, blue, violet, magenta, each also with medium_ or dark_ in front",
	extended = "24 hues (red, vermilion, orange, amber, yellow, lime, chartreuse, harlequin, green, malachite, "
		.. "spring, turquoise, cyan, cerulean, azure, sapphire, blue, indigo, violet, mulberry, magenta, "
		.. "fuchsia, rose, crimson) with faint_, pastel_, light_, bright_, medium_ or dark_ in front and _s50 "
		.. "(less saturated) after plain, medium_ and dark_ ones; pink, brown; white, grey_1 .. grey_14, "
		.. "light_grey, grey, dark_grey, black",
	split = "the 24 hues of the extended palette (red, orange, yellow, green, cyan, blue, violet, magenta, ...) "
		.. "with faint_, light_, medium_ or dark_ in front and _s50 after plain, medium_ and dark_ ones; pink, "
		.. "brown; white, light_grey, grey, dark_grey, black",
}

-- color bits for a dye name in a palette kind, nil if it has none: bits, hue index (split)
local function index(u, c, kind)
	local idx, hue = u.getpaletteidx("unifieddyes:" .. c, kind)
	-- unifieddyes returns the bare color index 17 for brown in the wallmounted palette (medium orange,
	-- param2 136); every other wallmounted value is already color * 8
	if idx and kind == "wallmounted" and idx % 8 ~= 0 then idx = idx * 8 end
	return idx, hue
end

-- Node name and param2 color bits for node 'name' in color c. The name changes for split palette nodes
-- (one node per hue). notes (optional set) gets a hint when the color was approximated.
function color.resolve(name, c, notes)
	if type(c) ~= "string" or c:trim() == "" then util.fail("'color' must be a dye name like dark_blue") end
	local u = ud()
	local target, def, kind = color_target(name)
	if not target then
		util.fail("'%s' cannot be colored (it has no unifieddyes color palette; get_node_def shows which "
			.. "nodes can)", name)
	end
	name = target
	local wanted = normalize(c)
	for i, cand in ipairs(candidates(wanted, kind)) do
		local idx, hue = index(u, cand, kind)
		if idx then
			local out = name
			if kind == "split" then
				local base = split_base(name, def)
				local hue_name = hue == 0 and "grey" or (u.HUES_WITH_GREY or {})[hue]
				out = hue_name and base .. "_" .. hue_name
				if not out or not core.registered_nodes[out] then
					util.fail("'%s' has no %s variant", base, tostring(hue_name))
				end
			end
			if i > 1 and notes then
				notes[("'%s' is not in the palette of '%s': used %s"):format(c, name, cand)] = true
			end
			return out, idx
		end
	end
	util.fail("unknown color '%s' for '%s'. Colors of its palette: %s", c, name, VALID[kind])
end

-- whether a node has a unifieddyes palette
function color.colorable(name)
	return color_target(name) ~= nil
end

-- rotation bits of param2 that stay when the color changes
local ROT_SIZE = {colorwallmounted = 8, colorfacedir = 32, color4dir = 4}

-- Recolor the node at pos (keeping its rotation); returns the new name and param2. Split palette nodes
-- change to the node of the hue.
function color.apply(pos, c, notes)
	local node = core.get_node(pos)
	local name, bits = color.resolve(node.name, c, notes)
	local size = ROT_SIZE[core.registered_nodes[name].paramtype2]
	local param2 = bits + (size and node.param2 % size or 0)
	core.swap_node(pos, {name = name, param2 = param2})
	return name, param2
end

-- dye name of a node's color, nil if it has no palette
function color.name(name, param2)
	local def = core.registered_nodes[name]
	if not palette_kind(def) then return nil end
	local u = rawget(_G, "unifieddyes")
	if type(u) ~= "table" or not u.color_to_name then return nil end
	local ok, c = pcall(u.color_to_name, param2, def)
	return ok and c or nil
end

-- for get_node_def: how to color the node, nil if it cannot be
function color.hint(name)
	local _, _, kind = color_target(name)
	if not kind then return nil end
	local sizes = {extended = "256 colors", wallmounted = "32 colors", split = "25 hues x 8 shades"}
	return ("colorable (%s palette, %s): pass color, e.g. color=\"dark_blue\"; names: %s")
		:format(kind, sizes[kind], VALID[kind])
end
