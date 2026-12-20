---
name: elevator
description: Working elevators between floors (elevator mod): shaft, a cabin on every floor, motor on top
keywords: elevator, lift
requires: elevator
---
## Use elevator(...) below
An elevator only works when its parts are placed through their items (the motor registers the shaft, each
cabin writes a placeholder above itself and connects to the motor) and stand in one unbroken column:
- a cabin (elevator:elevator_off) on every floor, 2 nodes high: the cabin node and its placeholder above;
- elevator:shaft in every node between two cabins (also where a floor slab of the building would be);
- elevator:motor directly above the top cabin's upper node.
Anything else in the column (a floor block, a light, air) cuts off every cabin below it. The motor goes in
last. elevator(...) builds all of this in the right order; never set the parts with the other tools.

## Plan
- Column: 1x1, inside the building (stairwell, a corner, next to the stairs), the same x and z on every
  floor. Cabins stand on the floor level (floor top + 1), so floors are at least 2 apart (3 with a 1-thick
  floor slab, which becomes shaft).
- Doors: each cabin is open on one side (facing): leave a 2-high opening in the wall on that side and keep
  the 2 nodes in front free. The other three sides may be walls. Different floors may face other ways.
- Above the top floor the motor needs one more node: under a flat roof, put it in the roof layer or let it
  stick out (cover it with a small housing).
- Build the floors, walls and stairs first, then elevator(...): it clears its own column.

## Tell the player
Step into the cabin and right-click it to choose a floor. They can name the floors in that form; you
cannot. The cabins turn on (light, closed floor) once the motor is in.

## Check
- get_area over the column: cabin (elevator:elevator_on once running), placeholder, shaft ..., cabin, ...,
  motor, nothing else. The script result lists the placed items: a missing cabin means its upper node or
  the floor below it was in the way.
- render_view from the side of the shaft: an opening in front of every cabin.

```lua helpers
local ELEVATOR_DIRS = {north = true, south = true, east = true, west = true}

-- Elevator in column (x, z): a cabin on each floor, shafts between them and the motor on top, placed in
-- the right order. floors = list of the y the cabins stand at (floor top + 1), at least 2 apart; an entry
-- may be {y, "east"} to face another way. facing = the side you walk into the cabins from (default for
-- all floors). Clears the column from the lowest floor to the motor. Returns the y of the motor.
function elevator(x, z, floors, facing)
	if facing ~= nil and not ELEVATOR_DIRS[facing] then
		error("elevator: facing must be north, south, east or west", 2)
	end
	if type(floors) ~= "table" or #floors < 2 then error("elevator: floors must list at least 2 y values", 2) end
	local list = {}
	for i, f in ipairs(floors) do
		local y, fc = f, facing
		if type(f) == "table" then y, fc = f[1], f[2] or facing end
		if type(y) ~= "number" or y % 1 ~= 0 then error("elevator: floors[" .. i .. "] must be a whole y", 2) end
		if fc ~= nil and not ELEVATOR_DIRS[fc] then
			error("elevator: floors[" .. i .. "]: facing must be north, south, east or west", 2)
		end
		list[#list + 1] = {y = y, facing = fc}
	end
	table.sort(list, function(a, b) return a.y < b.y end)
	for i = 2, #list do
		if list[i].y - list[i - 1].y < 2 then
			error(("elevator: floors %d and %d are less than 2 apart (a cabin is 2 high)")
				:format(list[i - 1].y, list[i].y), 2)
		end
	end
	local bottom, top = list[1].y, list[#list].y + 2
	clear(x, bottom, z, x, top, z)
	-- shafts in every node that is not a cabin or its upper node
	local cabin = {}
	for _, f in ipairs(list) do
		cabin[f.y], cabin[f.y + 1] = true, true
	end
	for y = bottom, top - 1 do
		if not cabin[y] then set(x, y, z, "elevator:shaft") end
	end
	-- cabins bottom-up, the motor last (place() runs after all nodes are written, in this order)
	for _, f in ipairs(list) do
		place(x, f.y, z, "elevator:elevator_off", f.facing)
	end
	place(x, top, z, "elevator:motor")
	return top
end
```
