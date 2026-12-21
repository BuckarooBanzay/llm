---
name: advtrains
description: Railways with advtrains: track lines, curves, switches, slopes, bumpers, stations and platforms
keywords: train, railway, railroad, rail, track, station, platform, tram, subway, metro, advtrains, locomotive
requires: advtrains
---
## Lay track with the track placer
place_item with advtrains:dtrack_placer (facing south) places a track that connects itself to the track
next to it and bends it (curves, switches): place the positions of a line in order, max 64 per call.
Other track types have their own placer (search_items "placer"): bumper (advtrains:dtrack_bumper_placer)
at dead ends, ATC, LuaATC, stop and detector rails only through their placer.
A track needs a solid node below it and air above (2-3 nodes clear, more in tunnels).
Building tracks needs the track_builder privilege; tracks carrying a train can't be changed.

## Line geometry (x = east, z = north)
- Straight: steps of (0,1) or (1,0). Diagonal: steps of (1,1) (or (1,-1) and so on).
- Turn 45 degrees (straight -> diagonal): after the last straight node go +2 forward and +1 to the side
  (a knight's move), then continue diagonally. Diagonal -> straight: knight's move +2 along the new
  direction and +1 to the side, then straight on.
- Turn 90 degrees: straight, knight's move, at least one diagonal node, knight's move, straight. Example
  north -> east: (0,0) (0,1) (0,2) (0,3) (0,4) | (1,6) | (2,7) (3,8) | (5,9) | (6,9) (7,9) ...
  A wider turn: more diagonal nodes. Never two curves without the knight's move between them.

## Junctions
The placer never makes switches. Replace the straight node where the branch leaves with a switch
(set_nodes), then place the branch with the placer, starting at the knight's move from the switch and
going on diagonally. Switch at (x,z) -> first branch node:
- north-south line: advtrains:dtrack_swlst param2=0 -> (x+1, z-2); dtrack_swrst param2=0 -> (x-1, z-2);
  dtrack_swlst param2=2 -> (x-1, z+2); dtrack_swrst param2=2 -> (x+1, z+2)
- east-west line: dtrack_swlst param2=1 -> (x-2, z-1); dtrack_swrst param2=1 -> (x-2, z+1);
  dtrack_swlst param2=3 -> (x+2, z+1); dtrack_swrst param2=3 -> (x+2, z-1)
Crossover between north-south lines at x and x+3: dtrack_swrst param2=2 at (x,z), dtrack_swrst param2=0
at (x+3,z+5), placer at (x+1,z+2) and (x+2,z+3). Tell the player where the switches are: they flip them
by right-click.

## Long straight runs: set_nodes or fill_area with the track node
Straight and diagonal tracks can also be written directly (they stay known to the trains):
- advtrains:dtrack_st param2=0 runs north-south, param2=1 east-west.
- advtrains:dtrack_st_45 param2=0 runs diagonally northeast-southwest (steps (1,1)), param2=1
  southeast-northwest (steps (1,-1)).
Connect the ends of such runs with the placer (place the joining nodes with it, or place over a cleared
end node), not with guessed curve nodes. Placers far from the player (more than ~70 nodes) only update
the trains' track database and the node appears later: build near the player or with set_nodes.

## Slopes
- Gradients only on straight track. place_item advtrains:dtrack_slopeplacer at the bottom end of the
  ramp, on the ground: it climbs in the direction opposite to facing up to the next solid node, which
  must be 2 (steep) or 3 nodes ahead at the same height. Example: ramp at z=0..2 climbing north, solid
  block at z=3: place at z=0 with facing south. The track continues on top of that block (y + 1).
- One node of height per slope: for more height build several ramps, each with a level track node or
  more between them, on a raised embankment or a bridge with pillars.

## Stations
- Platforms: search_items "platform" (advtrains:platform_high_<material>, platform_low_<material>, _45
  variants for diagonal track). Place them in the row next to the track, at the track's height (the y of
  the track node), with facing toward the track. high = flush with train floors, low = lower edge.
- A station: a straight section (at least 10-20 nodes for a train), platforms on one or both sides,
  a roof (keep 3-4 nodes clear above the track), stairs or a path to the platforms, lights.
- Terminus: bumper at the end of the track.

## Check
- get_node on the track nodes: the name tells the variant (st, cr = curve, swl/swr = switches, vst =
  slope, rotation _30/_45/_60). render_view from the top shows gaps in the line.
- Every place_item result lists what was placed; a track that did not connect stays straight where a
  curve was expected: remove it with remove_area and place it again in line order.
- Trains: the player places wagons from the inventory on the track; tell them where the line starts.
