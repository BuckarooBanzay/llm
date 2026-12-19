---
name: bridge_road
description: Roads, paths and bridges: terrain-following roads, crossings over rivers and valleys, railings, pillars, ramps
keywords: bridge, road, path, street, viaduct, causeway, highway, trail, footpath
---
## Plan
- Find both ends: the player's position and pointed node, or ask only if no end is clear. Long roads: split
  them into straight sections (x or z direction) with corners.
- get_heightmap along the route: where the ground falls away more than ~3 below the road or there is water,
  build a bridge; elsewhere a road on the ground.
- Sizes: footpath 1-2 wide, road 3-5 wide, bridge deck = road width + 2 for railings. Bridges sit 2-4 above
  the water so boats pass.
- Materials from suggest_palette: road = gravel, cobble, stone bricks or planks; edges = a contrasting stone;
  bridge = planks or stone with matching fence/wall railings and log or stone pillars; lights on posts.

## Build (build_script with the functions below)
1. Roads: road(...) per straight section; it follows the ground, never climbs more than 1 per node, fills
   gaps below and clears 3 nodes above (trees, overhangs). Continue the next section at the height it returns.
   Turn single steps into stairs or slabs afterwards if the road is for walking.
2. Bridges: bridge(...) for the span; pillars reach down to the ground under water. Add ramps (road(...)
   or stairs) from both banks to the deck height, leave the railing open at the ends.
3. Lights about every 8 nodes: on railing posts or lamp posts beside the road (not on the road).

## Check
- render_view from the side along a bridge and from the top along the road: no gaps, no step higher than 1,
  both ends reach the ground.

```lua helpers
-- Road along the straight line from (x1,z1) to (x2,z2) (same x or same z), w wide (centered on the line),
-- on the ground: it starts at the ground height at (x1,z1) (or at y0 if given), follows the ground but
-- changes at most 1 per node, fills gaps below with surface, uses edge (optional) on both edges and clears
-- clear_h (default 3) nodes above. Returns the height of its last node.
function road(x1, z1, x2, z2, w, surface, edge, y0, clear_h)
	if x1 ~= x2 and z1 ~= z2 then error("road: the line must run along x or z", 2) end
	w, clear_h = w or 3, clear_h or 3
	local len = math.max(math.abs(x2 - x1), math.abs(z2 - z1))
	local dx = x2 > x1 and 1 or (x2 < x1 and -1 or 0)
	local dz = z2 > z1 and 1 or (z2 < z1 and -1 or 0)
	local half = math.floor(w / 2)
	local h = y0 or ground(x1, z1)
	if not h then error("road: no ground at the start, pass y0", 2) end
	for t = 0, len do
		local cx, cz = x1 + dx * t, z1 + dz * t
		local g = ground(cx, cz, h - 16, h + 16)
		if g then h = math.max(h - 1, math.min(h + 1, g)) end
		for o = -half, w - 1 - half do
			local x, z = cx + dz * o, cz + dx * o
			local node = (edge and w > 2 and (o == -half or o == w - 1 - half)) and edge or surface
			local gg = ground(x, z, h - 16, h - 1)
			if gg and gg < h - 1 then fill(x, gg + 1, z, x, h - 1, z, surface) end
			set(x, h, z, node)
			clear(x, h + 1, z, x, h + clear_h, z)
		end
	end
	return h
end

-- Bridge deck along the straight line from (x1,z1) to (x2,z2) at height y, w wide (centered, including the
-- railings), railing (fence or wall, optional) on both edges at y + 1, and pillars of support (optional) under
-- both edges every spacing nodes (default 6) down to the ground, through water.
function bridge(x1, z1, x2, z2, y, w, deck, railing, support, spacing)
	if x1 ~= x2 and z1 ~= z2 then error("bridge: the line must run along x or z", 2) end
	w, spacing = w or 5, spacing or 6
	local len = math.max(math.abs(x2 - x1), math.abs(z2 - z1))
	local dx = x2 > x1 and 1 or (x2 < x1 and -1 or 0)
	local dz = z2 > z1 and 1 or (z2 < z1 and -1 or 0)
	local half = math.floor(w / 2)
	local lo, hi = -half, w - 1 - half
	for t = 0, len do
		local cx, cz = x1 + dx * t, z1 + dz * t
		for o = lo, hi do
			local x, z = cx + dz * o, cz + dx * o
			set(x, y, z, deck)
			clear(x, y + 1, z, x, y + 3, z)
			if railing and (o == lo or o == hi) then set(x, y + 1, z, railing) end
			if support and (o == lo or o == hi) and t % spacing == 0 then
				-- down through air and liquids to the first other node
				local b = y - 1
				local name = get(x, b, z)
				while b > y - 64 and (name == "air" or name:find("water") or name:find("lava")) do
					b = b - 1
					name = get(x, b, z)
				end
				if b < y - 1 then fill(x, b + 1, z, x, y - 1, z, support) end
			end
		end
	end
end
```
