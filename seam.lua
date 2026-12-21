-- Seam check: where the areas of two finished subtasks touch (side by side, at most one node apart), find
-- the doorways one of them built in its boundary layer (floor below, two nodes free, something solid above
-- as a lintel) and report the ones the other side blocks or leaves without a floor in front. Parts built in
-- parallel only know what their instructions say, so a container in front of a loading bay or a missing
-- step outside a door is easy to miss in a render.
local seam = {}
llm.seam = seam

local MAX_GAP = 1        -- areas this many nodes apart still share a seam (the gap cells are the "front")
local LINTEL_MAX = 6     -- a doorway needs a solid node in the wall layer at most this far above its floor
local MAX_ISSUES = 10    -- issues listed per seam
local MAX_FACE = 64 * 64 -- larger faces are not checked

local function is_door(name, def)
	if name == "doors:hidden" then return true end
	local doors_api = rawget(_G, "doors")
	if type(doors_api) == "table" and type(doors_api.registered_doors) == "table"
			and doors_api.registered_doors[name] then
		return true
	end
	local g = def.groups or {}
	return (g.door or 0) > 0
end

-- can a player walk through the node (air, plants, open or closed doors)
local function passable(name)
	if name == "air" then return true end
	local def = core.registered_nodes[name]
	if not def then return false end -- unknown or ignore: assume solid
	return def.walkable == false or is_door(name, def)
end

local function solid(name)
	return not passable(name)
end

-- the two horizontal axes
local OTHER = {x = "z", z = "x"}

local function range_overlap(a1, a2, b1, b2)
	local lo, hi = math.max(a1, b1), math.min(a2, b2)
	if lo <= hi then return lo, hi end
end

-- node reader with a cache, positions given as (axis value, other value, y)
local function reader(ax)
	local cache = {}
	return function(a, o, y)
		local key = a .. "," .. o .. "," .. y
		local n = cache[key]
		if not n then
			local p = ax == "x" and {x = a, y = y, z = o} or {x = o, y = y, z = a}
			n = core.get_node(p).name
			cache[key] = n
		end
		return n
	end
end

