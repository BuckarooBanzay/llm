-- suggest_palette: building materials of the current game, grouped by family, with matching stairs,
-- slabs, glass, lights and fences, doors, beds and furniture, plus a few ready-made role -> node combinations.
local palette = {}
llm.palette = palette

local LIMIT = 5
local LIMIT_FILTERED = 24

-- stairs, slabs and other cut shapes (moreblocks panels, micros, slopes) are no materials
local SHAPE_PATTERNS = {":stair_", ":slab_", ":panel_", ":micro_", ":slope_"}
local function is_variant(def, name)
	local g = def.groups or {}
	if (g.stair or 0) > 0 or (g.slab or 0) > 0 then return true end
	name = name or def.name or ""
	for _, pat in ipairs(SHAPE_PATTERNS) do
		if name:find(pat, 1, true) then return true end
	end
	return false
end

local function first_line(s)
	return (s or ""):gsub("\n.*", ""):gsub("\27%(T@[^)]*%)", ""):gsub("\27[EF]", ""):gsub("\27%([^)]*%)", "")
end

-- material of a stair/slab node: the single ingredient of its craft recipe
local function material_from_recipe(name)
	for _, r in ipairs(core.get_all_craft_recipes(name) or {}) do
		if r.method == "normal" or r.method == nil then
			local item
			local single = true
			for _, it in pairs(r.items or {}) do
				if it ~= "" then
					if item and item ~= it then single = false break end
					item = it
				end
			end
			local def = single and item and core.registered_nodes[item]
			if def and not is_variant(def, item) then
				return item
			end
		end
	end
end

local index -- built on first use, after all mods registered their nodes

local function build_index()
	-- "sub" part of node names -> full names, for name based matching (stairs:stair_wood -> default:wood)
	local by_sub = {}
	for name, def in pairs(core.registered_nodes) do
		if not is_variant(def, name) then
			local sub = name:match(":(.+)$")
			if sub then
				by_sub[sub] = by_sub[sub] or {}
				table.insert(by_sub[sub], name)
			end
		end
	end
	local function material_from_name(name)
		local sub = name:match(":stair_(.+)$") or name:match(":slab_(.+)$")
		if not sub then return nil end
		-- stairs:stair_inner_wood (minetest_game), moreblocks:stair_wood_inner (moreblocks)
		sub = sub:gsub("^inner_", ""):gsub("^outer_", ""):gsub("_inner$", ""):gsub("_outer$", "")
		local cands = by_sub[sub]
		if not cands then return nil end
		if #cands == 1 then return cands[1] end
		table.sort(cands)
		for _, c in ipairs(cands) do
			if c:find("^default:") or c:find("^mcl_core:") then return c end
		end
		return cands[1]
	end

	local variants = {} -- material -> {stair, slab, stair_inner, stair_outer}
	for name, def in pairs(core.registered_nodes) do
		local g = def.groups or {}
		local kind = (name:find(":slab_", 1, true) or (g.slab or 0) > 0) and "slab"
			or (name:find(":stair_", 1, true) or (g.stair or 0) > 0) and "stair" or nil
		if kind then
			if kind == "stair" then
				if name:find("inner") then kind = "stair_inner" elseif name:find("outer") then kind = "stair_outer" end
			end
			local material = material_from_recipe(name) or material_from_name(name)
			if material then
				local e = variants[material] or {}
				variants[material] = e
				-- the shortest name is the plain variant (not _half, _alt, _quarter...)
				local cur = e[kind]
				if not cur or #name < #cur or (#name == #cur and name < cur) then
					e[kind] = name
				end
			end
		end
	end
	index = {variants = variants}
	return index
end

-- stairs/slabs made from a material: {stair=, slab=, stair_inner=, stair_outer=} or nil
function palette.variants_of(material)
	return (index or build_index()).variants[material]
end

local FAMILY_ORDER = {"wood", "log", "stone", "brick", "plaster", "metal", "wool", "other"}

