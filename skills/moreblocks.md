---
name: moreblocks
description: Smooth and gentle roofs with moreblocks slopes (hip, valley and L-shaped roofs) and fine trim with panels, microblocks and thin slabs
keywords: roof, slope, valley, eaves, trim, beam, microblock, moreblocks
requires: moreblocks
---
## Roofs: use slope_roof / hip_roof below instead of the roof tool
They pick the right piece (slope, outer corner, inner corner) and facing for every cell, so hips and
valleys close without gaps, and they can build half as steep roofs. Give them the rectangle or the cells
of the WALLS and y = one above the wall top; the overhang (default 1) is added around it and hangs lower.
- pitch 1: 45 degrees, rises 1 per row. pitch 0.5: half slopes, rises 1 per 2 rows (wide or low buildings,
  sheds, porches). A gable roof on a 9 wide house rises 5 at pitch 1, 3 at pitch 0.5.
- shape = "stair": the same roof from stairs and stair corners (pitch 1 only), a stepped look.
- Gable roofs need end walls: gable = a node fills them. Ridge cells on odd widths get a block or a slab.
- L, T and U-shaped houses: hip_roof with all wall cells in one call; the valleys get inner corners.
- Slopes are hollow below: add a ceiling (fill at the wall top) if the attic should not be open.

## Shape names (mb_shape(material, kind, variant) finds them; nil if the material has none)
moreblocks:<kind>_<material><variant>, e.g. moreblocks:slope_wood_outer_half. Materials of other mods
keep their mod: <mod>:<kind>_<material>. Not every material is cut: check the result.
- slope: "" (45 degrees), _half + _half_raised (two nodes per 1 rise), _outer / _inner (+ _half /
  _half_raised) hip and valley corners, _cut / _outer_cut / _inner_cut diagonal variants (decoration only).
- stair: "", _half (left half), _right_half, _outer, _inner, _alt (thin, open below).
- slab: "" (8/16), _1, _2, _quarter (4/16), _three_quarter, _14, _15 (n/16 thick), _two_sides,
  _three_sides, _three_sides_u (thin edges, e.g. a tub or trough).
- panel: half high, half deep strip ("" = 8/16, _1 ... _15 thinner/thicker): beams, fascia, low walls.
- micro: a quarter of a node ("", _1 ... _15): posts, corner details, small furniture.

## Orientation (facing = the side the node's front/low side faces)
- Slopes and stairs climb toward the side opposite facing (facing south climbs north). _outer: only the
  corner at the back-left is high; _inner: only the front-right corner is low (as seen from the facing side).
- Panels and micros sit at the BACK (the side opposite facing) in the lower half; param2 {facing="south",
  upside_down=true} puts them in the upper half (beams under a ceiling, fascia under the eaves).
- Slabs lie at the bottom; upside_down=true puts them at the top. For vertical slabs and panels (on a
  wall) read the orientations get_node_def lists.

## Trim ideas
- Eaves fascia: panel_<wood> upside down along the lowest roof row, facing outward.
- Beams: panels or micros of a log or dark wood under ceilings and along wall tops.
- Window sills: slab_<stone>_2 or panel below the window, outside. Chimney cap: slab on top.
- Ridge cap: a row of slabs or micros of a contrasting material along the ridge.

## Check
- render_view from two corners at roof height: no holes at hips and valleys, gable ends closed.
- Read 'oriented' in the result: slopes climb toward the ridge.

