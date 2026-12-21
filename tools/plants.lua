-- Trees, bushes and plants from the game's own mapgen decorations (core.registered_decorations), filtered by
-- the biome at the target position. Schematics are read with core.read_schematic and written through
-- llm.vm.write (protection, undo, subtask area), following the engine's placement rules: the schematic's
-- bottom layer sits at ground y + place_offset_y, place_center_x/y/z, rotation (param2 rotated like
-- MapNode::rotateAlongYAxis), node and y-slice probabilities, replacements and force_place.
local util = llm.util
local S = llm.schema

local MAX_COUNT = 100
local MAX_AREA_XZ = 128
local MAX_AREA_Y = 128
local GROUND_SEARCH = 32
local MAX_LISTED = 60

local KIND_DESC = "tree (tall schematics), shrub (small schematics: bushes, fallen logs), plant (grass, flowers, "
	.. "ferns, papyrus, cactus), other (ground cover: snow, moss, coral; only by name)"

---------------------------------------------------------------------------------------------------------------
-- node helpers

local function node_def(name) return core.registered_nodes[name] end

local function is_liquid(def) return def and def.liquidtype and def.liquidtype ~= "none" end

-- air and plants/snow layers a plant may replace (engine: only air; buildable_to keeps grass from blocking trees)
local replaceable_cache = {}
local function replaceable(name)
	local r = replaceable_cache[name]
	if r == nil then
		local def = node_def(name)
		r = name == "air" or (def ~= nil and def.buildable_to == true and not is_liquid(def))
		replaceable_cache[name] = r
	end
	return r
end

local cid_replaceable = {}
local function replaceable_cid(cid)
	local r = cid_replaceable[cid]
	if r == nil then
		r = replaceable(core.get_name_from_content_id(cid))
		cid_replaceable[cid] = r
	end
	return r
end

local function resolve(name)
	return core.registered_aliases[name] or name
end

local function to_list(v)
	if v == nil then return {} end
	if type(v) == "table" then return v end
	return {v}
end

local function parse_flags(flags)
	local set = {}
	if type(flags) == "string" then
		for f in flags:gmatch("[%w_]+") do set[f] = true end
	elseif type(flags) == "table" then
		for k, v in pairs(flags) do
			if type(k) == "string" then set[k] = v == true
			elseif type(v) == "string" then set[v] = true end
		end
	end
	return set
end

---------------------------------------------------------------------------------------------------------------
-- param2 rotation around y, as MapNode::rotateAlongYAxis (rot = 0..3, quarter turns)

local ROTATE_FACEDIR = {
	0, 1, 2, 3, 1, 2, 3, 0, 2, 3, 0, 1, 3, 0, 1, 2,
	4, 13, 10, 19, 5, 14, 11, 16, 6, 15, 8, 17, 7, 12, 9, 18,
	8, 17, 6, 15, 9, 18, 7, 12, 10, 19, 4, 13, 11, 16, 5, 14,
	12, 9, 18, 7, 13, 10, 19, 4, 14, 11, 16, 5, 15, 8, 17, 6,
	16, 5, 14, 11, 17, 6, 15, 8, 18, 7, 12, 9, 19, 4, 13, 10,
	20, 23, 22, 21, 21, 20, 23, 22, 22, 21, 20, 23, 23, 22, 21, 20,
}
local WALLMOUNTED_TO_ROT = {[2] = 0, [3] = 2, [4] = 1, [5] = 3}
local ROT_TO_WALLMOUNTED = {[0] = 2, 4, 3, 5}

local function rotate_param2(name, param2, rot)
	if rot == 0 then return param2 end
	local def = node_def(name)
	local pt = def and def.paramtype2
	if pt == "facedir" or pt == "colorfacedir" then
		local fd = (param2 % 32) % 24
		return param2 - param2 % 32 + ROTATE_FACEDIR[fd * 4 + rot + 1]
	elseif pt == "4dir" or pt == "color4dir" then
		return param2 - param2 % 4 + ROTATE_FACEDIR[(param2 % 4) * 4 + rot + 1]
	elseif pt == "wallmounted" or pt == "colorwallmounted" then
		local wm = math.min(param2 % 8, 5)
		if wm <= 1 then return param2 end
		return param2 - param2 % 8 + ROT_TO_WALLMOUNTED[(WALLMOUNTED_TO_ROT[wm] - rot) % 4]
	elseif pt == "degrotate" then
		return (param2 + 60 * rot) % 240
	elseif pt == "colordegrotate" then
		return param2 - param2 % 32 + (param2 % 32 + 6 * rot) % 24
	end
	return param2
