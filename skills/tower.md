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
   - wider: a stair along the inner walls, one step up per node, climbs = the direction you walk, a full
     block or landing at each corner, 3 nodes headroom above every step (cut the floors above).
5. Door: 1x2 gap at the ground floor facing the player, then place_item with facing = the outside direction.
6. Windows: narrow 1x2 slits on each side of every floor, staggered between floors.
7. Top: battlements (a parapet ring with every other block), a cone roof (shrinking rings or the roof tool
   with hip style), or for a lighthouse a glass lantern room with light sources inside.
8. Lights on every floor (attach = a wall) and at the top.

## Check
- Read 'oriented' and the stair warnings: every step of a flight climbs the same way around the tower.
- render_view from a side and from the top: the way up is continuous from the door to the top.
