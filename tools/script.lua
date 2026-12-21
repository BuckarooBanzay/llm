-- Sandboxed build scripts: model-written Lua that can only plan node placements.
-- Nothing touches the world while the script runs; all placements are buffered and written in one
-- undoable step when it finishes. On error nothing is built.
local util = llm.util

local MAX_OUTPUT = 4000
local MAX_CODE = 64 * 1024
local MAX_STRING = 64 * 1024        -- limit for string.rep / table.concat results
local MAX_UNPACK = 1024
local MAX_MEMORY_KB = 128 * 1024    -- Lua heap growth allowed while the script runs
local HOOK_INTERVAL = 32            -- VM instructions between limit checks
local CHUNK = 32                    -- commit in mapblock aligned chunks of this size
local LIMIT = 31000

local function hash(x, y, z)
	return (z + 32768) * 4294967296 + (y + 32768) * 65536 + (x + 32768)
end

local function unhash(h)
	local x = h % 65536
	local y = math.floor(h / 65536) % 65536
	local z = math.floor(h / 4294967296)
	return x - 32768, y - 32768, z - 32768
end

-- shallow copy of a library table, without the listed keys
local function copy_lib(lib, exclude)
	local t = {}
	for k, v in pairs(lib) do
		if not (exclude and exclude[k]) then t[k] = v end
	end
	return t
end

local surface_cache = {}
local function is_surface(name)
	local s = surface_cache[name]
	if s == nil then
		local def = core.registered_nodes[name]
		s = def and (def.walkable or def.liquidtype ~= "none") or false
		surface_cache[name] = s
	end
	return s
end

