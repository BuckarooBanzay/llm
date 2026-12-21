---
name: factory_bridges
description: Industrial steel catwalks, gantries, platforms, steel stairs, caged ladders and trapdoors (factory_bridges)
keywords: catwalk, walkway, gantry, mezzanine, steel bridge, steel platform, steel stairs, steel ladder, industrial, factory, factory_bridges
requires: factory_bridges
---
## Use the build_script functions below
The node names (b05, b09, ...) do not say where their railing is, and every edge and corner of a deck needs
another variant and facing. steel_deck, catwalk and steel_railing pick them for you; steel_stairs and
steel_ladder build whole runs. Set nodes by hand only for single parts.

## Levels
- A deck at height y is a thin slab at the BOTTOM of node y: you walk at the same height as on a solid
  block at y-1, so a deck at y continues a floor whose top block is at y-1 without a step. Keep y+1 free.
- Steel stairs climb 1 per node. steel_stairs(x, y, z, ...) starts on the level y (floor top at y-1 or a
  deck at y) and returns the position of the upper level's first deck cell (a deck at y + steps).
- The railings stand inside the deck nodes on their outer edges, about 1 node high.

## Build order
1. Supports and walls the decks lean on (support() under the deck, every 3-5 nodes along long spans).
2. steel_stairs and steel_ladder.
3. steel_deck / catwalk for each level, in ONE call per level with all its cells: decks leave their railing
   open by themselves where a steel stair or a ladder top arrives, and join decks already there. To change
   a deck, call steel_deck again with all of its cells. A deck cell where a stair or ladder arrives is open
   on that side, often a plain b00 when its other sides join more deck: that is correct, never put a
   railing on it by hand.
4. Trapdoors (d00) in deck cells, after the deck.

## Parts (orientation: facing = the near side; "far" is the side opposite facing; left/right as seen
## looking at the node from the facing side)
- Decks factory_bridges:b00 (plain), b01-b12 (with railings and posts), railings without a deck a01-a12
  (same shapes as b01-b12, for a railing on an existing floor). b05 = railing on the far side, b09 = far +
  left, b11 = left + right, b12 = far + left + right; b01-b04 and the rest add corner posts. Example:
  b05 facing=south has its railing on the NORTH edge of the cell.
- a05dia: a railing diagonally across the node, from the near-left to the far-right corner (45 degree edges).
- Stairs c00 (no railing), c01 (left), c02 (right), c03 (both): facing = the low side, they climb toward the
  far side. They reach a little into the node above them and the node in front of their top step (under
  the next stair): keep those free, never fill below a stair run.
- a13 / a14 / a15: slanted handrail (left / right / both) in the node ABOVE an ordinary 1-high stair
  (stairs:stair_*) with the same facing, for steel handrails on normal stairs. The build reports that they
  reach into the stair below: that is expected.
- Ladders: s00 open, s01 caged, rungs on the far side (facing = away from the wall they climb). Top pieces
  at the level you step off: s02 (cage top, step off over the far side; not climbable), s03 / s04 / s05
  (climbable, exit to the right / left / both sides, as seen while climbing).
- Trapdoor d00: lies in a deck cell, hinge on the far side, right-click opens it. Never set d01 (the
  open trapdoor) or the alias names a00, s06.
- Support columns: factory_bridges:a04 (four thin posts) stacked, or a solid steel node from the palette.

## Typical builds
- Catwalk along a wall or machine: catwalk(...) 1-2 wide, railing on the open side, open = {"<wall side>"}
  if the wall itself is the guard.
- Platform with access: steel_stairs up to the platform level, then steel_deck/catwalk with the cell the
  stairs return as part of it. Long climbs: landings of 2-3 deck cells every 6-8 steps.
- Ladder to a gantry: steel_ladder up the side of the deck (toward = the deck), top "ahead"; or a ladder
  shaft through the deck with top "none" and a d00 trapdoor in the deck cell above the ladder.