local function name_has(name, words)
	local item = name:match(":(.+)$") or name
	for _, w in ipairs(words) do
		if item:find(w, 1, true) then return true end
	end
	return false
end

local GLASS_DRAWTYPES = {glasslike = true, glasslike_framed = true, glasslike_framed_optional = true}
local BLOCK_DRAWTYPES = {normal = true, glasslike = true, glasslike_framed = true, glasslike_framed_optional = true}

-- family of a node, or nil if it is no building material
local function classify(name, def)
	local g = def.groups or {}
	if (g.not_in_creative_inventory or 0) > 0 then return nil end
	if def.liquidtype and def.liquidtype ~= "none" then return nil end
	if (def.damage_per_second or 0) > 0 or (g.igniter or 0) > 0 then return nil end

	if name_has(name, {"_with_", "ore", "dirt", "grass", "sand", "gravel", "snow", "ice", "permafrost", "moss",
			"coral", "cactus", "mushroom", "sponge"})
		and not name_has(name, {"sandstone", "brick", "block", "lamp", "light"}) then
		return nil
	end
	if (g.torch or 0) > 0 or def.drawtype == "torchlike" then return "light" end
	if (def.light_source or 0) >= 10 and def.walkable ~= false
		and name_has(name, {"lamp", "light", "lantern", "glow", "lumin", "torch"}) then
		return "light"
	end
	if (g.fence or 0) > 0 then return "fence" end
	if not BLOCK_DRAWTYPES[def.drawtype or "normal"] or def.walkable == false then return nil end
	if GLASS_DRAWTYPES[def.drawtype] then return "glass" end
	-- not plain blocks: machines, containers, falling or ground-only nodes
	if def.on_rightclick or def.on_construct or def.on_timer or def.on_blast then return nil end
	if (g.falling_node or 0) > 0 or (g.soil or 0) > 0 or (g.leaves or 0) > 0 or (g.attached_node or 0) > 0 then
		return nil
	end
	if is_variant(def, name) then return nil end
	if (g.tree or 0) > 0 then return "log" end
	if (g.wood or 0) > 0 then return "wood" end
	if (g.wool or 0) > 0 then return "wool" end
	if name_has(name, {"steel", "iron", "copper", "bronze", "gold", "tin", "metal", "silver"}) then return "metal" end
	if (g.stone or 0) > 0 or name_has(name, {"stone", "cobble", "granite", "marble", "basalt", "slate",
			"obsidian", "andesite", "diorite", "blackstone", "deepslate"}) then
		return "stone"
	end
	if name_has(name, {"brick"}) then return "brick" end
	if name_has(name, {"clay", "terracotta", "concrete", "plaster", "hardened"}) then return "plaster" end
	return "other"
end

local function color_of(name)
	if not isogen or not isogen.get_color then return nil end
	local c = isogen.get_color({name = name})
	return c and ("#%02x%02x%02x"):format(c.r, c.g, c.b) or nil
end

local function entry(name, def)
	local e = {node = name, description = first_line(def.description), color = color_of(name)}
	local v = palette.variants_of(name)
	if v then
		e.stair, e.slab, e.stair_inner, e.stair_outer = v.stair, v.slab, v.stair_inner, v.stair_outer
	end
	return e
end

-- blocks with stairs first (more useful), plain fences before gates and rails, then shorter and
-- alphabetical names
local function rank(a, b)
	-- lights: lamp blocks first
	if a.lamp ~= b.lamp then return a.lamp == true end
	local sa, sb = a.stair and 1 or 0, b.stair and 1 or 0
	if sa ~= sb then return sa > sb end
	local ga, gb = name_has(a.node, {"gate", "rail"}) and 1 or 0, name_has(b.node, {"gate", "rail"}) and 1 or 0
	if ga ~= gb then return ga < gb end
	if #a.node ~= #b.node then return #a.node < #b.node end
	return a.node < b.node
end