end

---------------------------------------------------------------------------------------------------------------
-- plant registry, built on first use from the registered decorations

local plants -- name -> plant
local plant_names -- sorted

-- Schematics given as Lua tables are not passed to core.read_schematic: it leaves values on the Lua stack
-- for them, writes its result into the given table (emptying its 'data') and returns nothing. They are copied
-- when the mods are loaded (before anything reads them) and normalized here; files go to read_schematic.
local table_schems = {}
core.register_on_mods_loaded(function()
	for key, def in pairs(core.registered_decorations) do
		if type(def.schematic) == "table" then table_schems[key] = table.copy(def.schematic) end
	end
end)

-- a schematic table in read_schematic's format (prob 0..254, ypos/prob slices)
local function normalize_table(t)
	if type(t.size) ~= "table" or type(t.data) ~= "table" then return nil end
	local size = {x = tonumber(t.size.x), y = tonumber(t.size.y), z = tonumber(t.size.z)}
	if not size.x or not size.y or not size.z or #t.data ~= size.x * size.y * size.z then return nil end
	local data = {}
	for i, n in ipairs(t.data) do
		if type(n) ~= "table" or type(n.name) ~= "string" then return nil end
		local prob = tonumber(n.prob or n.param1) or 255
		data[i] = {name = n.name, prob = math.floor(math.min(prob, 255) / 2) * 2, param2 = n.param2 or 0,
			force_place = n.force_place == true or nil}
	end
	local slices = {}
	for _, sl in ipairs(type(t.yslice_prob) == "table" and t.yslice_prob or {}) do
		if type(sl) == "table" and tonumber(sl.ypos) and tonumber(sl.prob) then
			slices[#slices + 1] = {ypos = tonumber(sl.ypos), prob = math.floor(tonumber(sl.prob) / 2) * 2}
		end
	end
	return {size = size, data = data, yslice_prob = slices}
end

local function load_schem(plant)
	if plant.schem == nil then
		local schem
		if type(plant.def.schematic) == "table" then
			schem = table_schems[plant.key] and normalize_table(table_schems[plant.key])
		else
			local ok, res = pcall(core.read_schematic, plant.def.schematic, {write_yslice_prob = "low"})
			schem = ok and type(res) == "table" and res.size and res.data and res or nil
		end
		plant.schem = schem or false
	end
	return plant.schem or nil
end

-- the most frequent nodes of a plant, e.g. "default:tree, default:leaves, default:apple"
local function main_nodes(plant)
	if plant.nodes_text then return plant.nodes_text end
	local names = {}
	if plant.simple then
		for i, n in ipairs(plant.simple) do
			if i > 3 then names[#names + 1] = "..." break end
			names[#names + 1] = n
		end
	else
		local schem = load_schem(plant)
		local counts, list = {}, {}
		for _, n in ipairs(schem and schem.data or {}) do
			local name = plant.replacements[n.name] or n.name
			if name ~= "air" and name ~= "ignore" and (n.prob or 254) > 0 then
				if not counts[name] then list[#list + 1] = name end
				counts[name] = (counts[name] or 0) + 1
			end
		end
		table.sort(list, function(a, b) return counts[a] > counts[b] end)
		for i = 1, math.min(3, #list) do names[i] = list[i] end
	end
	plant.nodes_text = table.concat(names, ", ")
	return plant.nodes_text
end

local function replacements_of(def)
	local map = {}
	if type(def.replacements) == "table" then
		for k, v in pairs(def.replacements) do
			if type(k) == "string" and type(v) == "string" then
				map[k] = v
			elseif type(v) == "table" and type(v[1]) == "string" and type(v[2]) == "string" then
				map[v[1]] = v[2]
			end
		end
	end
	return map
end

local function biome_set(def)
	local list = to_list(def.biomes)
	if #list == 0 then return nil end
	local set = {}
	for _, b in ipairs(list) do
		if type(b) == "number" then b = core.get_biome_name(b) end
		if type(b) == "string" then set[b] = true end
	end
	return set
end

local function unique_name(base)
	local name, i = base, 2
	while plants[name] do
		name = base .. "_" .. i
		i = i + 1
	end
	return name
end

local PLANT_DRAWTYPES = {plantlike = true, plantlike_rooted = true, firelike = true, mesh = true}

-- "plant" for grass, flowers and columns (papyrus, cactus), "other" for ground cover (snow, moss, coral)
local function simple_kind(plant)
	if plant.offset < 0 or plant.flags.force_placement then return "other" end
	if (plant.def.height_max or 0) > 1 then return "plant" end
	local name = plant.simple[1]
	local def = node_def(name)
	if PLANT_DRAWTYPES[def.drawtype] then return "plant" end
	for _, g in ipairs({"flora", "plant", "flower", "grass", "sapling"}) do
		if core.get_item_group(name, g) > 0 then return "plant" end
	end
	return "other"
end

local function build_registry()
	plants, plant_names = {}, {}
	local keys = {}
	for key in pairs(core.registered_decorations) do keys[#keys + 1] = key end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	for _, key in ipairs(keys) do
		local def = core.registered_decorations[key]
		local flags = parse_flags(def.flags)
		local floor = not (flags.all_ceilings and not flags.all_floors)
		local simple
		if def.deco_type == "simple" then
			simple = {}
			for _, n in ipairs(to_list(def.decoration)) do
				n = resolve(n)
				if node_def(n) then simple[#simple + 1] = n end
			end
		end
		local usable = floor and ((simple and #simple > 0) or (def.deco_type == "schematic" and def.schematic))
		if usable then
			local base = type(def.name) == "string" and def.name
				or (type(def.schematic) == "string" and def.schematic:match("([^/\\]+)%.mts$"))
				or (simple and simple[1])
				or ("decoration_" .. tostring(key))
			local plant = {
				name = unique_name(base),
				def = def,
				key = key,
				simple = simple,
				flags = flags,
				place_on = to_list(def.place_on),
				biomes = biome_set(def),
				y_min = def.y_min or -31000,
				y_max = def.y_max or 31000,
				offset = def.place_offset_y or 0,
				replacements = replacements_of(def),
			}
			if not simple then
				local schem = load_schem(plant)
				if schem then
					plant.size = schem.size
					plant.kind = (schem.size.x == 1 and schem.size.z == 1) and "plant"
						or schem.size.y >= 5 and "tree" or "shrub"
				end
			else
				plant.kind = simple_kind(plant)
			end
			if plant.kind then
				plants[plant.name] = plant
				plant_names[#plant_names + 1] = plant.name
			end
		end
	end
	table.sort(plant_names)
end

local function registry()
	if not plants then build_registry() end
	return plants, plant_names
end

local function get_plant(name)
	local list = registry()
	if type(name) ~= "string" then util.fail("plant names must be strings") end
	local plant = list[name:trim()]
	if not plant then
		util.fail("unknown plant '%s' (see list_plants)", name)
	end
	return plant
end

---------------------------------------------------------------------------------------------------------------
-- where plants fit

local function grows_on(plant, ground_name)
	for _, p in ipairs(plant.place_on) do
		if p:sub(1, 6) == "group:" then
			if core.get_item_group(ground_name, p:sub(7)) > 0 then return true end
		elseif resolve(p) == ground_name then
			return true
		end
	end
	return false
end

-- biome name at pos, or nil when the mapgen has no biomes (v6)
local function biome_at(pos)
	local data = core.get_biome_data(pos)
	return data and core.get_biome_name(data.biome) or nil
end

local function biome_ok(plant, biome)
	return not plant.biomes or not biome or plant.biomes[biome] == true
end

local function biome_text(plant)
	if not plant.biomes then return "any" end
	local list = {}
	for b in pairs(plant.biomes) do list[#list + 1] = b end
	table.sort(list)
	return table.concat(list, ", ")
end

-- why a plant does not grow at ground (name, y) in biome, or nil
local function misfit(plant, ground_name, y, biome)
	if not biome_ok(plant, biome) then
		return ("grows in biomes %s, not in %s"):format(biome_text(plant), biome)
	end
	if ground_name and not grows_on(plant, ground_name) then
		return ("grows on %s, not on %s"):format(table.concat(plant.place_on, ", "), ground_name)
	end
	if y and (y < plant.y_min or y > plant.y_max) then
		return ("grows between y=%d and y=%d"):format(plant.y_min, plant.y_max)
	end
end

-- leaves and trunks are skipped: a plant goes on the ground below a canopy, not on top of it
local function ground_ok(name)
	local def = node_def(name)
	return name ~= "ignore" and not replaceable(name) and def ~= nil
		and core.get_item_group(name, "leaves") == 0 and core.get_item_group(name, "tree") == 0
end

-- the ground node of the column at pos: below pos when pos is free, above it when pos is inside the ground
local function find_ground(pos)
	core.load_area(vector.offset(pos, 0, -GROUND_SEARCH, 0), vector.offset(pos, 0, GROUND_SEARCH, 0))
	local p = vector.copy(pos)
	local name = core.get_node(p).name
	if ground_ok(name) then
		for _ = 1, GROUND_SEARCH do
			p.y = p.y + 1
			local above = core.get_node(p).name
			if not ground_ok(above) then
				p.y = p.y - 1
				return p, name
			end
			name = above
		end
	else
		for _ = 1, GROUND_SEARCH do
			p.y = p.y - 1
			name = core.get_node(p).name
			if ground_ok(name) then return p, name end
		end
	end
	util.fail("no ground found within %d nodes above or below %s", GROUND_SEARCH, core.pos_to_string(pos))
end

---------------------------------------------------------------------------------------------------------------
-- placement plans: list of {x, y, z, name, param2, force}

local ROTATIONS = {["0"] = 0, ["90"] = 1, ["180"] = 2, ["270"] = 3}

local function pick_rotation(plant, arg)
	if arg == nil or arg == "" then
		arg = plant.def.rotation or "0"
	end
	arg = tostring(arg)
	if arg == "random" then return math.random(0, 3) end
	local rot = ROTATIONS[arg]
	if not rot then util.fail("rotation must be 0, 90, 180, 270 or random") end
	return rot
end

local function chance(prob)
	local p = math.floor((prob or 254) / 2)
	return p >= 127 or (p > 0 and p > math.random(1, 127))
end

local function plan_schematic(plant, ground, rot)
	local schem = load_schem(plant)
	if not schem then util.fail("the schematic of '%s' cannot be read", plant.name) end
	local sx, sy, sz = schem.size.x, schem.size.y, schem.size.z
	local force_all = plant.flags.force_placement == true

	-- bottom corner, as DecoSchematic::generate
	local px, py, pz = ground.x, ground.y, ground.z
	if plant.flags.place_center_y then
		py = py - math.floor((sy - 1) / 2)
	else
		py = py + plant.offset
	end
	local turned = rot == 1 or rot == 3
	if plant.flags.place_center_x then
		if turned then pz = pz - math.floor((sx - 1) / 2) else px = px - math.floor((sx - 1) / 2) end
	end
	if plant.flags.place_center_z then
		if turned then px = px - math.floor((sz - 1) / 2) else pz = pz - math.floor((sz - 1) / 2) end
	end

	local slice_prob = {}
	for _, s in ipairs(schem.yslice_prob or {}) do slice_prob[s.ypos] = s.prob end

	local list = {}
	local ymap = py
	for y = 0, sy - 1 do
		if chance(slice_prob[y]) then
			for z = 0, sz - 1 do
				for x = 0, sx - 1 do
					local n = schem.data[1 + x + y * sx + z * sx * sy]
					local name = n and resolve(plant.replacements[n.name] or n.name)
					if name and name ~= "ignore" and (n.prob or 254) > 0 and node_def(name) then
						if chance(n.prob) then
							local dx, dz
							if rot == 0 then dx, dz = x, z
							elseif rot == 1 then dx, dz = z, sx - 1 - x
							elseif rot == 2 then dx, dz = sx - 1 - x, sz - 1 - z
							else dx, dz = sz - 1 - z, x end
							list[#list + 1] = {
								x = px + dx, y = ymap, z = pz + dz, name = name,
								param2 = rotate_param2(name, n.param2 or 0, rot),
								force = force_all or n.force_place == true,
							}
						end
					end
				end
			end
			ymap = ymap + 1
		end
	end
	return list
end

local function plan_simple(plant, ground)
	local def = plant.def
	local name = plant.simple[math.random(1, #plant.simple)]
	local height = def.height or 1
	if (def.height_max or 0) > 0 then height = math.random(height, math.max(height, def.height_max)) end
	local param2 = def.param2 or 0
	if (def.param2_max or 0) > 0 then param2 = math.random(param2, math.max(param2, def.param2_max)) end
	local list = {}
	local force = plant.flags.force_placement == true
	for i = 1, height do
		-- stops at the first blocked node, like DecoSimple::generate
		list[i] = {x = ground.x, y = ground.y + plant.offset + i, z = ground.z, name = name, param2 = param2,
			force = force, stop = true}
	end
	return list
end

-- footprint radius used for the default spacing between plants
local function radius(plant)
	if not plant.size then return 0 end
	return math.floor(math.max(plant.size.x, plant.size.z) / 2)
end

-- writes one plan; adds the counts to totals
local function write_plan(playername, list, undo_entry, tracker, totals)
	if #list == 0 then return end
	local minp = {x = list[1].x, y = list[1].y, z = list[1].z}
	local maxp = {x = minp.x, y = minp.y, z = minp.z}
	local by_pos = {}
	for _, n in ipairs(list) do
		minp.x, minp.y, minp.z = math.min(minp.x, n.x), math.min(minp.y, n.y), math.min(minp.z, n.z)
		maxp.x, maxp.y, maxp.z = math.max(maxp.x, n.x), math.max(maxp.y, n.y), math.max(maxp.z, n.z)
		by_pos[core.hash_node_position(n)] = n
	end
	local blocked = false -- columns of simple plants stop at the first non-replaceable node
	local res = llm.vm.write(playername, minp, maxp, function(x, y, z, cid)
		local n = by_pos[core.hash_node_position({x = x, y = y, z = z})]
		if not n or (n.stop and blocked) then return nil end
		if not n.force and not replaceable_cid(cid) then
			if n.stop then blocked = true end
			return nil
		end
		return n.name, n.param2
	end, {undo = undo_entry, tracker = tracker, label = "place_plant"})
	for _, k in ipairs({"changed", "skipped_protected", "skipped_unloaded", "skipped_outside_task_area"}) do
		if res[k] then totals[k] = (totals[k] or 0) + res[k] end
	end
	totals.task_area = res.task_area or totals.task_area
	totals.minp = totals.minp and vector.sort(totals.minp, minp) or vector.new(minp.x, minp.y, minp.z)
	totals.maxp = totals.maxp and select(2, vector.sort(totals.maxp, maxp)) or vector.new(maxp.x, maxp.y, maxp.z)
	return res
end

local function plan(plant, ground, rot_arg)
	if plant.simple then return plan_simple(plant, ground), nil end
	local rot = pick_rotation(plant, rot_arg)
	return plan_schematic(plant, ground, rot), rot * 90
end

---------------------------------------------------------------------------------------------------------------
-- candidate pools

local function names_arg(v)
	if v == nil then return nil end
	if type(v) == "string" then v = {v} end
	if type(v) ~= "table" or #v == 0 then util.fail("'name' must be a plant name or a list of names") end
	local list = {}
	for i, n in ipairs(v) do list[i] = get_plant(n) end
	return list
end

local KINDS = {tree = true, shrub = true, plant = true, other = true}

local function kind_arg(v)
	if v == nil or v == "" then return nil end
	if not KINDS[v] then util.fail("kind must be tree, shrub, plant or other") end
	return v
end

-- plants of a kind (nil: all)
local function pool_of_kind(kind)
	local all, names = registry()
	local list = {}
	for _, name in ipairs(names) do
		if not kind or all[name].kind == kind then list[#list + 1] = all[name] end
	end
	return list
end

-- how common a decoration is: its fill_ratio or the peak of its noise (offset + scale)
local function density(plant)
	if plant.density == nil then
		local def, d = plant.def, nil
		if tonumber(def.fill_ratio) then
			d = tonumber(def.fill_ratio)
		elseif type(def.noise_params) == "table" then
			d = (tonumber(def.noise_params.offset) or 0) + math.abs(tonumber(def.noise_params.scale) or 0)
		end
		plant.density = math.max(d or 0.01, 0.0001)
	end
	return plant.density
end

-- a random plant of the list; weighted = as common as the mapgen makes them
local function choose(list, weighted)
	if #list == 0 then return nil end
	if not weighted then return list[math.random(1, #list)] end
	local total = 0
	for _, p in ipairs(list) do total = total + density(p) end
	local r = math.random() * total
	for _, p in ipairs(list) do
		r = r - density(p)
		if r <= 0 then return p end
	end
	return list[#list]
end

---------------------------------------------------------------------------------------------------------------
-- tools

local function summary(plant)
	local size = plant.size and ("%dx%dx%d"):format(plant.size.x, plant.size.y, plant.size.z)
		or (plant.def.height_max and plant.def.height_max > 1
			and ("1-%d high"):format(plant.def.height_max) or "1 node")
	return ("%s %s: %s; on %s"):format(plant.kind, size, main_nodes(plant), table.concat(plant.place_on, ", "))
end

llm.register_tool("list_plants", {
	description = "List the trees, shrubs and plants the game's mapgen grows (its decorations), for place_plant. "
		.. "By default only those that grow in the biome at pos (default: the player's position); all=true "
		.. "lists every plant with its biomes. Kinds: " .. KIND_DESC .. ".",
	parameters = {
		type = "object",
		properties = {
			pos = S.pos("a position in the column to check (default: the player's position)"),
			kind = {type = "string", enum = {"tree", "shrub", "plant", "other"}},
			filter = {type = "string", description = "only names or nodes containing this text (case ignored)"},
			all = {type = "boolean", description = "list plants of every biome, not only the one at pos"},
		},
	},
	func = function(playername, args)
		local pos = args.pos and util.pos(args.pos) or util.round_pos(util.get_player(playername):get_pos())
		local kind = kind_arg(args.kind)
		local filter = type(args.filter) == "string" and args.filter:lower() or nil
		local ok_ground, ground, ground_name = pcall(find_ground, pos)
		if not ok_ground then ground = pos end
		local biome = biome_at(ground)
		local res = {
			biome = biome or "none (this mapgen has no biomes: every plant fits)",
			ground = ok_ground and ("%s at %s"):format(ground_name, core.pos_to_string(ground)) or nil,
			plants = {},
		}
		local listed, more = 0, 0
		for _, plant in ipairs(pool_of_kind(kind)) do
			local text = summary(plant)
			local fits = biome_ok(plant, biome)
			if (fits or args.all == true)
					and (not filter or (plant.name .. " " .. text):lower():find(filter, 1, true)) then
				if listed >= MAX_LISTED then
					more = more + 1
				else
					if args.all == true then
						text = text .. "; biomes " .. biome_text(plant) .. (fits and " (fits here)" or "")
					elseif ok_ground and not grows_on(plant, ground_name) then
						text = text .. " (not on " .. ground_name .. ")"
					end
					res.plants[plant.name] = text
					listed = listed + 1
				end
			end
		end
		if more > 0 then res.more = more .. " more, narrow with kind or filter" end
		if listed == 0 then
			res.plants = nil
			res.note = "no plants" .. (kind and " of kind " .. kind or "") .. " grow here; all=true lists the "
				.. "others"
		end
		return res
	end,
})

-- ground positions in the box: the top non-replaceable node of each column with free space above it
local function surface_candidates(minp, maxp)
	local manip = core.get_voxel_manip()
	local e1, e2 = manip:read_from_map(minp, vector.offset(maxp, 0, 1, 0))
	local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
	local data = manip:get_data()
	local ignore = core.CONTENT_IGNORE
	local list = {}
	for z = minp.z, maxp.z do
		for x = minp.x, maxp.x do
			for y = maxp.y, minp.y, -1 do
				local cid = data[area:index(x, y, z)]
				if cid ~= ignore and not replaceable_cid(cid) then
					if replaceable_cid(data[area:index(x, y + 1, z)]) then
						list[#list + 1] = {x = x, y = y, z = z, name = core.get_name_from_content_id(cid)}
					end
					break
				end
			end
		end
	end
	return list
end

local function shuffle(list)
	for i = #list, 2, -1 do
		local j = math.random(1, i)
		list[i], list[j] = list[j], list[i]
	end
end

local function add_warning(res, msg)
	res.warnings = res.warnings or {}
	if #res.warnings < 10 and table.indexof(res.warnings, msg) < 0 then res.warnings[#res.warnings + 1] = msg end
end

local function finish(res, totals)
	res.changed = totals.changed or 0
	for _, k in ipairs({"skipped_protected", "skipped_unloaded", "skipped_outside_task_area", "task_area"}) do
		res[k] = totals[k]
	end
	if totals.minp then
		res.minp, res.maxp = util.pos_table(totals.minp), util.pos_table(totals.maxp)
	end
	return res
end

local function place_one(playername, args, names, kind)
	local ground, ground_name = find_ground(util.pos(args.pos))
	local biome = biome_at(ground)
	local plant
	if names then
		plant = choose(names)
	else
		local fitting = {}
		for _, p in ipairs(pool_of_kind(kind)) do
			if not misfit(p, ground_name, ground.y, biome) then fitting[#fitting + 1] = p end
		end
		plant = choose(fitting, true)
		if not plant then
			util.fail("no %s grows on %s in biome %s; give a name (list_plants all=true)", kind or "plant",
				ground_name, biome or "none")
		end
	end
	local entry, tracker, totals = llm.undo.begin(playername, "place_plant " .. plant.name),
		llm.rotation.tracker(), {}
	local list, rotation = plan(plant, ground, args.rotation)
	write_plan(playername, list, entry, tracker, totals)
	llm.undo.commit(entry)
	local res = {placed = plant.name, ground = util.pos_table(ground), ground_node = ground_name,
		biome = biome, rotation = rotation}
	local why = misfit(plant, ground_name, ground.y, biome)
	if why then add_warning(res, plant.name .. " " .. why .. " (placed anyway)") end
	return finish(res, totals)
end

local function place_area(playername, args, names, kind)
	local minp, maxp = vector.sort(util.pos(args.pos1, "pos1"), util.pos(args.pos2, "pos2"))
	if maxp.x - minp.x + 1 > MAX_AREA_XZ or maxp.z - minp.z + 1 > MAX_AREA_XZ then
		util.fail("area too large: at most %d nodes along x and z per call", MAX_AREA_XZ)
	end
	if maxp.y - minp.y + 1 > MAX_AREA_Y then
		util.fail("y range too large: at most %d (it is searched for the ground)", MAX_AREA_Y)
	end
	local count = util.int(args.count, "count", nil, 1, MAX_COUNT)
	local spacing = args.spacing ~= nil and util.int(args.spacing, "spacing", nil, 1, 32) or nil
	local pool = names or pool_of_kind(kind)
	if #pool == 0 then util.fail("no plants of kind %s in this game", kind) end

	local candidates = surface_candidates(minp, maxp)
	if #candidates == 0 then util.fail("no free ground between y=%d and y=%d in the area", minp.y, maxp.y) end
	shuffle(candidates)

	local res = {placed = 0, counts = {}}
	local placed = {} -- {x, z, r}
	local entry, tracker, totals = llm.undo.begin(playername, "place_plant"), llm.rotation.tracker(), {}
	local biome_cache = {}
	local misfits = 0
	for _, c in ipairs(candidates) do
		if res.placed >= count then break end
		local key = c.x .. "," .. c.z
		local biome = biome_cache[key]
		if biome == nil then
			biome = biome_at(c) or false
			biome_cache[key] = biome
		end
		biome = biome or nil
		-- named plants: those that grow on this ground (biome only warned about); else: ground and biome
		local fitting = {}
		for _, p in ipairs(pool) do
			if names then
				if grows_on(p, c.name) then fitting[#fitting + 1] = p end
			elseif not misfit(p, c.name, c.y, biome) then
				fitting[#fitting + 1] = p
			end
		end
		local plant = choose(fitting, not names)
		if plant then
			local r = spacing or radius(plant) + 1
			local free = true
			for _, o in ipairs(placed) do
				local need = spacing or math.max(r, o.r)
				local dx, dz = o.x - c.x, o.z - c.z
				if dx * dx + dz * dz < need * need then free = false break end
			end
			if free then
				local list = plan(plant, c, args.rotation)
				write_plan(playername, list, entry, tracker, totals)
				placed[#placed + 1] = {x = c.x, z = c.z, r = r}
				res.placed = res.placed + 1
				res.counts[plant.name] = (res.counts[plant.name] or 0) + 1
				if names and not biome_ok(plant, biome) then
					misfits = misfits + 1
					add_warning(res, ("%s grows in biomes %s, not in %s"):format(plant.name, biome_text(plant),
						biome))
				end
			end
		end
	end
	llm.undo.commit(entry)
	if misfits > 0 then res.outside_their_biome = misfits end
	if res.placed < count then
		res.note = ("only %d of %d fit: too little ground they grow on (%s) or spacing too large"):format(
			res.placed, count, names and "check place_on in list_plants" or "biome and ground filter")
	end
	if res.placed == 0 then res.counts = nil end
	return finish(res, totals)
end

llm.register_tool("place_plant", {
	description = "Plant trees, shrubs and plants the way the game's mapgen grows them (see list_plants), on the "
		.. "ground. Either one at pos (the ground is searched up or down from it) or 'count' of them scattered "
		.. "over the free ground of the box pos1..pos2 (the box's y range is searched for the ground). Without "
		.. "'name' it picks plants of 'kind' that grow in the local biome on that ground; named plants are "
		.. "placed anyway, with a warning when they are out of their biome. Plants fill only air and soft nodes "
		.. "(grass, snow), never walls. Undoable.",
	parameters = {
		type = "object",
		properties = {
			name = {
				description = "plant name from list_plants, or a list to choose from at random",
				anyOf = {{type = "string"}, {type = "array", items = {type = "string"}}},
			},
			kind = {type = "string", enum = {"tree", "shrub", "plant", "other"},
				description = "without name: " .. KIND_DESC},
			pos = S.pos("single plant: a position in its column, on or just above the ground"),
			pos1 = S.pos("scatter box corner 1"), pos2 = S.pos("scatter box corner 2"),
			count = {type = "integer", description = "scatter: how many (max " .. MAX_COUNT .. ")"},
			spacing = {type = "integer", description = "scatter: minimum distance between plants "
				.. "(default: half their width + 1)"},
			rotation = {type = "string", enum = {"0", "90", "180", "270", "random"},
				description = "default: as the game grows it (usually random)"},
		},
	},
	func = function(playername, args)
		local names = names_arg(args.name)
		local kind = kind_arg(args.kind)
		if not names and not kind then util.fail("give 'name' (see list_plants) or 'kind'") end
		if args.pos1 or args.pos2 then
			if not (args.pos1 and args.pos2) then util.fail("scatter needs both pos1 and pos2") end
			return place_area(playername, args, names, kind)
		end
		if not args.pos then util.fail("give 'pos' for one plant or pos1, pos2 and count to scatter them") end
		return place_one(playername, args, names, kind)
	end,
})