- Steel bridge between buildings: catwalk 2-3 wide between the two door openings, open = the two ends,
  support() columns if the span is longer than ~6.

## Check
- render_view from above: railings only on the outer edges, gaps where stairs, ladders and doors arrive.
  Before you "fix" a railing gap, check whether a stair or ladder arrives there (then it must stay open).
- render_view from the side: stairs climb without gaps to the deck, nothing in the 2 nodes above them.

```lua helpers
local FB = "factory_bridges:"
local ORDER = {"north", "east", "south", "west"}
local DIRS = {north = {0, 1}, east = {1, 0}, south = {0, -1}, west = {-1, 0}}
local BIT = {north = 1, east = 2, south = 4, west = 8}
local OPP = {north = "south", south = "north", east = "west", west = "east"}
-- left as seen from the facing side, looking at the node
local LEFT = {south = "west", west = "north", north = "east", east = "south"}
-- facing of a facedir node by param2 (horizontal rotations)
local P2F = {[0] = "south", [1] = "west", [2] = "north", [3] = "east"}
-- corners: the two sides that meet there and the bit
local CORNERS = {{"north", "east", 1}, {"south", "east", 2}, {"south", "west", 4}, {"north", "west", 8}}

-- variants at rotation 0, in relative sides: rails, corner posts
local VARIANTS = {
	{"00", {}, {}},
	{"01", {}, {{"far", "left"}}},
	{"02", {}, {{"far", "left"}, {"far", "right"}}},
	{"03", {}, {{"far", "left"}, {"far", "right"}, {"near", "right"}}},
	{"04", {}, {{"far", "left"}, {"far", "right"}, {"near", "right"}, {"near", "left"}}},
	{"05", {"far"}, {}},
	{"06", {"far"}, {{"near", "right"}}},
	{"07", {"far"}, {{"near", "left"}}},
	{"08", {"far"}, {{"near", "right"}, {"near", "left"}}},
	{"09", {"far", "left"}, {}},
	{"10", {"far", "left"}, {{"near", "right"}}},
	{"11", {"left", "right"}, {}},
	{"12", {"far", "left", "right"}, {}},
}

local function corner_bit(a, b)
	for _, c in ipairs(CORNERS) do
		if (c[1] == a and c[2] == b) or (c[1] == b and c[2] == a) then return c[3] end
	end
end

-- rails + 16 * posts -> {suffix, facing}
local LOOKUP = {}
for _, facing in ipairs({"south", "west", "north", "east"}) do
	local abs = {far = OPP[facing], near = facing, left = LEFT[facing], right = OPP[LEFT[facing]]}
	for _, v in ipairs(VARIANTS) do
		local rails, posts = 0, 0
		for _, r in ipairs(v[2]) do rails = rails + BIT[abs[r]] end
		for _, p in ipairs(v[3]) do posts = posts + corner_bit(abs[p[1]], abs[p[2]]) end
		local key = rails + 16 * posts
		LOOKUP[key] = LOOKUP[key] or {v[1], facing}
	end
end

local function has(n, b) return math.floor(n / b) % 2 == 1 end

local function bits(n)
	local c = 0
	for _, b in ipairs({1, 2, 4, 8}) do if has(n, b) then c = c + 1 end end
	return c
end

-- the variant with exactly these rails and as many of the wanted posts as one has
local function pick(rails, posts)
	local best, best_n
	for p = 0, 15 do
		local subset = true
		for _, b in ipairs({1, 2, 4, 8}) do
			if has(p, b) and not has(posts, b) then subset = false end
		end
		local v = subset and LOOKUP[rails + 16 * p]
		if v and (not best or bits(p) > best_n) then best, best_n = v, bits(p) end
	end
	return best
end

-- kind letter and number of a factory_bridges node
local function fb_kind(name)
	if type(name) ~= "string" then return nil end
	local k, n = name:match("^factory_bridges:([abcds])(%d%d)$")
	return k, tonumber(n)
end

-- a deck, trapdoor or straight railing: walkable at this level
local function walkable_part(name)
	local k, n = fb_kind(name)
	return k == "b" or k == "d" or (k == "a" and n <= 12)
end

local function parse_open(open, fname)
	if type(open) == "string" then open = {open} end
	local sides, cells = {}, {}
	for _, o in ipairs(open or {}) do
		if type(o) == "string" then
			if not BIT[o] then error(fname .. ": open: unknown side '" .. o .. "'", 3) end
			sides[o] = true
		elseif type(o) == "table" and type(o[1]) == "number" and type(o[2]) == "number" then
			local key = o[1] .. "," .. o[2]
			cells[key] = cells[key] or {}
			if o[3] ~= nil then
				if not BIT[o[3]] then error(fname .. ": open: unknown side '" .. tostring(o[3]) .. "'", 3) end
				cells[key][o[3]] = true
			else
				for _, s in ipairs(ORDER) do cells[key][s] = true end
			end
		else
			error(fname .. ": open entries are sides (\"north\") or cells {x, z} / {x, z, \"north\"}", 3)
		end
	end
	return sides, cells
end

-- whether a steel stair or a ladder arrives at cell (x, z) of level y from the neighbour in direction s
local function arrives(x, z, y, s)
	local d = DIRS[s]
	local nx, nz = x + d[1], z + d[2]
	-- stair below climbing up to this cell, or a stair at this level climbing away from it
	local name, p2 = get(nx, y - 1, nz)
	if fb_kind(name) == "c" and P2F[(p2 or 0) % 4] == s then return true end
	name, p2 = get(nx, y, nz)
	if fb_kind(name) == "c" and P2F[(p2 or 0) % 4] == OPP[s] then return true end
	-- ladder ending at this level or one below
	if fb_kind(name) == "s" or fb_kind((get(nx, y - 1, nz))) == "s" then return true end
	return false
end

local function layout(cells, y, open, prefix, fname)
	if type(cells) ~= "table" or #cells == 0 then error(fname .. ": cells must be a list of {x, z}", 3) end
	if type(y) ~= "number" then error(fname .. ": y must be a number", 3) end
	local in_set = {}
	for _, c in ipairs(cells) do
		if type(c) ~= "table" or type(c[1]) ~= "number" or type(c[2]) ~= "number" then
			error(fname .. ": cells must be a list of {x, z}", 3)
		end
		in_set[c[1] .. "," .. c[2]] = true
	end
	local o_sides, o_cells = parse_open(open, fname)
	local function joined(x, z)
		return in_set[x .. "," .. z] or walkable_part((get(x, y, z)))
	end
	local count = 0
	for _, c in ipairs(cells) do
		local x, z = c[1], c[2]
		local oc = o_cells[x .. "," .. z] or {}
		local rails, posts, link = 0, 0, {}
		for _, s in ipairs(ORDER) do
			local d = DIRS[s]
			link[s] = joined(x + d[1], z + d[2])
			if not link[s] and not o_sides[s] and not oc[s] and not arrives(x, z, y, s) then
				rails = rails + BIT[s]
			end
		end
		-- posts at inner corners: both sides joined, the diagonal cell not
		for _, cn in ipairs(CORNERS) do
			local a, b = DIRS[cn[1]], DIRS[cn[2]]
			if link[cn[1]] and link[cn[2]] and not joined(x + a[1] + b[1], z + a[2] + b[2]) then
				posts = posts + cn[3]
			end
		end
		local v = pick(rails, posts)
		if not v then
			-- railing on all four sides: no such node, leave the south side open
			print(fname .. ": cell " .. x .. "," .. z .. " is closed on all sides, left its south side open")
			v = pick(rails - BIT.south, 0)
		end
		if prefix == "b" or v[1] ~= "00" then
			set(x, y, z, FB .. prefix .. v[1], v[2])
			count = count + 1
		end
	end
	return count
end

-- Steel deck at height y on the cells (list of {x, z}; any shape: L, ring, cross), with railings on all
-- outer edges and posts at inner corners. Edges next to other decks, a steel stair or a ladder top stay
-- open. open: optional list of sides ("north": no railing on any north edge) and cells {x, z} (no railing
-- there) or {x, z, "east"} (that side only). Returns the number of nodes set.
function steel_deck(cells, y, open)
	return layout(cells, y, open, "b", "steel_deck")
end

-- Rectangular steel deck from (x1, z1) to (x2, z2) at height y, like steel_deck (open: the same).
function catwalk(x1, z1, x2, z2, y, open)
	if x2 < x1 then x1, x2 = x2, x1 end
	if z2 < z1 then z1, z2 = z2, z1 end
	local cells = {}
	for x = x1, x2 do
		for z = z1, z2 do cells[#cells + 1] = {x, z} end
	end
	return layout(cells, y, open, "b", "catwalk")
end

-- Railings without a deck (a01-a12) on an existing floor whose top block is at y-1: cells = the walkable
-- floor cells at height y (the railings stand in their outer edges; cells without railing are not
-- touched). open: as for steel_deck.
function steel_railing(cells, y, open)
	return layout(cells, y, open, "a", "steel_railing")
end

-- Steel stairs: steps stairs from (x, y, z), one up per node toward climbs ("north", ...), starting on
-- level y. rails: "both" (default), "left", "right" or "none" (as seen walking up). Clears 2 nodes above
-- each step. Returns x, y, z of the upper level's first deck cell.
function steel_stairs(x, y, z, climbs, steps, rails)
	local d = DIRS[climbs]
	if not d then error("steel_stairs: climbs must be north, south, east or west", 2) end
	if type(steps) ~= "number" or steps < 1 then error("steel_stairs: steps must be at least 1", 2) end
	local node = ({both = "c03", left = "c01", right = "c02", none = "c00"})[rails or "both"]
	if not node then error("steel_stairs: rails must be both, left, right or none", 2) end
	for i = 0, steps - 1 do
		local sx, sy, sz = x + i * d[1], y + i, z + i * d[2]
		clear(sx, sy + 1, sz, sx, sy + 2, sz)
		set(sx, sy, sz, FB .. node, OPP[climbs])
	end
	return x + steps * d[1], y + steps, z + steps * d[2]
end

-- Steel ladder in column (x, z) from y1 (its floor level) up to the level y2 you step off at. toward =
-- the side its rungs are on (the wall or deck it climbs). top at y2: "ahead" (default, cage top, step off
-- toward 'toward'), "left", "right", "both" (exits to the sides, as seen while climbing) or "none" (stops
-- at y2-1, e.g. under a d00 trapdoor). cage = false: open ladder (s00) and no top piece.
function steel_ladder(x, z, y1, y2, toward, top, cage)
	if not DIRS[toward] then error("steel_ladder: toward must be north, south, east or west", 2) end
	if type(y1) ~= "number" or type(y2) ~= "number" or y2 <= y1 then
		error("steel_ladder: y2 must be above y1", 2)
	end
	local facing = OPP[toward]
	local top_node = ({ahead = "s02", right = "s03", left = "s04", both = "s05", none = false})[top or "ahead"]
	if top_node == nil then error("steel_ladder: top must be ahead, left, right, both or none", 2) end
	local body = cage == false and "s00" or "s01"
	for y = y1, y2 - 1 do set(x, y, z, FB .. body, facing) end
	if top_node and cage ~= false then set(x, y2, z, FB .. top_node, facing) end
end

-- Support column under the deck cell (x, z) at height y: node (default factory_bridges:a04, four thin
-- posts) from the ground up to y-1 (at most 32 deep). Returns the number of nodes set.
function support(x, z, y, node)
	node = node or FB .. "a04"
	local g = ground(x, z, y - 33, y - 1)
	if not g then
		print("support: no ground within 32 below " .. x .. "," .. z)
		return 0
	end
	if g >= y - 1 then return 0 end
	fill(x, g + 1, z, x, y - 1, z, node)
	return y - 1 - g
end
```
