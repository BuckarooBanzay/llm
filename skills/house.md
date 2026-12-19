---
name: house
description: Houses, cottages, cabins and other small dwellings: layout, foundation, walls, windows, roof, door, lights, interior
keywords: house, home, cottage, cabin, hut, shack, villa, bungalow, dwelling, farmhouse
---
## Plan
- Outside footprint 7x9 to 11x15 unless asked otherwise. Place it 3-5 nodes from the player, in the direction
  they face, with the front (door) side towards the player.
- Read the terrain under the footprint with get_heightmap. Floor level = the highest ground in the footprint
  (on steep ground, choose a flatter spot nearby).
- Materials from suggest_palette: one style for floor/foundation, walls, trim (corners, wall base) and roof,
  plus its glass, light and door.

## Build (one build_script for steps 1-5 is best)
1. Clear the footprint plus 1 around it from floor level up to the roof top (plants, trees, snow).
2. Floor and foundation: foundation(...) lays the floor and fills every gap below it down to the terrain.
3. Walls: 4 nodes high above the floor (3 headroom + 1 for the ceiling edge). Corners as full-height pillars in
   the trim material (logs with axis=y work well), optionally a trim row along the wall base.
4. Openings: a 1x2 gap for the door in the middle of the front wall. Windows 1-2 wide and 1-2 high, starting
   2 above the floor, every 3-4 nodes, at least one on each wall, never in corners: windows(...) per wall,
   after the walls and the door gap.
5. Roof: the roof tool, gable along the long side, overhang 1, stairs of the roof material. Close the gable
   ends with the wall material; add a ceiling below a flat roof.
6. Door: place_item with the door item into the gap, facing = the outside direction (the side you walk in
   from). If the floor is above the ground, add a step or stair in front of it.
7. Lights: on the inside walls about every 6 nodes (attach = the wall), one outside next to the door.
8. Interior (when asked, or the inside is at least 7x7): bed with place_item, chest, furnace, table and chairs
   (furniture from suggest_palette, family 'furniture' for more) along the walls, never in front of the door or windows.

## Check
- Read 'oriented' and the warnings: roof stairs climb towards the ridge, the door is not backwards.
- render_view from the front and from the top: no holes, walls closed, the door is reachable from outside.

```lua helpers
-- Floor of floor_node over the area at height y, with foundation_node (default: floor_node) filled below it
-- down to the ground in every column (at most 32 deep), so the house does not float on uneven terrain.
-- Reads the world, not planned nodes: clear trees and plants first.
function foundation(x1, z1, x2, z2, y, floor_node, foundation_node)
	foundation_node = foundation_node or floor_node
	if x2 < x1 then x1, x2 = x2, x1 end
	if z2 < z1 then z1, z2 = z2, z1 end
	for x = x1, x2 do
		for z = z1, z2 do
			local g = ground(x, z, y - 32, y - 1)
			if g and g < y - 1 then
				fill(x, g + 1, z, x, y - 1, z, foundation_node)
			end
			set(x, y, z, floor_node)
		end
	end
end

-- Windows h high (default 2) from height y in the straight wall from (x1,z1) to (x2,z2), one every
-- spacing nodes (default 3), centered, never at the wall ends and not where the wall is open (call it after
-- the walls and the door gap). param2 is passed on, e.g. {along="x"} for flat panes in a wall along x.
-- Returns the number of windows.
function windows(x1, z1, x2, z2, y, node, spacing, h, param2)
	spacing, h = spacing or 3, h or 2
	if x1 ~= x2 and z1 ~= z2 then error("windows: the wall must run along x or z", 2) end
	if spacing < 1 then error("windows: spacing must be at least 1", 2) end
	local len = math.max(math.abs(x2 - x1), math.abs(z2 - z1))
	local dx = x2 > x1 and 1 or (x2 < x1 and -1 or 0)
	local dz = z2 > z1 and 1 or (z2 < z1 and -1 or 0)
	local inner = len - 1
	if inner < 1 then return 0 end
	local count = 0
	for t = math.floor(((inner - 1) % spacing) / 2) + 1, inner, spacing do
		local x, z = x1 + dx * t, z1 + dz * t
		local open = false
		for yy = y, y + h - 1 do
			if get(x, yy, z) == "air" then open = true end
		end
		if not open then
			fill(x, y, z, x, y + h - 1, z, node, param2)
			count = count + 1
		end
	end
	return count
end
```
