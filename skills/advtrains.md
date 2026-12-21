---
name: advtrains
description: Railways with advtrains: track lines, curves, switches, slopes, bumpers, stations, platforms and trains
keywords: train, railway, railroad, rail, track, station, platform, tram, subway, metro, advtrains, locomotive
requires: advtrains
---
## Lay lines with lay_track
lay_track builds a connected line from 'from' to 'to' (first and last track node): straight and diagonal
runs, 45 degree curves and ramps for the height difference of the two points. It avoids existing tracks.
- To continue a track, give its open end (or the free position next to it) as from; give another open
  end as to and the line joins it. The result lists continues_track_at / joins_track_at and open_ends.
- start_heading / end_heading fix the direction at a free end (e.g. a station run going east).
- via points shape the route (around buildings, along a valley); a line is max 512 nodes per call.
- slope: gentle (3 nodes per height, default) or steep (2). Ramps need straight north/south/east/west
  nodes: for a big height difference make the line long and straight there, or build an embankment.
- bed (e.g. default:gravel) goes under every track node; clearance=3 cuts through hills and tunnels.
- dry_run=true plans without placing: check the segments first for long or tricky lines.
Plan the line on the terrain first (get_surface_height / get_heightmap along it): set from/to y to the
ground or to the bridge/tunnel level you want; fill embankments and build bridge pillars with the normal
tools after the track (or before, with the track 1 above the deck).
Building tracks needs the track_builder privilege; tracks carrying a train can't be changed.

## Geometry (x = east, z = north), for reading and fixing lines
- Straight: steps of (0,1) or (1,0). Diagonal: steps of (1,1). A 45 degree turn is two curve nodes
  joined by a knight's move (+2 forward, +1 to the side); a 90 degree turn is two of them.
- Node names: advtrains:dtrack_<variant><rotation>, variant st (straight), cr (curve), swlst/swrst
  (switches), vst* (ramps); rotation "", _30, _45, _60; param2 turns by 90 degrees.
- Single fixes: place_item advtrains:dtrack_placer (facing south) connects to the track next to it and
  bends it. Bumpers (advtrains:dtrack_bumper_placer) at dead ends; ATC, LuaATC, stop and detector rails
  only through their placer (search_items "placer").

## Junctions
Replace the straight node where the branch leaves with a switch (set_nodes), then lay_track from the
switch's free branch end (the switch itself as from works). Switch at (x,z) -> first branch node:
- north-south line: advtrains:dtrack_swlst param2=0 -> (x+1, z-2); dtrack_swrst param2=0 -> (x-1, z-2);
  dtrack_swlst param2=2 -> (x-1, z+2); dtrack_swrst param2=2 -> (x+1, z+2)
- east-west line: dtrack_swlst param2=1 -> (x-2, z-1); dtrack_swrst param2=1 -> (x-2, z+1);
  dtrack_swlst param2=3 -> (x+2, z+1); dtrack_swrst param2=3 -> (x+2, z-1)
Crossover between north-south lines at x and x+3: dtrack_swrst param2=2 at (x,z), dtrack_swrst param2=0
at (x+3,z+5), placer at (x+1,z+2) and (x+2,z+3). Tell the player where the switches are: they flip them
by right-click.

## Stations
- Platforms: search_items "platform" (advtrains:platform_high_<material>, platform_low_<material>, _45
  variants for diagonal track). Place them in the row next to the track, at the track's height (the y of
  the track node), with facing toward the track. high = flush with train floors, low = lower edge.
- A station: a straight section (at least 10-20 nodes for a train), platforms on one or both sides,
  a roof (keep 3-4 nodes clear above the track), stairs or a path to the platforms, lights.
- Terminus: bumper at the end of the track.

## Check
- lay_track's open_ends: only the free ends of the line should be listed. Anything else (skipped
  protected nodes, a track in the way) needs fixing.
- render_view from the top shows the line; get_node tells the variant.

## Trains
Only when the player asks for a train: list_wagons, then place_train with the wagon names front first (a
locomotive or a wagon with driver_stand at the front) on a straight part of a line. The wagons take their
length in track nodes behind pos; facing is the direction the front points. Trains stand still until the
player drives them. undo does not remove trains: remove_train does (by train_id or position). Placing and
removing trains needs the train_operator privilege.