```lua helpers
local OPP = {north = "south", south = "north", east = "west", west = "east"}
-- left as seen from the facing side, looking at the node
local LEFT = {south = "west", west = "north", north = "east", east = "south"}
local CBIT = {["north,east"] = 1, ["south,east"] = 2, ["south,west"] = 4, ["north,west"] = 8}
local FACINGS = {"south", "west", "north", "east"}

-- bit of the corner where sides a and b meet
local function corner(a, b)
	return CBIT[a .. "," .. b] or CBIT[b .. "," .. a]
end

-- high corner bits -> facing, for slopes (two high), outer corners (one high), inner corners (one low)
local SLOPE, OUTER, INNER = {}, {}, {}
for _, f in ipairs(FACINGS) do
	local far, left, right = OPP[f], LEFT[f], OPP[LEFT[f]]
	SLOPE[corner(far, left) + corner(far, right)] = f
	OUTER[corner(far, left)] = f
	INNER[15 - corner(f, right)] = f
end

local function nbits(n)
	local c = 0
	while n > 0 do
		c = c + n % 2
		n = math.floor(n / 2)
	end
	return c
end

-- Node name of a moreblocks shape of material (a full node name like "default:wood"): kind "slope",
-- "stair", "slab", "panel" or "micro", variant e.g. "_half", "_outer", "_1" (default ""). nil if the
-- material has no such shape.
function mb_shape(material, kind, variant)
	if type(material) ~= "string" then error("mb_shape: material must be a node name", 2) end
	local mod, sub = material:match("^([%w_]+):([%w_]+)$")
	if not mod then error("mb_shape: material must be a node name like default:wood", 2) end
	for _, m in ipairs({mod, "moreblocks"}) do
		local n = exists(m .. ":" .. kind .. "_" .. sub .. (variant or ""))
		if n then return n end
	end
	return nil
end

local function parse_opts(opts, fname)
	opts = opts or {}
	if type(opts) ~= "table" then error(fname .. ": opts must be a table", 3) end
	local o = {
		pitch = opts.pitch or 1,
		overhang = opts.overhang or 1,
		shape = opts.shape or "slope",
		gable = opts.gable,
		style = opts.style or "gable",
		axis = opts.axis,
	}
	if o.pitch ~= 1 and o.pitch ~= 0.5 then error(fname .. ": pitch must be 1 or 0.5", 3) end
	if type(o.overhang) ~= "number" or o.overhang < 0 or o.overhang > 3 or o.overhang % 1 ~= 0 then
		error(fname .. ": overhang must be 0, 1, 2 or 3", 3)
	end
	if o.shape ~= "slope" and o.shape ~= "stair" then error(fname .. ": shape must be slope or stair", 3) end
	if o.shape == "stair" and o.pitch ~= 1 then error(fname .. ": stair roofs only with pitch 1", 3) end
	if o.style ~= "gable" and o.style ~= "hip" then error(fname .. ": style must be gable or hip", 3) end
	if o.axis ~= nil and o.axis ~= "x" and o.axis ~= "z" then error(fname .. ": axis must be x or z", 3) end
	return o
end

-- the pieces of a roof: {slope = {node[, raised node]}, outer = ..., inner = ..., block =, slab =}
local function roof_nodes(material, o, fname)
	local function need(kind, variant)
		local n = mb_shape(material, kind, variant)
		if not n then
			error(fname .. ": " .. material .. " has no " .. kind .. variant .. " (not every material is cut; "
				.. "try another or check with mb_shape)", 4)
		end
		return n
	end
	local t = {block = exists(material)}
	if not t.block then error(fname .. ": unknown node " .. material, 4) end
	t.slab = mb_shape(material, "slab", "") or t.block
	if o.shape == "stair" then
		t.slope, t.outer, t.inner = {need("stair", "")}, {need("stair", "_outer")}, {need("stair", "_inner")}
	else
		local v = o.pitch == 0.5 and {"_half", "_half_raised"} or {""}
		t.slope, t.outer, t.inner = {}, {}, {}
		for i, s in ipairs(v) do
			t.slope[i] = need("slope", s)
			t.outer[i] = need("slope", "_outer" .. s)
			t.inner[i] = need("slope", "_inner" .. s)
		end
	end
	return t
end

-- Builds the roof over cells (list of {x, z}) from the distance field D(x, z) (rows to the roof edge, 0
-- outside). yb = node y of the lowest row. Returns the node y of each cell (key x*100000+z) and the top y.
local function build(cells, D, yb, nodes, pitch)
	local placed, top = {}, yb
	for _, c in ipairs(cells) do
		local x, z = c[1], c[2]
		local function ch(dx, dz)
			return math.min(D(x, z), D(x + dx, z), D(x, z + dz), D(x + dx, z + dz))
		end
		local h = {ch(1, 1), ch(1, -1), ch(-1, -1), ch(-1, 1)} -- NE, SE, SW, NW
		local m, M = math.min(h[1], h[2], h[3], h[4]), math.max(h[1], h[2], h[3], h[4])
		local high = 0
		for i, b in ipairs({1, 2, 4, 8}) do
			if h[i] == M then high = high + b end
		end
		local kind, facing
		if M - m == 1 then
			local n = nbits(high)
			if n == 2 and SLOPE[high] then kind, facing = "slope", SLOPE[high]
			elseif n == 1 then kind, facing = "outer", OUTER[high]
			elseif n == 3 then kind, facing = "inner", INNER[high]
			end
		end
		local ny
		if kind then
			if pitch == 1 then
				ny = yb + m
				set(x, ny, z, nodes[kind][1], facing)
			else
				ny = yb + math.floor(m / 2)
				set(x, ny, z, nodes[kind][m % 2 + 1], facing)
			end
		else
			-- flat (ridge of an odd width) or an irregular cell: top at height M rows
			local t = M
			if t == 0 then
				ny = yb
				set(x, ny, z, nodes.slab)
			elseif pitch == 1 then
				ny = yb + t - 1
				set(x, ny, z, nodes.block)
			elseif t % 2 == 0 then
				ny = yb + t / 2 - 1
				set(x, ny, z, nodes.block)
			else
				ny = yb + (t - 1) / 2
				set(x, ny, z, nodes.slab)
			end
		end
		placed[x * 100000 + z] = ny
		if ny > top then top = ny end
	end
	return placed, top
end

-- Roof of moreblocks slopes over the walls from (x1, z1) to (x2, z2), starting at y = one above the wall
-- top. opts (all optional): style "gable" (default) or "hip"; axis "x"/"z" = ridge direction of a gable
-- (default the longer side); pitch 1 (default, 45 degrees) or 0.5 (half as steep); overhang rows beyond the
-- walls (default 1, hanging lower); shape "slope" (default) or "stair"; gable = node for the gable end
-- walls (default none). Returns the node y of the ridge.
function slope_roof(x1, z1, x2, z2, y, material, opts)
	local o = parse_opts(opts, "slope_roof")
	if x2 < x1 then x1, x2 = x2, x1 end
	if z2 < z1 then z1, z2 = z2, z1 end
	local nodes = roof_nodes(material, o, "slope_roof")
	local oh = o.overhang
	local X1, X2, Z1, Z2 = x1 - oh, x2 + oh, z1 - oh, z2 + oh
	local axis = o.axis or ((x2 - x1 >= z2 - z1) and "x" or "z")
	local D
	if o.style == "hip" then
		D = function(x, z)
			return math.max(0, math.min(x - X1 + 1, X2 - x + 1, z - Z1 + 1, Z2 - z + 1))
		end
	elseif axis == "x" then
		D = function(_, z) return math.max(0, math.min(z - Z1 + 1, Z2 - z + 1)) end
	else
		D = function(x, _) return math.max(0, math.min(x - X1 + 1, X2 - x + 1)) end
	end
	local cells = {}
	for x = X1, X2 do
		for z = Z1, Z2 do cells[#cells + 1] = {x, z} end
	end
	local placed, top = build(cells, D, y - math.floor(oh * o.pitch), nodes, o.pitch)
	if o.gable and o.style == "gable" then
		local gable = o.gable
		local function wall(x, z)
			local ny = placed[x * 100000 + z]
			if ny and ny - 1 >= y then fill(x, y, z, x, ny - 1, z, gable) end
		end
		if axis == "x" then
			for z = z1, z2 do wall(x1, z) wall(x2, z) end
		else
			for x = x1, x2 do wall(x, z1) wall(x, z2) end
		end
	end
	return top
end

-- Hip roof of moreblocks slopes over any wall footprint: cells = list of {x, z} (L, T, U-shaped and
-- other houses), y = one above the wall top. Valleys get inner corners. opts: pitch, overhang, shape as
-- for slope_roof. Returns the node y of the ridge.
function hip_roof(cells, y, material, opts)
	local o = parse_opts(opts, "hip_roof")
	if type(cells) ~= "table" or #cells == 0 then error("hip_roof: cells must be a list of {x, z}", 2) end
	local nodes = roof_nodes(material, o, "hip_roof")
	local oh = o.overhang
	-- the footprint grown by the overhang (corners included)
	local set_, list = {}, {}
	local minx, maxx, minz, maxz = math.huge, -math.huge, math.huge, -math.huge
	for _, c in ipairs(cells) do
		if type(c) ~= "table" or type(c[1]) ~= "number" or type(c[2]) ~= "number" then
			error("hip_roof: cells must be a list of {x, z}", 2)
		end
		for dx = -oh, oh do
			for dz = -oh, oh do
				local x, z = c[1] + dx, c[2] + dz
				local k = x * 100000 + z
				if not set_[k] then
					set_[k] = true
					list[#list + 1] = {x, z}
					minx, maxx = math.min(minx, x), math.max(maxx, x)
					minz, maxz = math.min(minz, z), math.max(maxz, z)
				end
			end
		end
	end
	if (maxx - minx + 3) * (maxz - minz + 3) > 20000 then error("hip_roof: footprint too large", 2) end
	-- distance to the edge: rows (8 neighbours) to the nearest cell outside the roof
	local dist, queue, head = {}, {}, 1
	for x = minx - 1, maxx + 1 do
		for z = minz - 1, maxz + 1 do
			local k = x * 100000 + z
			if not set_[k] then
				dist[k] = 0
				queue[#queue + 1] = {x, z}
			end
		end
	end
	while head <= #queue do
		local c = queue[head]
		head = head + 1
		local d = dist[c[1] * 100000 + c[2]]
		for dx = -1, 1 do
			for dz = -1, 1 do
				local x, z = c[1] + dx, c[2] + dz
				local k = x * 100000 + z
				if dist[k] == nil and x >= minx and x <= maxx and z >= minz and z <= maxz then
					dist[k] = d + 1
					queue[#queue + 1] = {x, z}
				end
			end
		end
	end
	local function D(x, z) return dist[x * 100000 + z] or 0 end
	local _, top = build(list, D, y - math.floor(oh * o.pitch), nodes, o.pitch)
	return top
end
```
