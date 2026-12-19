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
   Fill every gap below the floor down to the terrain with the foundation material.
2. Floor: one layer of foundation material at floor level.
3. Walls: 4 nodes high above the floor (3 headroom + 1 for the ceiling edge). Corners as full-height pillars in
   the trim material (logs with axis=y work well), optionally a trim row along the wall base.
4. Openings: a 1x2 gap for the door in the middle of the front wall. Windows 1-2 wide and 1-2 high, starting
   2 above the floor, every 3-4 nodes, at least one on each wall, never in corners.
5. Roof: the roof tool, gable along the long side, overhang 1, stairs of the roof material. Close the gable
   ends with the wall material; add a ceiling below a flat roof.
6. Door: place_item with the door item into the gap, facing = the outside direction (the side you walk in
   from). If the floor is above the ground, add a step or stair in front of it.
7. Lights: on the inside walls about every 6 nodes (attach = the wall), one outside next to the door.
8. Interior (when asked, or the inside is at least 7x7): bed with place_item, chest, furnace, table and chairs
   along the walls, never in front of the door or windows.

## Check
- Read 'oriented' and the warnings: roof stairs climb towards the ridge, the door is not backwards.
- render_view from the front and from the top: no holes, walls closed, the door is reachable from outside.
