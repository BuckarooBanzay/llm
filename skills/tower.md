---
name: tower
description: Towers, lighthouses, keeps, turrets and spires: shaft, floors, stairs or ladders, windows, top
keywords: tower, lighthouse, turret, spire, watchtower, minaret, belfry
---
## Plan
- Round (radius 3-5) or square (5x5 to 9x9 outside), 15-40 nodes high unless asked otherwise. Place it near
  the player, not on them.
- Read the terrain with get_heightmap. The base sits on the highest ground in the footprint; fill gaps below
  it down to the terrain.
- Materials from suggest_palette: main stone/brick, a contrasting trim, glass, light, a door, stairs of the
  main material.

## Build (one build_script is best)
1. Plinth: 2 nodes high and 1 wider than the shaft, in the trim material.
2. Shaft: hollow cylinder (round) or walls (square). A trim ring every 6-8 nodes breaks up the height.
3. Floors every 5-6 nodes, each with an opening for the way up.
4. Way up:
   - inside width up to 3: ladders on one inner wall, attach = the direction of that wall, continuous from the
     ground floor to the top, with a 1x1 opening in every floor above them.
   - wider (square towers): wall_stair(...) for each storey, after the floors; it runs along the inner walls
     with landings in the corners and cuts the headroom into the floors. Start each storey's stair where the
     one below ended. Round towers: ladders, or a square stairwell inside.
5. Door: 1x2 gap at the ground floor facing the player, then place_item with facing = the outside direction.
6. Windows: narrow 1x2 slits on each side of every floor, staggered between floors.
7. Top: battlements (battlements(...) or round_battlements(...)), a cone roof (shrinking rings or the roof tool
   with hip style), or for a lighthouse a glass lantern room with light sources inside.
8. Lights on every floor (attach = a wall) and at the top.

## Check
- Read 'oriented' and the stair warnings: every step of a flight climbs the same way around the tower.
- render_view from a side and from the top: the way up is continuous from the door to the top.

```lua helpers
-- Stair around the edge of the open area x1..x2, z1..z2 inside the walls (at least 3x3), counter-clockwise
-- (east first), one step per node from height y1 up to the floor at y2 (the last step's top), with a
-- landing_node block at each corner and 3 nodes of headroom cut above every step. Call it after the floors:
-- it cuts holes into them.
-- Returns the position on top of the last step ({x, y, z}), where the next storey's stair starts.
function wall_stair(x1, z1, x2, z2, y1, y2, stair, landing_node)
	if x2 < x1 then x1, x2 = x2, x1 end
	if z2 < z1 then z1, z2 = z2, z1 end
	if x2 - x1 < 2 or z2 - z1 < 2 then error("wall_stair: the area must be at least 3x3", 2) end
	if y2 <= y1 then error("wall_stair: y2 must be above y1", 2) end
	if not landing_node then error("wall_stair: landing_node (a full block) is missing", 2) end
	-- the ring of positions, each with the direction walked along it
	local ring = {}
	for x = x1, x2 - 1 do ring[#ring + 1] = {x, z1, "east"} end
	for z = z1, z2 - 1 do ring[#ring + 1] = {x2, z, "north"} end
	for x = x2, x1 + 1, -1 do ring[#ring + 1] = {x, z2, "west"} end
	for z = z2, z1 + 1, -1 do ring[#ring + 1] = {x1, z, "south"} end
	local function corner(x, z)
		return (x == x1 or x == x2) and (z == z1 or z == z2)
	end
	local h, i = y1, 2
	local last
	while h < y2 do
		local p = ring[(i - 1) % #ring + 1]
		local x, z = p[1], p[2]
		if corner(x, z) then
			set(x, h - 1, z, landing_node)
			clear(x, h, z, x, h + 2, z)
		else
			set(x, h, z, stair, {climbs = p[3]})
			clear(x, h + 1, z, x, h + 3, z)
			h = h + 1
		end
		last = {x = x, y = h, z = z}
		i = i + 1
	end
	return last
end

-- Battlements on the square wall ring x1..x2, z1..z2: a full parapet row at y and every other block at y + 1.
function battlements(x1, z1, x2, z2, y, node)
	walls(x1, y, z1, x2, y, z2, node)
	if x2 < x1 then x1, x2 = x2, x1 end
	if z2 < z1 then z1, z2 = z2, z1 end
	for x = x1, x2 do
		for z = z1, z2 do
			if (x == x1 or x == x2 or z == z1 or z == z2) and (x + z) % 2 == 0 then
				set(x, y + 1, z, node)
			end
		end
	end
end

-- Battlements on a round tower of radius r around (cx, cz): a ring at y and every other block at y + 1.
function round_battlements(cx, cz, r, y, node)
	cylinder(cx, y, cz, r, 1, node, true)
	local outer, inner = (r + 0.5) ^ 2, (r - 0.5) ^ 2
	for x = -r, r do
		for z = -r, r do
			local d2 = x * x + z * z
			if d2 <= outer and d2 > inner and (x + z) % 2 == 0 then
				set(cx + x, y + 1, cz + z, node)
			end
		end
	end
end
```
