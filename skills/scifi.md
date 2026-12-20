---
name: scifi
description: Sci-fi builds with scifi_nodes: sliding doors, hatches, strong windows, octagon glass, light strips and panels
keywords: scifi, sci-fi, spaceship, space ship, space station, starship, bunker, laboratory, futuristic, airlock, hatch, scifi_nodes
requires: scifi_nodes
---
## Doors: sliding, 2 high, open for 3 s, then close
- scifi_nodes:<white|black|blue|green|Doom>_door_closed. They are routed through place_item (place() in
  build_script), which writes both halves. Give the bottom position, 1 wide x 2 high free gap in the wall.
  facing = the side you walk in from.
- Never set the parts _door_closed_top, _door_opened, _door_opened_top: the build tools refuse them.
- Double door: two doors side by side with the same facing open together. To make the wings mirror, place
  the left one first, then the right one, as seen from the facing side (or use scifi_door(..., true)).
- Opened by right-click. On servers with scifi_nodes.doors_open_with_mesecon_only, only by mesecons: then
  put scifi_nodes:switch_off (wall switch, wallmounted; needs mesecons) on the wall right beside the
  door gap at the height of the upper half, attach = the wall. Tell the player to try it.
- Floor/ceiling: scifi_nodes:<color>_hatch_closed, 1 node, lies flat in the floor, facing = the side
  opposite the hinge. Opens downward and is climbable; put scifi_nodes:ladder in the shaft below it.

## Windows
- Strong windows (thin glass in a metal frame with a sill): scifi_nodes:windowstraight (black frame:
  windowstraight2), windowcorner / windowcorner2 = the end piece with a frame post, windowpanel = glass
  only (rows above the sill). Set them with {along="x"|"z"} = the wall's axis, or use window_run below,
  which also turns the end posts outward.
- Flat panes: scifi_nodes:<octbl|octgrn|octppl|octrng|octwht|glass>_pane, also _pane_double (2 high, one
  node, keep the node above free) and _pane_offset (sits on the border to the next node);
  {along="x"|"z"} = the wall's axis. scifi_nodes:pplwndw is a purple window pane, same rule.
- Full glass blocks: scifi_nodes:glass (dark, no light). The octagon glass blocks scifi_nodes:octbl,
  octgrn, octppl, octrng, octwht GLOW (light 10): good for light walls and floors, too bright as windows.
- Glass roof: scifi_nodes:<color>_slope (slanted octagon glass, glows); get_node_def for its orientation.

## Lights (every room and corridor needs them: these interiors have no daylight)
- Ceiling: scifi_nodes:lightbar (thin strip, max light), attach = up, in the air node below the ceiling.
  On a ceiling it always runs north-south. One every 4-5 nodes (ceiling_lights below).
- Wall: scifi_nodes:light_dynamic (flat panel, max light), attach = the wall. Wall blocks that glow:
  bluwllight (blue), ppllght (purple), doomlight, greenlights, greenlights2 (full blocks) - set them into
  the wall; lightbars (orange bars).
- Light blocks for walls, floors and ceilings: scifi_nodes:light (blue), green_light, red_light,
  whtlightbnd (white stripe), blumetlight, blumetstr, blklt2, lightstp, super_white / ultra_white (glowing
  plastic), bfloor (glowing blue floor). Slopes: slope_blight, slope_glight, slope_rlight, slope_lightstripe.
- Accents: red_light beside airlocks and hatches, blink (blinking) sparingly, screen / screen2 /
  widescreen / tallscreen as consoles.

## Style
- Hull and walls from scifi_nodes metal and plastic blocks (search_items "scifi_nodes"; white2 is white
  plastic), floors darker than walls. Corridors 3 wide x 3 high, rooms joined by sliding doors.
- A window band at eye level (floor + 2) on outer walls; glowing glass or light blocks as a trim line.

## Check
- get_area at every door: _door_closed with _door_closed_top above it, nothing in the gap.
- render_view inside: no dark corners, lights not in the walkway, windows along the wall.

```lua helpers
-- Sliding door at (x, y, z) (the bottom; keep it and the node above free), facing = the side you walk in
-- from, color = white (default), black, blue, green or Doom. double = true adds a mirrored second wing to
-- the right of it as seen from the facing side.
function scifi_door(x, y, z, facing, color, double)
	local item = "scifi_nodes:" .. (color or "white") .. "_door_closed"
	place(x, y, z, item, facing)
	if double then
		local right = {south = {1, 0}, north = {-1, 0}, west = {0, -1}, east = {0, 1}}
		local d = right[facing]
		if not d then error("scifi_door: facing must be north, south, east or west", 2) end
		place(x + d[1], y, z + d[2], item, facing)
	end
end

-- Strong windows in the straight wall line from (x1,z1) to (x2,z2) (same x or same z), from height y1 to
-- y2: sill windows in the bottom row, plain glass above, frame posts at both ends. Overwrites the wall
-- there. black = true for the black frame.
function window_run(x1, z1, x2, z2, y1, y2, black)
	if x1 ~= x2 and z1 ~= z2 then error("window_run: the line must run along x or z", 2) end
	local sill = black and "scifi_nodes:windowstraight2" or "scifi_nodes:windowstraight"
	local post = black and "scifi_nodes:windowcorner2" or "scifi_nodes:windowcorner"
	local alongx = x1 ~= x2
	if x1 > x2 then x1, x2 = x2, x1 end
	if z1 > z2 then z1, z2 = z2, z1 end
	local n = alongx and (x2 - x1) or (z2 - z1)
	-- the post of a windowcorner is on its back side: turn it to the outer end of the line
	local p2, first, last = {along = "z"}, 2, 0
	if alongx then p2, first, last = {along = "x"}, 3, 1 end
	for y = y1, y2 do
		for i = 0, n do
			local x, z = x1, z1
			if alongx then x = x1 + i else z = z1 + i end
			local node, rot = (y == y1) and sill or "scifi_nodes:windowpanel", p2
			if n > 0 and i == 0 then node, rot = post, first
			elseif n > 0 and i == n then node, rot = post, last end
			set(x, y, z, node, rot)
		end
	end
end

-- Ceiling strip lights (scifi_nodes:lightbar) over the area from (x1,z1) to (x2,z2) at height y (the air
-- layer right below the ceiling), one every spacing nodes (default 4) in both directions, skipping
-- positions that are not air.
function ceiling_lights(x1, z1, x2, z2, y, spacing)
	spacing = spacing or 4
	if spacing < 1 then error("ceiling_lights: spacing must be at least 1", 2) end
	if x1 > x2 then x1, x2 = x2, x1 end
	if z1 > z2 then z1, z2 = z2, z1 end
	local ox = math.floor(((x2 - x1) % spacing) / 2)
	local oz = math.floor(((z2 - z1) % spacing) / 2)
	for x = x1 + ox, x2, spacing do
		for z = z1 + oz, z2, spacing do
			if get(x, y, z) == "air" then set(x, y, z, "scifi_nodes:lightbar", {attach = "up"}) end
		end
	end
end
```