-- Build the sandbox environment for one run. ctx holds the planned nodes.
local function make_env(ctx)
	local o = ctx.origin
	local env = {}

	local function num(v, what)
		if type(v) == "string" then v = tonumber(v) end
		if type(v) ~= "number" or v ~= v then
			error(("'%s' must be a number, got %s"):format(what, type(v)), 3)
		end
		return math.floor(v + 0.5)
	end

	local function coord(x, y, z)
		x, y, z = num(x, "x"), num(y, "y"), num(z, "z")
		x, y, z = x + o.x, y + o.y, z + o.z
		if math.abs(x) > LIMIT or math.abs(y) > LIMIT or math.abs(z) > LIMIT then
			error(("position (%d,%d,%d) is outside the world"):format(x, y, z), 3)
		end
		return x, y, z
	end

	local function box_coords(x1, y1, z1, x2, y2, z2)
		local ax, ay, az = coord(x1, y1, z1)
		local bx, by, bz = coord(x2, y2, z2)
		if bx < ax then ax, bx = bx, ax end
		if by < ay then ay, by = by, ay end
		if bz < az then az, bz = bz, az end
		local volume = (bx - ax + 1) * (by - ay + 1) * (bz - az + 1)
		if volume > ctx.max_nodes then
			error(("box of %d nodes is larger than the script limit of %d"):format(volume, ctx.max_nodes), 3)
		end
		return ax, ay, az, bx, by, bz
	end

	local function resolve(name)
		local r = ctx.resolved[name]
		if r then return r end
		local ok, res = pcall(util.build_node, name)
		if not ok then
			if tostring(res):find("place_item", 1, true) then
				res = res .. " (in a script: place(x, y, z, item, facing))"
			end
			error(res, 3)
		end
		ctx.resolved[name] = res
		return res
	end

	-- param2 argument: number, facing string ("north") or table {facing, climbs, along, upside_down, axis,
	-- attach, param2}. Returns name (torches: wall/ceiling variant), param2, auto (attachment still to pick)
	local function p2arg(v, name)
		local spec
		if v == nil then
			spec = {}
		elseif type(v) == "string" and not tonumber(v) then
			spec = {facing = v}
		elseif type(v) == "table" then
			spec = v
		else
			local n = num(v, "param2")
			if n < 0 or n > 255 then error("'param2' must be 0..255", 3) end
			spec = {param2 = n}
		end
		local ok, n2, p2, auto = pcall(llm.rotation.resolve, name, spec, ctx.notes)
		if not ok then error(n2, 3) end
		return n2, p2, auto
	end

	-- world coordinates, validated name
	local function plot(x, y, z, name, param2, auto)
		local h = hash(x, y, z)
		if ctx.names[h] == nil then
			ctx.count = ctx.count + 1
			if ctx.count > ctx.max_nodes then
				error(("node limit exceeded (max %d nodes per script)"):format(ctx.max_nodes), 0)
			end
			local b = ctx.bounds
			if x < b.minx then b.minx = x end
			if y < b.miny then b.miny = y end
			if z < b.minz then b.minz = z end
			if x > b.maxx then b.maxx = x end
			if y > b.maxy then b.maxy = y end
			if z > b.maxz then b.maxz = z end
		end
		ctx.names[h] = name
		ctx.param2[h] = param2
		ctx.auto[h] = auto
	end

	function env.set(x, y, z, name, param2)
		x, y, z = coord(x, y, z)
		plot(x, y, z, p2arg(param2, resolve(name)))
	end

	local function fill(x1, y1, z1, x2, y2, z2, mode, name, param2, auto)
		for z = z1, z2 do
			for y = y1, y2 do
				for x = x1, x2 do
					local edge_x, edge_z = x == x1 or x == x2, z == z1 or z == z2
					if mode == nil
						or (mode == "walls" and (edge_x or edge_z))
						or (mode == "box" and (edge_x or edge_z or y == y1 or y == y2)) then
						plot(x, y, z, name, param2, auto)
					end
				end
			end
		end
	end

	-- doors, beds and other multi-node items: placed through place_item after all nodes are written; the
	-- position is planned as air so the item has room
	function env.place(x, y, z, item, facing, color)
		x, y, z = coord(x, y, z)
		local ok, name = pcall(llm.place.item_name, item, "item")
		if not ok then
			error(tostring(name):gsub("with place_item %(name=(.-)%)", "with place(x, y, z, \"%1\", facing)"), 2)
		end
		if facing ~= nil then
			local ok2, f = pcall(llm.rotation.parse_dir_name, facing, "facing")
			if not ok2 then error(f, 2) end
			facing = f
		end
		if #ctx.items >= llm.place.MAX_ITEMS then
			error(("too many place() calls (max %d per script)"):format(llm.place.MAX_ITEMS), 2)
		end
		if color ~= nil then
			local ok3, err = pcall(llm.color.resolve, name, color)
			if not ok3 then error(err, 2) end
		end
		plot(x, y, z, "air", 0)
		ctx.items[#ctx.items + 1] = {pos = vector.new(x, y, z), name = name, facing = facing, color = color}
	end

	function env.fill(x1, y1, z1, x2, y2, z2, name, param2)
		local ax, ay, az, bx, by, bz = box_coords(x1, y1, z1, x2, y2, z2)
		fill(ax, ay, az, bx, by, bz, nil, p2arg(param2, resolve(name)))
	end

	function env.box(x1, y1, z1, x2, y2, z2, name, param2)
		local ax, ay, az, bx, by, bz = box_coords(x1, y1, z1, x2, y2, z2)
		fill(ax, ay, az, bx, by, bz, "box", p2arg(param2, resolve(name)))
	end

	function env.walls(x1, y1, z1, x2, y2, z2, name, param2)
		local ax, ay, az, bx, by, bz = box_coords(x1, y1, z1, x2, y2, z2)
		fill(ax, ay, az, bx, by, bz, "walls", p2arg(param2, resolve(name)))
	end

	function env.clear(x1, y1, z1, x2, y2, z2)
		local ax, ay, az, bx, by, bz = box_coords(x1, y1, z1, x2, y2, z2)
		fill(ax, ay, az, bx, by, bz, nil, "air", 0)
	end

	function env.line(x1, y1, z1, x2, y2, z2, name, param2)
		local ax, ay, az = coord(x1, y1, z1)
		local bx, by, bz = coord(x2, y2, z2)
		local auto
		name, param2, auto = p2arg(param2, resolve(name))
		for _, p in ipairs(util.bresenham(vector.new(ax, ay, az), vector.new(bx, by, bz))) do
			plot(p.x, p.y, p.z, name, param2, auto)
		end
	end

	function env.sphere(cx, cy, cz, r, name, hollow)
		cx, cy, cz = coord(cx, cy, cz)
		r = num(r, "radius")
		if r < 0 or r > 100 then error("'radius' must be 0..100", 2) end
		name = resolve(name)
		local outer, inner = (r + 0.5) ^ 2, (r - 0.5) ^ 2
		for z = -r, r do
			for y = -r, r do
				for x = -r, r do
					local d2 = x * x + y * y + z * z
					if d2 <= outer and (not hollow or d2 > inner) then
						plot(cx + x, cy + y, cz + z, name, 0)
					end
				end
			end
		end
	end

	function env.cylinder(bx, by, bz, r, height, name, hollow)
		bx, by, bz = coord(bx, by, bz)
		r, height = num(r, "radius"), num(height, "height")
		if r < 0 or r > 100 then error("'radius' must be 0..100", 2) end
		if height < 1 or height > 256 then error("'height' must be 1..256", 2) end
		name = resolve(name)
		local outer, inner = (r + 0.5) ^ 2, (r - 0.5) ^ 2
		for y = by, by + height - 1 do
			for z = -r, r do
				for x = -r, r do
					local d2 = x * x + z * z
					if d2 <= outer and (not hollow or r == 0 or d2 > inner) then
						plot(bx + x, y, bz + z, name, 0)
					end
				end
			end
		end
	end

	-- planned node if any, otherwise the node in the world ("ignore" if not loaded)
	function env.get(x, y, z)
		x, y, z = coord(x, y, z)
		local h = hash(x, y, z)
		if ctx.names[h] then
			return ctx.names[h], ctx.param2[h]
		end
		local node = core.get_node_or_nil({x = x, y = y, z = z})
		if not node then
			core.load_area({x = x, y = y, z = z})
			node = core.get_node({x = x, y = y, z = z})
		end
		return node.name, node.param2
	end

	-- y (local) of the highest solid or liquid node in the column, searched in the world only
	function env.ground(x, z, y_min, y_max)
		local wx, _, wz = coord(x, 0, z)
		y_min = y_min == nil and -32 or num(y_min, "y_min")
		y_max = y_max == nil and 32 or num(y_max, "y_max")
		if y_max < y_min then y_min, y_max = y_max, y_min end
		if y_max - y_min > 256 then error("y range too large (max 256)", 2) end
		local p1 = {x = wx, y = o.y + y_min, z = wz}
		local p2 = {x = wx, y = o.y + y_max, z = wz}
		core.load_area(p1, p2)
		local p = {x = wx, y = 0, z = wz}
		for y = p2.y, p1.y, -1 do
			p.y = y
			local name = core.get_node(p).name
			if is_surface(name) then
				return y - o.y, name
			end
		end
	end

	-- resolved node name, or nil if no such node exists
	function env.exists(name)
		if type(name) ~= "string" then return nil end
		local ok, res = pcall(util.node_name, name)
		return ok and res or nil
	end

	function env.print(...)
		local parts = {}
		for i = 1, select("#", ...) do
			parts[i] = tostring((select(i, ...)))
		end
		local line = table.concat(parts, "\t")
		ctx.outlen = ctx.outlen + #line + 1
		if ctx.outlen <= MAX_OUTPUT then
			ctx.output[#ctx.output + 1] = line
		else
			ctx.truncated = true
		end
	end

	env.origin = {x = o.x, y = o.y, z = o.z}
	if ctx.player_pos then
		local p = ctx.player_pos
		env.player = {x = p.x - o.x, y = p.y - o.y, z = p.z - o.z}
	end

	-- standard library subset
	for _, k in ipairs({"assert", "error", "ipairs", "next", "pairs", "rawequal", "rawget",
			"rawset", "select", "setmetatable", "tonumber", "tostring", "type"}) do
		env[k] = _G[k]
	end
	env.unpack = function(t, i, j)
		i = i or 1
		j = j or #t
		if j - i + 1 > MAX_UNPACK then error("unpack: too many values", 2) end
		return unpack(t, i, j)
	end
	env.math = copy_lib(math)
	env.string = ctx.safe_string
	env.table = copy_lib(table)
	env.table.unpack = env.unpack
	env.table.concat = function(t, sep, i, j)
		i = i or 1
		j = j or #t
		local len = 0
		local seplen = sep and #tostring(sep) or 0
		for k = i, j do
			local v = t[k]
			len = len + (type(v) == "string" and #v or #tostring(v)) + seplen
			if len > MAX_STRING then error("table.concat: result too long", 2) end
		end
		return table.concat(t, sep, i, j)
	end
	return env
end

local function make_safe_string()
	local s = copy_lib(string, {dump = true})
	s.rep = function(str, n, sep)
		n = tonumber(n) or 0
		local len = (#tostring(str) + (sep and #tostring(sep) or 0)) * math.max(n, 0)
		if len > MAX_STRING then error("string.rep: result too long", 2) end
		return string.rep(str, n, sep)
	end
	return s
end

-- Run the script in the sandbox with instruction, time and memory limits. The functions in pre (skill
-- helper scripts) run first, under the same limits.
local function run_sandboxed(fn, ctx, pre)
	local timeout = llm.config().script_timeout
	local string_mt = getmetatable("")
	local old_index = string_mt.__index
	local old_hook, old_mask, old_count = debug.gethook()
	local mem0 = collectgarbage("count")
	local t0 = os.clock()
	local ticks = 0
	local stop_reason

	local function hook()
		if stop_reason then error(stop_reason, 0) end
		ticks = ticks + 1
		if ticks % 32 == 0 and os.clock() - t0 > timeout then
			stop_reason = ("script stopped: time limit of %gs exceeded (infinite loop?)"):format(timeout)
			error(stop_reason, 0)
		end
		if collectgarbage("count") - mem0 > MAX_MEMORY_KB then
			collectgarbage("collect")
			if collectgarbage("count") - mem0 > MAX_MEMORY_KB then
				stop_reason = "script stopped: memory limit exceeded"
				error(stop_reason, 0)
			end
		end
	end

	pre = pre or {}
	local main = fn
	if #pre > 0 then
		main = function()
			for _, p in ipairs(pre) do p() end
			return fn()
		end
	end

	-- compiled code does not call count hooks
	if jit and jit.off then
		jit.off(fn, true)
		for _, p in ipairs(pre) do jit.off(p, true) end
	end

	string_mt.__index = ctx.safe_string
	debug.sethook(hook, "", HOOK_INTERVAL)
	local ok, res = xpcall(main, debug.traceback)
	if old_hook then
		debug.sethook(old_hook, old_mask, old_count)
	else
		debug.sethook()
	end
	string_mt.__index = old_index
	return ok, res
end

-- Pick supports for torches/signs/ladders placed without orientation and check the others, against the
-- planned nodes and the world. Returns warnings or nil.
local function fix_attachments(ctx)
	local entries = {}
	for h, name in pairs(ctx.names) do
		if llm.rotation.is_wallmounted(name) then
			local x, y, z = unhash(h)
			entries[#entries + 1] = {pos = vector.new(x, y, z), name = name, param2 = ctx.param2[h], auto = ctx.auto[h], h = h}
		end
	end
	if #entries == 0 then return nil end
	table.sort(entries, function(a, b) return a.h < b.h end)
	local warnings = llm.rotation.fix_attachments(entries, function(pos)
		local name = ctx.names[hash(pos.x, pos.y, pos.z)]
		if name then return name end
		local node = core.get_node_or_nil(pos)
		return node and node.name
	end)
	for _, e in ipairs(entries) do
		ctx.names[e.h], ctx.param2[e.h] = e.name, e.param2
	end
	return warnings
end

-- Write the planned nodes to the world, in mapblock aligned chunks, as one undo step.
local function commit(playername, ctx)
	local chunks = {}
	for h in pairs(ctx.names) do
		local x, y, z = unhash(h)
		local ck = hash(math.floor(x / CHUNK), math.floor(y / CHUNK), math.floor(z / CHUNK))
		local c = chunks[ck]
		if not c then
			chunks[ck] = {minp = vector.new(x, y, z), maxp = vector.new(x, y, z)}
		else
			local a, b = c.minp, c.maxp
			if x < a.x then a.x = x end
			if y < a.y then a.y = y end
			if z < a.z then a.z = z end
			if x > b.x then b.x = x end
			if y > b.y then b.y = y end
			if z > b.z then b.z = z end
		end
	end

	-- nodes that need on_construct (chests, furnaces...): only where the node actually changes
	local construct = {}
	for h, name in pairs(ctx.names) do
		local def = core.registered_nodes[name]
		if def and def.on_construct then
			local x, y, z = unhash(h)
			local pos = vector.new(x, y, z)
			local cur = core.get_node_or_nil(pos)
			if not cur or cur.name ~= name then
				construct[#construct + 1] = {pos = pos, old = cur and cur.name}
			end
		end
	end

	local names, param2 = ctx.names, ctx.param2
	local entry = llm.undo.begin(playername, "build_script")
	local tracker = llm.rotation.tracker()
	local res = {changed = 0}
	local protected, unloaded = 0, 0
	for _, c in pairs(chunks) do
		local r = llm.vm.write(playername, c.minp, c.maxp, function(x, y, z)
			local h = hash(x, y, z)
			local name = names[h]
			if name then return name, param2[h] end
		end, {undo = entry, no_limit = true, tracker = tracker})
		res.changed = res.changed + r.changed
		if r.warnings then llm.rotation.add_warnings(res, r.warnings) end
		protected = protected + (r.skipped_protected or 0)
		unloaded = unloaded + (r.skipped_unloaded or 0)
	end
	for _, c in ipairs(construct) do
		-- written (not protected or unloaded): the node changed. A write hook may have swapped it for a
		-- variant already (connected pipeworks tubes): construct what is there now.
		local name = core.get_node(c.pos).name
		local def = core.registered_nodes[name]
		if (name == names[hash(c.pos.x, c.pos.y, c.pos.z)] or (c.old and name ~= c.old))
				and def and def.on_construct then
			def.on_construct(c.pos)
		end
	end

	-- multi-node items last, in script order, once their walls and floors exist
	if #ctx.items > 0 then
		local player = util.get_player(playername)
		local list = {}
		for i, it in ipairs(ctx.items) do
			list[i] = llm.place.entry(player, it.pos, it.name, it.facing, nil, it.color)
		end
		local results, ok_count = llm.place.place_list(playername, list, entry)
		local items = {placed = ok_count}
		for _, r in ipairs(results) do
			local where = ("%s at (%d,%d,%d) facing %s"):format(r.item, r.pos.x, r.pos.y, r.pos.z, r.facing)
			if r.error then
				items.failed = items.failed or {}
				items.failed[#items.failed + 1] = where .. ": " .. r.error
			else
				items.ok = items.ok or {}
				items.ok[#items.ok + 1] = where
			end
		end
		res.items = items
	end
	llm.undo.commit(entry)

	if protected > 0 then res.skipped_protected = protected end
	if unloaded > 0 then res.skipped_unloaded = unloaded end
	-- after all chunks are written, so the checks see the whole build
	tracker:finish(res)
	return res
end

-- keep the error message and the frames inside the script
local function clean_error(err)
	local lines = tostring(err):split("\n")
	local kept = {lines[1]}
	for i = 2, #lines do
		if lines[i]:find("build_script:", 1, true) or lines[i]:find("^%s*skill [%w_%-]+:") then
			kept[#kept + 1] = lines[i]:trim()
		end
	end
	return util.truncate(table.concat(kept, "\n"), 2000)
end

llm.register_tool("build_script", {
	description = "Build with a Lua script (sandboxed, Lua 5.1): best for anything with repetition or structure "
		.. "(houses, towers, bridges, patterns, terrain-following builds). Coordinates are relative to 'origin' "
		.. "(world coordinates if no origin). Functions:\n"
		.. "set(x,y,z,node[,param2]); fill(x1,y1,z1,x2,y2,z2,node[,param2]) solid box; "
		.. "box(x1,y1,z1,x2,y2,z2,node[,param2]) hollow shell; walls(x1,y1,z1,x2,y2,z2,node[,param2]) 4 sides, "
		.. "no floor/ceiling; clear(x1,y1,z1,x2,y2,z2) set air; line(x1,y1,z1,x2,y2,z2,node[,param2]); "
		.. "sphere(cx,cy,cz,r,node[,hollow]); cylinder(x,y,z,r,height,node[,hollow]) vertical, from y upwards; "
		.. "place(x,y,z,item[,facing[,color]]) doors, beds and other multi-node items (e.g. doors:door_wood) with the "
		.. "item's own placement, after all nodes are written (keep the space they need free: doors 2 high); "
		.. "facing = the side you walk in from (doors) or the foot end (beds); "
		.. "get(x,y,z) -> name, param2 (planned or existing node); ground(x,z[,y_min,y_max]) -> y of the highest "
		.. "solid node, nil if none (y and the range are relative to origin; default range -32..32, so without "
		.. "an origin it searches world y -32..32: pass y_min/y_max near the build); "
		.. "exists(name) -> resolved node name or nil "
		.. "(use for fallbacks); print(...). The optional param2 argument can be a number, a facing string "
		.. "(\"north\", \"south\", \"east\", \"west\", \"up\", \"down\": direction the node's front faces) or a table: "
		.. "stairs {climbs=\"north\"} (direction you walk going up, upside_down=true for ceiling stairs), fence gates/"
		.. "panes {along=\"x\"} (x = east-west line, z = north-south), logs {axis=\"x\"}, torches/signs/ladders "
		.. "{attach=\"north\"} (direction of the solid node they hang on, down = floor; leave out param2 to pick one "
		.. "automatically; wall/ceiling torch nodes are chosen for you). Nodes with a unifieddyes palette also take "
		.. "color: {facing=\"north\", color=\"dark_blue\"} or {color=\"red\"}. Fences and walls need no param2. "
		.. "Furniture whose footprint (get_node_def) covers neighbouring nodes is one node: set() it at its own "
		.. "position and keep the footprint cells free. "
		.. "Variables: origin (world position), player (player position "
		.. "relative to origin). Standard: math, string, table, pairs, ipairs, tostring, tonumber, type, error. "
		.. "Later calls overwrite earlier ones at the same position. Nothing is built if the script fails; "
		.. "the whole build is one undo step. Unknown node names raise an error. Loaded skills can add more "
		.. "functions (listed in the skill).",
	parameters = {
		type = "object",
		properties = {
			code = {type = "string", description = "Lua code"},
			origin = llm.schema.pos("optional world position that local coordinate (0,0,0) maps to"),
		},
		required = {"code"},
	},
	func = function(playername, args, tctx)
		local code = args.code
		if type(code) ~= "string" or code:trim() == "" then
			util.fail("'code' must be a non-empty string")
		end
		if #code > MAX_CODE then util.fail("code too long (max %d bytes)", MAX_CODE) end
		if code:byte(1) == 27 then util.fail("binary chunks are not allowed") end

		local fn, err = loadstring(code, "=build_script")
		if not fn then
			util.fail("syntax error: %s", err)
		end

		local cfg = llm.config()
		local player = core.get_player_by_name(playername)
		local ctx = {
			origin = args.origin ~= nil and util.pos(args.origin, "origin") or vector.new(0, 0, 0),
			player_pos = player and vector.round(player:get_pos()),
			max_nodes = cfg.script_max_nodes,
			names = {}, param2 = {}, auto = {}, notes = {}, resolved = {}, items = {}, count = 0,
			bounds = {minx = math.huge, miny = math.huge, minz = math.huge,
				maxx = -math.huge, maxy = -math.huge, maxz = -math.huge},
			output = {}, outlen = 0,
			safe_string = make_safe_string(),
		}
		local env = make_env(ctx)
		setfenv(fn, env)

		-- helper functions of the skills loaded in this chat, compiled per run (setfenv changes the function)
		local pre = {}
		for _, sk in ipairs(llm.skill_scripts and llm.skill_scripts(playername, tctx and tctx.session) or {}) do
			local p, perr = loadstring(sk.script, "=skill " .. sk.name)
			if not p then util.fail("helpers of skill '%s' do not compile: %s", sk.name, perr) end
			setfenv(p, env)
			pre[#pre + 1] = p
		end

		local ok, ret = run_sandboxed(fn, ctx, pre)

		local result = {}
		if #ctx.output > 0 then
			result.output = table.concat(ctx.output, "\n") .. (ctx.truncated and "\n… [output truncated]" or "")
		end
		if not ok then
			result.error = clean_error(ret)
			result.built = "nothing (the script failed, fix it and run it again)"
			return result
		end
		if ret ~= nil then
			result.result = util.truncate(type(ret) == "table" and dump(ret) or tostring(ret), 2000)
		end
		if ctx.count == 0 then
			result.built = "nothing (the script placed no nodes)"
			return result
		end

		local b = ctx.bounds
		-- a subtask builds only inside its area: refuse the whole plan rather than cut it
		local task_area = util.task_area()
		if task_area and not (util.in_area(task_area, b.minx, b.miny, b.minz)
				and util.in_area(task_area, b.maxx, b.maxy, b.maxz)) then
			result.error = ("the planned nodes span (%d,%d,%d) to (%d,%d,%d), outside the task area %s"):format(
				b.minx, b.miny, b.minz, b.maxx, b.maxy, b.maxz, util.area_string(task_area))
			result.built = "nothing (keep the script inside the task area and run it again)"
			return result
		end
		local warnings = fix_attachments(ctx)
		local res = commit(playername, ctx)
		result.planned = ctx.count
		result.changed = res.changed
		result.minp = {x = b.minx, y = b.miny, z = b.minz}
		result.maxp = {x = b.maxx, y = b.maxy, z = b.maxz}
		result.skipped_protected = res.skipped_protected
		result.skipped_unloaded = res.skipped_unloaded
		result.items = res.items
		result.oriented = res.oriented
		result.warnings = warnings
		llm.rotation.add_warnings(result, res.warnings)
		result.notes = llm.rotation.notes_list(ctx.notes)
		return result
	end,
})
