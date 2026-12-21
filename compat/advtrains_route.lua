-- Route planner for advtrains track lines (no world access: testable on its own).
--
-- advtrains connects tracks in 16 directions (0 = +z, counted clockwise in 22.5 degree steps; even = axis or
-- diagonal, odd = the 1:2 "knight" directions). A route is a sequence of track nodes; each node connects
-- toward the previous node (in) and the next node (out). A node is a valid track piece when in and out are
-- 8 apart (straight) or 7/9 apart (curve). Runs follow one of the 8 even headings; a 45 degree turn is two
-- curve nodes joined by a knight's step:
--   ... A -knight-> B ...   A: in = h+8, out = h+1    B: in = h+9, out = h+2
-- B can't also be the A of the next turn (its in and out would be 6 apart), so a run between two turns has
-- at least 2 nodes.
local route = {}
llm.track_route = route

-- direction -> {x, z} (as advtrains' helpers.lua)
local D = {
	[0] = {0, 1}, {1, 2}, {1, 1}, {2, 1}, {1, 0}, {2, -1}, {1, -1}, {1, -2},
	{0, -1}, {-1, -2}, {-1, -1}, {-2, -1}, {-1, 0}, {-2, 1}, {-1, 1}, {-1, 2},
}
route.D = D

local SQRT2 = math.sqrt(2)
local LEN = {}
for c = 0, 15 do LEN[c] = math.sqrt(D[c][1] ^ 2 + D[c][2] ^ 2) end

-- extra cost of a 45 degree turn: keeps the route to few turns, no zigzag
route.TURN_COST = 2
-- weight of the distance estimate: above 1 the search goes straight for the target instead of trying all
-- equally long routes (100 times faster on long routes, the same routes in practice)
route.HEURISTIC_WEIGHT = 1.2

route.HEADINGS = {
	north = 0, northeast = 2, east = 4, southeast = 6, south = 8, southwest = 10, west = 12, northwest = 14,
}
local HEADING_NAMES = {}
for name, c in pairs(route.HEADINGS) do HEADING_NAMES[c] = name end
-- odd directions: between two headings
local ODD_NAMES = {
	[1] = "north-northeast", [3] = "east-northeast", [5] = "east-southeast", [7] = "south-southeast",
	[9] = "south-southwest", [11] = "west-southwest", [13] = "west-northwest", [15] = "north-northwest",
}

function route.dir_name(c)
	return HEADING_NAMES[c] or ODD_NAMES[c]
end

-- whether a node with these two connections is a straight or a curve piece
function route.valid_piece(a, b)
	local d = (a - b) % 16
	return d == 7 or d == 8 or d == 9
end

-- binary heap of {f, g, i, key}: lowest f first, on equal f the deeper (larger g) state, then insertion order
local function less(a, b)
	if a[1] ~= b[1] then return a[1] < b[1] end
	if a[2] ~= b[2] then return a[2] > b[2] end
	return a[3] < b[3]
end

local function push(heap, item)
	heap[#heap + 1] = item
	local i = #heap
	while i > 1 do
		local p = math.floor(i / 2)
		if less(heap[i], heap[p]) then
			heap[i], heap[p] = heap[p], heap[i]
			i = p
		else
			break
		end
	end
end

local function pop(heap)
	local top = heap[1]
	local last = table.remove(heap)
	if #heap > 0 then
		heap[1] = last
		local i, n = 1, #heap
		while true do
			local l, r, m = 2 * i, 2 * i + 1, i
			if l <= n and less(heap[l], heap[m]) then m = l end
			if r <= n and less(heap[r], heap[m]) then m = r end
			if m == i then break end
			heap[i], heap[m] = heap[m], heap[i]
			i = m
		end
	end
	return top
end

local function octile(dx, dz)
	dx, dz = math.abs(dx), math.abs(dz)
	if dx < dz then dx, dz = dz, dx end
	return dx + (SQRT2 - 1) * dz
end

-- whether a route that arrives in state (h, t) can end with out connection 'out'
local function can_end(h, t, out)
	if out == nil or out == h then return true end
	return t == 1 and (out == (h + 1) % 16 or out == (h - 1) % 16)
end

-- A* from a list of start states {x, z, h, t} to the point goal {x, z}.
-- Returns the list of states from a start state to the goal (each {x, z, h, t, move = direction taken to get
-- there}) or nil, error.
local function search(starts, goal, goal_out, opts)
	local b = opts.bounds
	local W = b.maxz - b.minz + 1
	local function key(x, z, h, t)
		return (((x - b.minx) * W + (z - b.minz)) * 16 + h) * 2 + t
	end
	local function inside(x, z)
		return x >= b.minx and x <= b.maxx and z >= b.minz and z <= b.maxz
	end
	local blocked = opts.blocked or function() return false end

	local heap, best, parent, state_of, counter = {}, {}, {}, {}, 0
	for _, s in ipairs(starts) do
		local k = key(s.x, s.z, s.h, s.t)
		best[k] = 0
		state_of[k] = {x = s.x, z = s.z, h = s.h, t = s.t, start = s}
		counter = counter + 1
		push(heap, {route.HEURISTIC_WEIGHT * octile(goal.x - s.x, goal.z - s.z), 0, counter, k})
	end

	local expansions, max_exp = 0, opts.max_expansions or 400000
	local function step(k, g, x, z, h, t, move, cost)
		if not inside(x, z) or blocked(x, z) then return end
		local nk = key(x, z, h, t)
		local ng = g + cost
		if best[nk] and best[nk] <= ng + 1e-9 then return end
		best[nk] = ng
		parent[nk] = k
		state_of[nk] = {x = x, z = z, h = h, t = t, move = move}
		counter = counter + 1
		push(heap, {ng + route.HEURISTIC_WEIGHT * octile(goal.x - x, goal.z - z), ng, counter, nk})
	end

	while #heap > 0 do
		local item = pop(heap)
		local k, g = item[4], item[2]
		if g <= best[k] + 1e-9 then
			local s = state_of[k]
			if s.x == goal.x and s.z == goal.z and can_end(s.h, s.t, goal_out) then
				local path = {}
				while k do
					table.insert(path, 1, state_of[k])
					k = parent[k]
				end
				return path
			end
			expansions = expansions + 1
			if expansions > max_exp then
				return nil, "no route found (search too large): add via points or shorten the route"
			end
			-- straight on
			local d = D[s.h]
			step(k, g, s.x + d[1], s.z + d[2], s.h, 1, s.h, LEN[s.h])
			-- 45 degree turn left or right
			if s.t == 1 then
				for _, side in ipairs({1, -1}) do
					local kn = (s.h + side) % 16
					local dk = D[kn]
					step(k, g, s.x + dk[1], s.z + dk[2], (s.h + 2 * side) % 16, 0, kn, LEN[kn] + route.TURN_COST)
				end
			end
		end
	end
	return nil, "no route found: the end can't be reached with the curves advtrains has (try another end " ..
		"position or heading, or add via points)"
end

-- Plan a route.
-- opts = {
--   from = {x, z}, to = {x, z}, via = {{x, z}, ...} (optional),
--   start_in = direction the first node connects back to (an existing track), or nil for a free start,
--   start_heading = heading (even) to start in, for a free start (optional),
--   end_out = direction the last node must connect to (an existing track or a requested end heading),
--   blocked = function(x, z) (optional), margin = space around the points to search in (default 16),
-- }
-- Returns a list of nodes {x, z, inn, out} or nil, error.
function route.plan(opts)
	local from, to = opts.from, opts.to
	if from.x == to.x and from.z == to.z then
		return nil, "from and to are the same position"
	end
	local points = {}
	for _, p in ipairs(opts.via or {}) do points[#points + 1] = p end
	points[#points + 1] = to

	local margin = opts.margin or 16
	local minx, minz, maxx, maxz = from.x, from.z, from.x, from.z
	for _, p in ipairs(points) do
		minx, minz = math.min(minx, p.x), math.min(minz, p.z)
		maxx, maxz = math.max(maxx, p.x), math.max(maxz, p.z)
	end
	local bounds = {minx = minx - margin, minz = minz - margin, maxx = maxx + margin, maxz = maxz + margin}

	local starts = {}
	local c = opts.start_in and (opts.start_in + 8) % 16 -- travel direction away from the existing track
	if c and c % 2 == 0 then
		starts[1] = {x = from.x, z = from.z, h = c, t = 1, inn = opts.start_in}
	elseif c then
		-- the existing track ends in a knight direction (a switch branch): the first node is the second
		-- half of a turn
		starts[1] = {x = from.x, z = from.z, h = (c + 1) % 16, t = 0, inn = opts.start_in}
		starts[2] = {x = from.x, z = from.z, h = (c - 1) % 16, t = 0, inn = opts.start_in}
	else
		for h = 0, 14, 2 do
			if opts.start_heading == nil or opts.start_heading == h then
				starts[#starts + 1] = {x = from.x, z = from.z, h = h, t = 0, inn = (h + 8) % 16}
			end
		end
	end

	-- states along the whole route; legs end at the via points
	local states = {}
	for i, p in ipairs(points) do
		local goal_out = i == #points and opts.end_out or nil
		local path, err = search(starts, p, goal_out, {bounds = bounds, blocked = opts.blocked,
			max_expansions = opts.max_expansions})
		if not path then
			if i < #points then err = ("via point %d (%d,%d): %s"):format(i, p.x, p.z, err) end
			return nil, err
		end
		for j, s in ipairs(path) do
			if j > 1 or i == 1 then states[#states + 1] = s end
		end
		local last = path[#path]
		starts = {{x = last.x, z = last.z, h = last.h, t = last.t}}
	end

	local nodes = {}
	local seen = {}
	for i, s in ipairs(states) do
		local hk = s.x .. "," .. s.z
		if seen[hk] then
			return nil, ("the route crosses itself at (%d,%d): move the via points"):format(s.x, s.z)
		end
		seen[hk] = true
		local inn = i == 1 and states[1].start.inn or (s.move + 8) % 16
		local out
		if i < #states then
			out = states[i + 1].move
		else
			out = opts.end_out or s.h
		end
		nodes[i] = {x = s.x, z = s.z, inn = inn, out = out}
	end
	return nodes
end

-- Heights: put 'ramps' (positive: up, negative: down) ramps of 'len' nodes on straight north/south/east/west
-- nodes, never on the first and last node. Sets node.y (relative to the start) and node.ramp = {index (1..len),
-- up = bool} on the ramp nodes. Returns true or nil, error.
function route.heights(nodes, ramps, len)
	local n = math.abs(ramps)
	-- blocks of consecutive straight axis nodes
	local blocks, cur = {}, nil
	for i = 2, #nodes - 1 do
		local nd = nodes[i]
		local ok = (nd.inn - nd.out) % 16 == 8 and nd.out % 4 == 0
		if ok and cur and nodes[i - 1].out == nd.out then
			cur.len = cur.len + 1
		elseif ok then
			cur = {first = i, len = 1}
			blocks[#blocks + 1] = cur
		else
			cur = nil
		end
	end
	local fit = 0
	for _, blk in ipairs(blocks) do fit = fit + math.floor(blk.len / len) end
	if fit < n then
		return nil, ("a height difference of %d needs %d ramps of %d straight north/south/east/west nodes, the route "
			.. "has room for %d (the first and last node and curves can't be ramps): make it longer or straighter, "
			.. "use slope=steep or change the height of an end"):format(ramps, n, len, fit)
	end
	-- longest blocks first, ramps centered in each block
	table.sort(blocks, function(a, b) return a.len > b.len or (a.len == b.len and a.first < b.first) end)
	local left = n
	for _, blk in ipairs(blocks) do
		if left == 0 then break end
		local m = math.min(left, math.floor(blk.len / len))
		local first = blk.first + math.floor((blk.len - m * len) / 2)
		for r = 0, m - 1 do
			for j = 1, len do
				nodes[first + r * len + j - 1].ramp = {index = j, up = ramps > 0}
			end
		end
		left = left - m
	end
	local y = 0
	for _, nd in ipairs(nodes) do
		if nd.ramp and not nd.ramp.up then
			-- going down: the ramp lies one level lower, rising backwards
			nd.y = y - 1
			if nd.ramp.index == len then y = y - 1 end
		else
			nd.y = y
			if nd.ramp and nd.ramp.index == len then y = y + 1 end
		end
	end
	return true
end

return route