-- rough material of a door, trapdoor or bed, from its name and description
local DOOR_MATERIALS = {
	{"glass", {"glass"}},
	{"metal", {"steel", "iron", "copper", "bronze", "gold", "tin", "metal", "silver"}},
	{"stone", {"stone", "obsidian", "cobble", "brick"}},
	{"wood", {"wood", "pine", "acacia", "aspen", "jungle", "oak", "birch", "spruce", "apple", "plank"}},
}
local function door_material(name, description)
	local s = (name .. " " .. description):lower()
	for _, m in ipairs(DOOR_MATERIALS) do
		for _, w in ipairs(m[2]) do
			if s:find(w, 1, true) then return m[1] end
		end
	end
end

local KIND_ORDER = {door = 1, trapdoor = 2, bed = 3, other = 4}

-- doors, beds and similar items (placed with place_item) and trapdoors (single nodes)
local function collect_doors(filter)
	local list, seen = {}, {}
	local function add(name, def, kind)
		if seen[name] then return end
		seen[name] = true
		local g = def.groups or {}
		if (g.not_in_creative_inventory or 0) > 0 then return end
		local description = first_line(def.description)
		if filter and not (name:lower():find(filter, 1, true) or description:lower():find(filter, 1, true)) then
			return
		end
		list[#list + 1] = {node = name, description = description, kind = kind,
			material = door_material(name, description), place_item = kind ~= "trapdoor"}
	end
	for name, kind in pairs(llm.place.multi_items()) do
		local def = core.registered_items[name]
		if def then add(name, def, kind) end
	end
	for name, def in pairs(core.registered_nodes) do
		local g = def.groups or {}
		if ((g.door or 0) > 0 or (g.trapdoor or 0) > 0) and not llm.place.routed(name) and not llm.place.refusal(name) then
			add(name, def, "trapdoor")
		end
	end
	table.sort(list, function(a, b)
		if a.kind ~= b.kind then return KIND_ORDER[a.kind] < KIND_ORDER[b.kind] end
		local wa, wb = a.material == "wood", b.material == "wood"
		if wa ~= wb then return wa end
		if #a.node ~= #b.node then return #a.node < #b.node end
		return a.node < b.node
	end)
	-- the best one of each kind first, so a short list still shows a door, a trapdoor and a bed
	local firsts, rest, kinds = {}, {}, {}
	for _, e in ipairs(list) do
		if kinds[e.kind] then rest[#rest + 1] = e else kinds[e.kind] = true firsts[#firsts + 1] = e end
	end
	for _, e in ipairs(rest) do firsts[#firsts + 1] = e end
	return firsts
end

-- furniture: nodes that are no building material, sorted into categories by words of their name or
-- description (the first matching category wins: a table lamp is a lamp, a kitchen chair a seat)
local FURNITURE_ORDER = {"seat", "table", "storage", "kitchen", "bathroom", "lamp", "decor"}
local FURNITURE_WORDS = {
	{"lamp", {"lamp", "lantern", "chandelier", "candle", "candles", "sconce"}},
	{"seat", {"chair", "armchair", "deckchair", "stool", "bench", "sofa", "couch", "loveseat", "seat", "throne"}},
	{"kitchen", {"furnace", "oven", "stove", "cooker", "fridge", "refrigerator", "freezer", "microwave", "sink"}},
	{"bathroom", {"toilet", "bathtub", "shower", "basin", "towel"}},
	{"table", {"table", "desk", "counter", "nightstand", "workbench"}},
	{"storage", {"chest", "cabinet", "wardrobe", "drawer", "drawers", "dresser", "cupboard", "shelf", "shelves",
		"bookshelf", "bookcase", "locker", "crate", "barrel"}},
	{"decor", {"rug", "carpet", "curtain", "curtains", "painting", "picture", "clock", "vase", "flowerpot",
		"mirror"}},
}

local function furniture_category(name, description)
	local words = {}
	for w in ((name:match(":(.+)$") or name) .. " " .. description):lower():gmatch("%a+") do
		words[w] = true
	end
	for _, c in ipairs(FURNITURE_WORDS) do
		for _, w in ipairs(c[2]) do
			if words[w] then return c[1] end
		end
	end
end

-- nodes of the base game first, then wooden ones, shorter and alphabetical names
local function base_game(name)
	return name:find("^default:") or name:find("^mcl_") or name:find("^vessels:") or false
end
local function furniture_rank(a, b)
	local ba, bb = base_game(a.node) and 1 or 0, base_game(b.node) and 1 or 0
	if ba ~= bb then return ba > bb end
	local wa, wb = a.node:find("wood") and 1 or 0, b.node:find("wood") and 1 or 0
	if wa ~= wb then return wa > wb end
	if #a.node ~= #b.node then return #a.node < #b.node end
	return a.node < b.node
end

local function collect_furniture(filter)
	local cats = {}
	for name, def in pairs(core.registered_nodes) do
		local g = def.groups or {}
		if (g.not_in_creative_inventory or 0) == 0 and not classify(name, def) and not is_variant(def, name)
			and (def.liquidtype or "none") == "none" and (g.door or 0) == 0 and (g.trapdoor or 0) == 0
			and (g.fence or 0) == 0 and not llm.place.routed(name) and not llm.place.refusal(name) then
			local description = first_line(def.description)
			local cat = furniture_category(name, description)
			if cat and (not filter or name:lower():find(filter, 1, true)
					or description:lower():find(filter, 1, true)) then
				cats[cat] = cats[cat] or {}
				table.insert(cats[cat], {node = name, description = description, category = cat})
			end
		end
	end
	for _, list in pairs(cats) do table.sort(list, furniture_rank) end
	return cats
end

-- short orientation and size of a furniture node (only computed for listed entries)
local function furniture_details(e)
	if e.details_done then return end
	e.details_done = true
	local hint = llm.rotation.hint(e.node) or ""
	e.orient = hint:match("^use (%a+)")
	if e.orient ~= "facing" and e.orient ~= "attach" and e.orient ~= "axis" then e.orient = nil end
	local fp = llm.footprint.describe(e.node)
	if type(fp) == "string" then
		e.size = fp:match("^(%d+ nodes)") .. ": reaches " .. (fp:match("its position and (.+)$") or "")
	elseif type(fp) == "table" then
		-- "2 nodes: reaches facing south 1 east; north 1 west; ..."
		local labels = {}
		for _, d in ipairs({"south", "north", "east", "west"}) do
			if fp["facing=" .. d] then labels[#labels + 1] = "facing=" .. d end
		end
		local others = {}
		for label in pairs(fp) do
			if not label:find("^facing=") then others[#others + 1] = label end
		end
		table.sort(others)
		for _, label in ipairs(others) do labels[#labels + 1] = label end

		local count, parts = nil, {}
		for _, label in ipairs(labels) do
			local text = fp[label]
			count = count or text:match("^(%d+ nodes)")
			local reach = text:match("its position and (.+)$")
			if reach then
				local facing = label:match("^facing=(.+)$")
				parts[#parts + 1] = (facing and (#parts == 0 and "facing " .. facing or facing) or label)
					.. " " .. reach
			end
		end
		e.size = (count or "more than 1 node") .. ": reaches " .. table.concat(parts, "; ")
	end
end

local function collect(filter, only)
	local families = {}
	for name, def in pairs(core.registered_nodes) do
		local fam = classify(name, def)
		if fam then
			local ok = true
			if filter then
				ok = name:lower():find(filter, 1, true) or first_line(def.description):lower():find(filter, 1, true)
			end
			if ok then
				families[fam] = families[fam] or {}
				local e = entry(name, def)
				if fam == "light" then
					e.lamp = def.drawtype == nil or def.drawtype == "normal" or GLASS_DRAWTYPES[def.drawtype] or false
				end
				table.insert(families[fam], e)
			end
		end
	end
	for _, list in pairs(families) do table.sort(list, rank) end
	local doors = collect_doors(filter)
	if #doors > 0 then families.doors = doors end
	if not only or only == "furniture" then
		local furniture = collect_furniture(filter)
		if next(furniture) then families.furniture = furniture end
	end
	return families
end

-- ready-made role -> node combinations from the best entry of each family
local function suggestions(f)
	local function pick(fam, i, need_stair, avoid)
		for k = i or 1, #(f[fam] or {}) do
			local e = f[fam][k]
			if (not need_stair or e.stair) and e.node ~= avoid then return e end
		end
	end
	-- first entry whose name contains one of the words (e.g. stone bricks rather than raw stone)
	local function prefer(fam, words, avoid)
		for _, e in ipairs(f[fam] or {}) do
			if e.node ~= avoid and name_has(e.node, words) then return e end
		end
		return pick(fam, 1, false, avoid)
	end
	local function roof(avoid, ...)
		for _, fam in ipairs({...}) do
			local e = pick(fam, 1, true, avoid)
			if e then
				return {block = e.node, stair = e.stair, slab = e.slab,
					stair_inner = e.stair_inner, stair_outer = e.stair_outer}
			end
		end
	end
	local window = f.glass and f.glass[1].node
	local door
	for _, e in ipairs(f.doors or {}) do
		if e.kind == "door" then door = e.node break end
	end
	local light
	for _, e in ipairs(f.light or {}) do
		if not e.torch then light = e.node break end
	end
	light = light or (f.light and f.light[1].node)

	local out = {}
	local function add(name, wall, frame, floor, roof_e)
		if not (wall and frame and floor and roof_e) then return end
		out[#out + 1] = {
			style = name, wall = wall.node, frame = frame.node, floor = floor.node, roof = roof_e,
			window = window, light = light, door = door,
		}
	end
	local wood, log = pick("wood"), pick("log")
	local stone = prefer("stone", {"brick", "block"})
	local stone2 = prefer("stone", {"cobble"}, stone and stone.node)
	local brick = pick("brick")
	add("timber", wood, log, stone2 or stone, roof(wood and wood.node, "brick", "stone", "wood"))
	add("stone", stone, log or stone2, wood, roof(stone and stone.node, "wood", "brick", "stone"))
	add("brick", brick, stone or log, wood, roof(brick and brick.node, "stone", "wood"))
	return out
end

llm.register_tool("suggest_palette", {
	description = "Building materials of the current game: full blocks grouped by family (wood, log, stone, brick, "
		.. "plaster, metal, wool, other) with their matching stair/slab nodes and map color, plus glass, lights "
		.. "and fences, doors, trapdoors and beds, furniture (seats, tables, storage, kitchen, bathroom, lamps, "
		.. "decor) with orientation and size, and a few ready-made style suggestions (wall, frame, floor, roof "
		.. "stairs, window, light, door). "
		.. "Call it before choosing materials; use 'filter' (e.g. 'sandstone', 'pine') to narrow the list.",
	parameters = {
		type = "object",
		properties = {
			filter = {type = "string", description = "only materials whose name or description contains this"},
			family = {type = "string", enum = {"wood", "log", "stone", "brick", "plaster", "metal", "wool", "other",
				"glass", "light", "fence", "doors", "furniture"}, description = "only this family"},
		},
	},
	func = function(_, args)
		local filter = type(args.filter) == "string" and args.filter:trim():lower() or nil
		if filter == "" then filter = nil end
		local only = args.family
		local families = collect(filter, only)

		-- torches are wallmounted; a separate *_wall variant hangs on walls in some games
		for _, e in ipairs(families.light or {}) do
			local def = core.registered_nodes[e.node]
			if def.paramtype2 == "wallmounted" or def.drawtype == "torchlike" or (def.groups.torch or 0) > 0 then
				e.torch = true
				if core.registered_nodes[e.node .. "_wall"] then e.wall_variant = e.node .. "_wall" end
				e.stair, e.slab, e.stair_inner, e.stair_outer = nil, nil, nil, nil
			end
		end

		local function build(limit)
			-- one compact line per material keeps the result small
			local function line(e)
				local parts = {e.node}
				if e.description ~= "" then parts[#parts + 1] = e.description end
				if e.color then parts[#parts + 1] = e.color end
				if e.stair then parts[#parts + 1] = "stair " .. e.stair end
				if e.slab then parts[#parts + 1] = "slab " .. e.slab end
				if e.torch then parts[#parts + 1] = "torch" end
				if e.wall_variant then parts[#parts + 1] = "wall variant " .. e.wall_variant end
				if e.category then
					furniture_details(e)
					if e.orient then parts[#parts + 1] = e.orient end
					if e.size then parts[#parts + 1] = e.size end
				end
				if e.kind then
					parts[#parts + 1] = e.kind .. (e.material and (", " .. e.material) or "")
						.. (e.place_item and ", place_item" or "")
				end
				return table.concat(parts, " | ")
			end
			local function list_of(all)
				local list = {}
				for i = 1, math.min(limit, #all) do list[i] = line(all[i]) end
				if #all > limit then
					list[#list + 1] = "… " .. (#all - limit) .. " more (use filter or family)"
				end
				return list
			end

			local res = {}
			local fams = {}
			local total = 0
			for _, fam in ipairs(FAMILY_ORDER) do
				if families[fam] and (not only or only == fam) then
					fams[fam] = list_of(families[fam])
					total = total + #families[fam]
				end
			end
			if next(fams) then res.families = fams end
			for _, fam in ipairs({"glass", "light", "fence", "doors"}) do
				if families[fam] and (not only or only == fam) then
					res[fam] = list_of(families[fam])
					total = total + #families[fam]
				end
			end
			-- furniture: without filter or family only the best piece of each category, to leave room
			-- for the materials
			if families.furniture then
				local furn = {}
				for _, cat in ipairs(FURNITURE_ORDER) do
					local all = families.furniture[cat]
					if all then
						total = total + #all
						if filter or only then
							furn[cat] = list_of(all)
						else
							furn[cat] = line(all[1]) .. (#all > 1 and (" (+" .. (#all - 1) .. " more)") or "")
						end
					end
				end
				res.furniture = furn
			end
			if total == 0 then
				return "no matching building materials" .. (filter and (" for '" .. filter .. "'") or "")
			end
			if not filter and not only then
				local s = suggestions(families)
				if #s > 0 then res.suggestions = s end
			end
			res.notes = "Roofs: stairs with climbs toward the ridge (low side out), slabs on the ridge, stair_outer/"
				.. "stair_inner at hip corners. Mix 2-3 contrasting materials: frame/trim around walls, a different "
				.. "floor and roof. Torches: use attach (and wall_variant on walls, if listed). Doors and beds "
				.. "marked place_item: place them with place_item (facing = the side you walk in from / the foot end) "
				.. "into a free space (doors 2 high). Furniture: set_node (or build_script) with the listed "
				.. "orientation (facing = the side its front faces, where you sit or stand); 'reaches' means it also "
				.. "takes those neighbouring nodes, keep them free."
			if res.furniture and not filter and not only then
				res.notes = res.notes .. " More furniture: family='furniture' or a filter such as 'chair'."
			end

			return res
		end

		-- shorten the lists until the result fits into a tool result
		local max_limit = (filter or only) and LIMIT_FILTERED or LIMIT
		local out
		for lim = max_limit, 1, -1 do
			out = build(lim)
			if type(out) ~= "table" then return out end
			out = llm.json.encode(out)
			if #out <= 7500 then break end
		end
		return out
	end,
})

-- let the roof tool find stairs of materials with non-standard names
palette.stair_for = function(material)
	local v = palette.variants_of(material)
	return v and v.stair
end
