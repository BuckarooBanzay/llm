---
name: pipeworks
description: Pipeworks item transport and water pipes: pneumatic tubes, sorting tubes, filter injectors, autocrafters, node breakers, deployers, pumps, pipes and fountains
keywords: pipeworks, tube, pneumatic, item transport, sorting, sorter, filter injector, injector, autocrafter, node breaker, deployer, dispenser, pipe, pump, fountain, spigot
requires: pipeworks
---
## Tubes and pipes connect by themselves
Write them with any build tool (set_nodes, line, build_script set()): every tube and pipe picks its
connected shape from its neighbours after the write, and so do the tubes next to it. Use the base name;
the shape variants (pipeworks:tube_3, pipe_2_empty...) are set automatically. Removing one reconnects the
rest. Tubes connect to tubes and to the sides of devices that accept them (chests, furnaces, filters,
autocrafters, technic machines); two parallel tube lines side by side merge into one, so keep a gap of 1.

## Parts (check search_items "pipeworks" for others)
- pipeworks:tube_1 plain tube; accelerator_tube_1 (faster), priority_tube_1 (preferred route),
  one_way_tube (facing like a filter, below), crossing_tube_1 (straight through),
  detector_tube_off_1 (mesecons signal while an item passes), teleport_tube_1 (send and receive tubes
  share a channel: configure_device fields {channel = "name"}).
- pipeworks:mese_tube_000000 sorting tube: rows white, black, green, yellow, blue, red send to north,
  south, up, down, east, west. Items listed in a row go that way, an enabled empty row takes everything
  else. configure_device lists {line1 .. line6 = items} (line1 = white/north ... line6 = red/west, up
  to 6 items each); a row is switched off/on with the field "fs_helpers_cycling:0:l<row>s" / ":1:".
- Containers that connect: default:chest (all sides but the front), default:furnace (items from below go to
  the fuel, from the top or sides to the input; a filter on any side takes the output), pipeworks:autocrafter (all sides;
  configure_device lists {recipe = 9 items, row by row, "" for empty}, then press the button the
  description lists to switch it on), pipeworks:trashcan (deletes items).

## Devices placed with place_item (or place() in build_script)
These store their owner when placed; set_node / set_nodes send them to place_item by themselves.
- Filter injector pipeworks:filter (pulls 1 item, from the filter list or any; configure_device lists
  {main = items to pull}), pipeworks:mese_filter
  (a whole stack): it pulls from the container on one side and pushes into the tube on the opposite
  side. facing = the item flow turned 90 degrees clockwise: flow east -> facing south, flow south ->
  facing west, flow west -> facing north, flow north -> facing east. It only works when pulsed: put a
  mesecons_blinkyplant:blinky_plant_off (clock) or a powered wire next to it, or tell the player to punch
  it.
- pipeworks:nodebreaker_off digs the node on its facing side, pipeworks:deployer_off places the item it
  holds there, pipeworks:dispenser_off throws items out. They take items/tools from a tube at the back
  and run while powered by mesecons.

## Water pipes
- pipeworks:pipe_1_empty pipe (any direction). pipeworks:pump_on (already running; pump_off is switched
  by the player or mesecons) next to water on any side, the pipe leaves from its top.
- Outputs: pipeworks:spigot (pipe from the side, pours down), pipeworks:fountainhead (pipe from below,
  sprays up), pipeworks:grating (pipe from below, drain). pipeworks:valve_on_empty / valve_off_empty in
  a horizontal line, pipeworks:storage_tank_0 (vertical, pipes top and bottom), entry_panel_empty to pass
  a pipe through a wall.
- Water flows from a running pump through connected pipes; a spigot or fountain needs free space to pour.

## Typical builds
- Smelter line: chest -> filter (flow toward the furnace) -> tube -> into the furnace top or side;
  a filter on another side of the furnace -> tube -> output chest. Blinky plant next to both filters.
- Sorting hub: an input tube ends in a sorting tube with chests (or tubes to chests) on its sides.
- Tree farm: deployer planting saplings and node breaker cutting, fed by a chest and filter.
- Fountain: pump in a pond or water source, pipe underground to a fountainhead in a basin.

## Check
- get_node on a tube: its meta adjlist lists the directions it connects to; a stub (tube_1 or tube_2
  where you expected more) shows a gap or a device side that does not accept tubes.
- configure_device without lists/fields describes a device (rows, recipe, buttons, settings): set up
  every sorting tube, filter, autocrafter and teleport tube you place, then check it.
- Tell the player what they must do: punch or power filters, put in the items to transport.