-- issues of the doorways in one side's boundary layer `wall`, looking out at layer `front`
local function check_side(get, wall, front, olo, ohi, ylo, yhi)
	local openings, issues = 0, {}
	for o = olo, ohi do
		for y = ylo, yhi do
			if solid(get(wall, o, y - 1)) and passable(get(wall, o, y)) and passable(get(wall, o, y + 1)) then
				local lintel = false
				for dy = 2, LINTEL_MAX do
					if solid(get(wall, o, y + dy)) then
						lintel = true
						break
					end
				end
				if lintel then
					openings = openings + 1
					local f0, f1 = get(front, o, y), get(front, o, y + 1)
					if solid(f0) and solid(f1) then
						issues[#issues + 1] = {kind = "blocked", node = f0, o = o, y = y}
					elseif solid(f1) then
						-- a 1-high obstacle at head height
						issues[#issues + 1] = {kind = "blocked", node = f1, o = o, y = y + 1}
					elseif solid(f0) and solid(get(front, o, y + 2)) then
						-- a step up with no headroom above it
						issues[#issues + 1] = {kind = "blocked", node = get(front, o, y + 2), o = o, y = y + 2}
					elseif passable(f0) and passable(get(front, o, y - 1)) and passable(get(front, o, y - 2)) then
						issues[#issues + 1] = {kind = "drop", o = o, y = y}
					end
				end
			end
		end
	end
	return openings, issues
end

-- "x=805..811" or "x=805"
local function span(axis, lo, hi)
	if lo == hi then return ("%s=%d"):format(axis, lo) end
	return ("%s=%d..%d"):format(axis, lo, hi)
end

-- issues grouped by kind and node: one line each
local function summarize(issues, oaxis, ax, wall, front, owner)
	local groups, order = {}, {}
	for _, it in ipairs(issues) do
		-- issues come ordered along the wall: a gap starts a new run
		local key = it.kind .. "|" .. (it.node or "")
		local g = groups[key]
		if not g or it.o > g.ohi + 1 then
			g = {kind = it.kind, node = it.node, n = 0, olo = it.o, ohi = it.o, ylo = it.y, yhi = it.y}
			groups[key] = g
			order[#order + 1] = g
		end
		g.n = g.n + 1
		g.olo, g.ohi = math.min(g.olo, it.o), math.max(g.ohi, it.o)
		g.ylo, g.yhi = math.min(g.ylo, it.y), math.max(g.yhi, it.y)
	end
	local lines = {}
	for _, g in ipairs(order) do
		local where = ("%s %s, %s"):format(span(oaxis, g.olo, g.ohi), span("y", g.ylo, g.yhi),
			span(ax, front, front))
		if g.kind == "blocked" then
			lines[#lines + 1] = ("doorways of '%s' in its wall %s are blocked by %s at %s (%d %s)")
				:format(owner, span(ax, wall, wall), g.node, where, g.n, g.n == 1 and "cell" or "cells")
		else
			lines[#lines + 1] = ("doorways of '%s' in its wall %s open onto a drop with no floor at %s (%d %s)")
				:format(owner, span(ax, wall, wall), where, g.n, g.n == 1 and "cell" or "cells")
		end
	end
	return lines
end

-- the seam between areas a (lower along ax) and b, or nil
local function check_pair(ta, tb)
	local a, b = ta.area, tb.area
	for _, ax in ipairs({"x", "z"}) do
		local oaxis = OTHER[ax]
		local lower, upper = ta, tb
		if b.maxp[ax] < a.minp[ax] then lower, upper = tb, ta end
		local la, ua = lower.area, upper.area
		local gap = ua.minp[ax] - la.maxp[ax] - 1
		local olo, ohi = range_overlap(la.minp[oaxis], la.maxp[oaxis], ua.minp[oaxis], ua.maxp[oaxis])
		local ylo, yhi = range_overlap(la.minp.y, la.maxp.y, ua.minp.y, ua.maxp.y)
		if gap >= 0 and gap <= MAX_GAP and olo and ylo and (ohi - olo + 1) * (yhi - ylo + 1) <= MAX_FACE then
			local get = reader(ax)
			local p1, p2 = {}, {}
			p1[ax], p2[ax] = la.maxp[ax], ua.minp[ax]
			p1[oaxis], p2[oaxis] = olo, ohi
			p1.y, p2.y = ylo - 2, yhi + LINTEL_MAX
			core.load_area(vector.new(p1.x, p1.y, p1.z), vector.new(p2.x, p2.y, p2.z))
			-- the lower side's wall faces up the axis, the upper side's wall faces down
			local open1, iss1 = check_side(get, la.maxp[ax], la.maxp[ax] + 1, olo, ohi, ylo, yhi)
			local open2, iss2 = check_side(get, ua.minp[ax], ua.minp[ax] - 1, olo, ohi, ylo, yhi)
			if open1 + open2 == 0 then return nil end
			local lines = {}
			for _, l in ipairs(summarize(iss1, oaxis, ax, la.maxp[ax], la.maxp[ax] + 1, lower.title)) do
				lines[#lines + 1] = l
			end
			for _, l in ipairs(summarize(iss2, oaxis, ax, ua.minp[ax], ua.minp[ax] - 1, upper.title)) do
				lines[#lines + 1] = l
			end
			local res = {
				between = {lower.id, upper.id},
				face = ("%s=%d|%d"):format(ax, la.maxp[ax], ua.minp[ax]),
				doorway_cells = open1 + open2,
			}
			if #lines == 0 then
				res.result = "all doorways have a free way and a floor in front"
			else
				if #lines > MAX_ISSUES then
					local n = #lines - MAX_ISSUES
					for i = #lines, MAX_ISSUES + 1, -1 do lines[i] = nil end
					lines[#lines + 1] = ("… %d more"):format(n)
				end
				res.issues = lines
			end
			return res
		end
	end
end

-- seams between the given parts {id, title, area}: a list, or nil when no two parts share a face with
-- doorways
function seam.check(parts)
	local res = {}
	for i = 1, #parts do
		for j = i + 1, #parts do
			local ok, r = pcall(check_pair, parts[i], parts[j])
			if not ok then
				core.log("warning", "[llm] seam check failed: " .. tostring(r))
			elseif r then
				res[#res + 1] = r
			end
		end
	end
	return #res > 0 and res or nil
end

return seam
