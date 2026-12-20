-- Shared voxelmanip writer used by all bulk build tools
local util = llm.util
local vm = {}
llm.vm = vm

local cid_cache = {}
local function get_cid(name)
	local cid = cid_cache[name]
	if not cid then
		cid = core.get_content_id(util.node_name(name))
		cid_cache[name] = cid
	end
	return cid
end
vm.get_cid = get_cid

-- Write nodes in the box p1..p2.
-- fn(x, y, z, cur_cid, cur_param2) returns node name (or nil to keep) and optional param2 (default 0)
-- opts.undo: existing undo entry to add to (otherwise a new one is committed), opts.label: undo label,
-- opts.no_limit: skip the llm.max_volume check (caller enforces its own limit)
-- opts.tracker: rotation tracker to collect the oriented nodes in; without one the result gets 'oriented' and
-- orientation warnings right away
function vm.write(playername, p1, p2, fn, opts)
	opts = opts or {}
	local minp, maxp = vector.sort(p1, p2)
	local volume = util.volume(minp, maxp)
	local max_volume = llm.config().max_volume
	if not opts.no_limit and volume > max_volume then
		util.fail("area too large: %d nodes (max %d per call), split it into smaller parts", volume, max_volume)
	end

	local manip = core.get_voxel_manip()
	local e1, e2 = manip:read_from_map(minp, maxp)
	local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
	local data = manip:get_data()
	local param2 = manip:get_param2_data()

	local check_protection = core.is_area_protected(minp, maxp, playername) ~= false
	local ignore = core.CONTENT_IGNORE
	-- a subtask builds only inside its area
	local task_area = util.task_area()
	if task_area and util.in_area(task_area, minp.x, minp.y, minp.z)
			and util.in_area(task_area, maxp.x, maxp.y, maxp.z) then
		task_area = nil -- all inside
	end

	local entry = opts.undo or llm.undo.begin(playername, opts.label)
	if task_area then
		-- nothing outside the task area changes: snapshot only the part inside (also the reported work area)
		local a = {x = math.max(minp.x, task_area.minp.x), y = math.max(minp.y, task_area.minp.y),
			z = math.max(minp.z, task_area.minp.z)}
		local b = {x = math.min(maxp.x, task_area.maxp.x), y = math.min(maxp.y, task_area.maxp.y),
			z = math.min(maxp.z, task_area.maxp.z)}
		if a.x <= b.x and a.y <= b.y and a.z <= b.z then
			entry:add_box(a, b, data, param2, area)
		end
	else
		entry:add_box(minp, maxp, data, param2, area)
	end
	local tracker = opts.tracker or llm.rotation.tracker()

	local changed, protected, unloaded, outside = 0, 0, 0, 0
	local pos = vector.new(0, 0, 0)
	-- overwritten door/bed halves, to clean up their other half afterwards
	local part_cids, overwritten = llm.place.part_cids(), {}
	for z = minp.z, maxp.z do
		for y = minp.y, maxp.y do
			local vi = area:index(minp.x, y, z)
			for x = minp.x, maxp.x do
				local name, np2 = fn(x, y, z, data[vi], param2[vi])
				if name then
					local cid = get_cid(name)
					np2 = np2 or 0
					if task_area and not util.in_area(task_area, x, y, z) then
						outside = outside + 1
					elseif data[vi] == ignore then
						unloaded = unloaded + 1
					else
						local placed = true
						if data[vi] ~= cid or param2[vi] ~= np2 then
							pos.x, pos.y, pos.z = x, y, z
							if check_protection and core.is_protected(pos, playername) then
								protected = protected + 1
								placed = false
							else
								if part_cids[data[vi]] and data[vi] ~= cid then
									overwritten[#overwritten + 1] = vector.new(x, y, z)
								end
								data[vi] = cid
								param2[vi] = np2
								changed = changed + 1
							end
						end
						if placed then tracker:add_cid(cid, np2, x, y, z) end
					end
				end
				vi = vi + 1
			end
		end
	end

	local orphan_warnings
	if changed > 0 then
		manip:set_data(data)
		manip:set_param2_data(param2)
		manip:write_to_map(true)
		manip:update_liquids()
		orphan_warnings = #overwritten > 0 and llm.place.fix_orphans(playername, overwritten, entry)
		if not opts.undo then
			llm.undo.commit(entry)
		end
	end

	local res = {changed = changed, minp = util.pos_table(minp), maxp = util.pos_table(maxp)}
	if protected > 0 then res.skipped_protected = protected end
	if unloaded > 0 then res.skipped_unloaded = unloaded end
	if outside > 0 then vm.add_outside(res, outside) end
	if orphan_warnings then llm.rotation.add_warnings(res, orphan_warnings) end
	if not opts.tracker then tracker:finish(res) end
	return res
end

-- result fields for nodes a subtask left out because they are outside its area
function vm.add_outside(res, n)
	res.skipped_outside_task_area = (res.skipped_outside_task_area or 0) + n
	res.task_area = util.area_string(util.task_area())
end

-- Set a list of nodes {pos=, name=, param2=} via core.set_node (runs on_construct)
function vm.set_list(playername, list, opts)
	opts = opts or {}
	local entry = opts.undo or llm.undo.begin(playername, opts.label)
	local tracker = opts.tracker or llm.rotation.tracker()
	local changed, protected, unloaded, outside = 0, 0, 0, 0
	local part_cids, overwritten = llm.place.part_cids(), {}
	local task_area = util.task_area()
	for _, n in ipairs(list) do
		local name = util.node_name(n.name)
		local cur = core.get_node(n.pos)
		if task_area and not util.in_area(task_area, n.pos.x, n.pos.y, n.pos.z) then
			outside = outside + 1
		elseif cur.name == "ignore" then
			unloaded = unloaded + 1
		elseif core.is_protected(n.pos, playername) then
			protected = protected + 1
		else
			if cur.name ~= name or cur.param2 ~= (n.param2 or 0) then
				entry:add_node(n.pos)
				if cur.name ~= name and part_cids[core.get_content_id(cur.name)] then
					overwritten[#overwritten + 1] = n.pos
				end
				core.set_node(n.pos, {name = name, param2 = n.param2 or 0})
				changed = changed + 1
			end
			tracker:add(name, n.param2 or 0, n.pos.x, n.pos.y, n.pos.z)
		end
	end
	local orphan_warnings = #overwritten > 0 and llm.place.fix_orphans(playername, overwritten, entry)
	if not opts.undo then
		llm.undo.commit(entry)
	end
	local res = {changed = changed}
	if orphan_warnings then llm.rotation.add_warnings(res, orphan_warnings) end
	if protected > 0 then res.skipped_protected = protected end
	if unloaded > 0 then res.skipped_unloaded = unloaded end
	if outside > 0 then vm.add_outside(res, outside) end
	if not opts.tracker then tracker:finish(res) end
	return res
end
