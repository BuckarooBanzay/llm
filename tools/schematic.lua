-- Save and load WorldEdit schematics (<worldpath>/schems/<name>.we, shared with //save and //load).
-- Loading goes through llm.vm.write, so it respects protection, undo, the subtask area and llm.max_volume.
if not core.get_modpath("worldedit") then return end

local util = llm.util
local S = llm.schema

local DIR = core.get_worldpath() .. "/schems"
local MAX_LISTED = 200
local MAX_NAMES = 40

local name_schema = {type = "string", description = "schematic name without the .we extension"}

-- file path for a schematic name; refuses anything that could leave the schems folder
local function schem_path(name)
	if type(name) ~= "string" then util.fail("'name' must be a string") end
	name = name:trim():gsub("%.we$", "")
	if name == "" or #name > 64 or name:find("[/\\%c]") or name:find("%.%.") or name:sub(1, 1) == "." then
		util.fail("invalid schematic name '%s' (use letters, digits, '_' and '-')", name)
	end
	return DIR .. "/" .. name .. ".we", name
end

local function read_file(path, name)
	local f = io.open(path, "rb")
	if not f then util.fail("schematic '%s' not found (see list_schematics)", name) end
	local data = f:read("*a")
	f:close()
	return data
end

-- parses WorldEdit data into a node list {x, y, z, name, param1, param2, meta} (offsets from the origin).
-- WorldEdit keeps its parser local; worldedit.allocate hands the parsed list to the public
-- worldedit.allocate_with_nodes, where it is picked up (this supports every .we format version)
local function parse(data, name)
	if not worldedit.read_header(data) then
		util.fail("'%s' is not a WorldEdit schematic", name)
	end
	local nodes
	local orig = worldedit.allocate_with_nodes
	worldedit.allocate_with_nodes = function(origin, list) -- luacheck: ignore 122
		nodes = list
		return orig(origin, list)
	end
	local ok, err = pcall(worldedit.allocate, {x = 0, y = 0, z = 0}, data)
	worldedit.allocate_with_nodes = orig -- luacheck: ignore 122
	if not ok then util.fail("could not read schematic '%s': %s", name, tostring(err)) end
	if not nodes or #nodes == 0 then util.fail("schematic '%s' is empty or unreadable", name) end
	return nodes
end

local function load(name)
	local path
	path, name = schem_path(name)
	return parse(read_file(path, name), name), name
end

-- node name as registered here (aliases resolved), or nil for unknown nodes
local resolved = {}
local function resolve(name)
	local r = resolved[name]
	if r == nil then
		r = core.registered_aliases[name] or name
		if r ~= "air" and not core.registered_nodes[r] then r = false end
		resolved[name] = r
	end
	return r or nil
end

-- bounds of the node offsets, node counts by name and the unknown node names
local function summarize(nodes)
	local minp = {x = math.huge, y = math.huge, z = math.huge}
	local maxp = {x = -math.huge, y = -math.huge, z = -math.huge}
	local counts, unknown, with_meta = {}, {}, 0
	for _, n in ipairs(nodes) do
		minp.x, minp.y, minp.z = math.min(minp.x, n.x), math.min(minp.y, n.y), math.min(minp.z, n.z)
		maxp.x, maxp.y, maxp.z = math.max(maxp.x, n.x), math.max(maxp.y, n.y), math.max(maxp.z, n.z)
		counts[n.name] = (counts[n.name] or 0) + 1
		if not resolve(n.name) then unknown[n.name] = (unknown[n.name] or 0) + 1 end
		if n.meta then with_meta = with_meta + 1 end
	end
	-- the saved box starts at offset 0 (WorldEdit stores offsets from its minimum corner)
	local box_min = {x = math.min(0, minp.x), y = math.min(0, minp.y), z = math.min(0, minp.z)}
	return {minp = minp, maxp = maxp, box_min = box_min, counts = counts, unknown = next(unknown) and unknown,
		with_meta = with_meta}
end

local function size_of(minp, maxp)
	return util.pos_table(vector.add(vector.subtract(maxp, minp), 1))
end

-- the most frequent node names (at most MAX_NAMES)
local function top_counts(counts)
	local names = {}
	for name in pairs(counts) do names[#names + 1] = name end
	table.sort(names, function(a, b) return counts[a] > counts[b] end)
	local out = {}
	for i, name in ipairs(names) do
		if i > MAX_NAMES then
			out["..."] = ("%d more node types"):format(#names - MAX_NAMES)
			break
		end
		out[name] = counts[name]
	end
	return out
end

llm.register_tool("list_schematics", {
	description = "List the saved WorldEdit schematics (world folder schems/, shared with //save and //load).",
	parameters = {
		type = "object",
		properties = {
			filter = {type = "string", description = "only names containing this text (case ignored)"},
		},
	},
	func = function(_, args)
		local filter = type(args.filter) == "string" and args.filter:lower() or nil
		local list = {}
		for _, file in ipairs(core.get_dir_list(DIR, false) or {}) do
			local name = file:match("^(.+)%.we$")
			if name and (not filter or name:lower():find(filter, 1, true)) then
				list[#list + 1] = name
			end
		end
		table.sort(list)
		if #list == 0 then return filter and "no schematics match" or "no schematics saved" end
		local res = {schematics = {}}
		for i, name in ipairs(list) do
			if i > MAX_LISTED then
				res.more = #list - MAX_LISTED
				break
			end
			res.schematics[i] = name
		end
		return res
	end,
})

llm.register_tool("inspect_schematic", {
	description = "Describe a saved schematic before loading it: its size (x, y, z), node count, the nodes it "
		.. "contains and node names unknown on this server (skipped when loading).",
	parameters = {
		type = "object",
		properties = {name = name_schema},
		required = {"name"},
	},
	func = function(_, args)
		local nodes, name = load(args.name)
		local sum = summarize(nodes)
		return {
			name = name,
			size = size_of(sum.box_min, sum.maxp),
			nodes = #nodes,
			nodes_with_metadata = sum.with_meta > 0 and sum.with_meta or nil,
			node_counts = top_counts(sum.counts),
			unknown_nodes = sum.unknown,
			note = "air is not stored: loading leaves the existing nodes in empty cells unless clear=true",
		}
	end,
})

llm.register_tool("save_schematic", {
	description = "Save a box (inclusive corners) as a WorldEdit schematic for load_schematic (and //load). "
		.. "Air is not stored. Use it for parts built once and placed several times.",
	privs = {worldedit = true},
	parameters = {
		type = "object",
		properties = {
			name = name_schema,
			pos1 = S.pos("corner 1"), pos2 = S.pos("corner 2"),
			overwrite = {type = "boolean", description = "replace an existing schematic of that name"},
		},
		required = {"name", "pos1", "pos2"},
	},
	func = function(_, args)
		local path, name = schem_path(args.name)
		local minp, maxp = vector.sort(util.pos(args.pos1, "pos1"), util.pos(args.pos2, "pos2"))
		local volume, max_volume = util.volume(minp, maxp), llm.config().max_volume
		if volume > max_volume then
			util.fail("area too large: %d nodes (max %d)", volume, max_volume)
		end
		if args.overwrite ~= true then
			local f = io.open(path, "rb")
			if f then
				f:close()
				util.fail("schematic '%s' exists: pick another name or set overwrite=true", name)
			end
		end
		local data, count = worldedit.serialize(minp, maxp)
		if count == 0 then util.fail("the box contains only air, nothing to save") end
		core.mkdir(DIR)
		if not core.safe_file_write(path, data) then util.fail("could not write %s.we", name) end
		return {saved = name, nodes = count, size = size_of(minp, maxp), minp = util.pos_table(minp),
			maxp = util.pos_table(maxp)}
	end,
})

llm.register_tool("load_schematic", {
	description = "Place a saved schematic with its minimum corner at pos (as saved, no rotation). Respects "
		.. "protection and is undoable (node metadata is restored from the schematic but not by undo). Air is not "
		.. "stored: existing nodes stay in empty cells unless clear=true. Check the size with inspect_schematic "
		.. "first.",
	parameters = {
		type = "object",
		properties = {
			name = name_schema,
			pos = S.pos("minimum corner of the saved box"),
			clear = {type = "boolean", description = "replace the empty cells of the box with air"},
		},
		required = {"name", "pos"},
	},
	func = function(playername, args)
		local nodes, name = load(args.name)
		local origin = util.pos(args.pos)
		local sum = summarize(nodes)
		-- without clear only the nodes' bounds are written
		local first = args.clear == true and sum.box_min or sum.minp
		local minp, maxp = vector.add(origin, first), vector.add(origin, sum.maxp)

		local grid, metas, skipped = {}, {}, 0
		for _, n in ipairs(nodes) do
			local nname = resolve(n.name)
			if nname then
				local p = vector.add(origin, n)
				grid[core.hash_node_position(p)] = {nname, n.param2 or 0}
				if n.meta then metas[#metas + 1] = {pos = p, name = nname, meta = n.meta} end
			else
				skipped = skipped + 1
			end
		end

		local clear, pos = args.clear == true, vector.new(0, 0, 0)
		local res = llm.vm.write(playername, minp, maxp, function(x, y, z)
			pos.x, pos.y, pos.z = x, y, z
			local n = grid[core.hash_node_position(pos)]
			if n then return n[1], n[2] end
			if clear then return "air" end
		end, {label = "load_schematic " .. name, tracker = llm.rotation.tracker()})

		-- metadata where the node was placed (not where protection or the subtask area kept it out)
		local task_area, meta_set = util.task_area(), 0
		for _, m in ipairs(metas) do
			local p = m.pos
			if core.get_node(p).name == m.name and not core.is_protected(p, playername)
					and (not task_area or util.in_area(task_area, p.x, p.y, p.z)) then
				core.get_meta(p):from_table(m.meta)
				meta_set = meta_set + 1
			end
		end

		res.loaded = name
		res.size = size_of(sum.box_min, sum.maxp)
		if meta_set > 0 then res.metadata_restored = meta_set end
		if sum.unknown then
			res.skipped_unknown = skipped
			res.unknown_nodes = sum.unknown
		end
		return res
	end,
})
