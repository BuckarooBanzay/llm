---
name: mesecons
description: Mesecons circuits: wires, levers, buttons, pressure plates, lamps, pistons, gates, delayers, doors and traps
keywords: mesecon, mesecons, circuit, redstone, lever, button, pressure plate, piston, logic gate, wiring, wire, contraption
requires: mesecons
---
## Place every mesecons part with place_item (or place() in build_script)
The build tools (set_nodes, fill_area, build_layers, set() in scripts) write nodes directly: wires then do not
connect and nothing gets powered. place_item runs the item's own placement, which connects wires and updates
the power. place_item takes up to 64 items per call, build_script up to 64 place() calls; place parts in
signal order (source, wires, consumer). Build the solid blocks first with the normal tools.

## Parts (check with search_items "mesecons" if a name is unknown)
- Wire: mesecons:wire_00000000_off. Lies on top of a solid block, connects to its neighbours by itself and
  climbs or descends one block. Up a wall: mesecons_extrawires:vertical. Crossing without connecting:
  mesecons_insulated:insulated_off (facing along the wire) or mesecons_extrawires:crossover_off.
- Sources: mesecons_walllever:wall_lever_off and mesecons_button:button_off (on a wall, facing = the side
  away from the wall; they power the block behind them), mesecons_switch:mesecon_switch_off (a block),
  pressure plates (search_items "pressure_plate"), mesecons_detector:object_detector_off (players nearby),
  mesecons_solarpanel:solar_panel_off, mesecons_blinkyplant:blinky_plant_off (clock).
- Consumers: mesecons_lamp:lamp_off (facing = the side away from the block it hangs on, up = on the floor),
  mesecons_lightstone:lightstone_<color>_off (full block light), mesecons_noteblock:noteblock,
  pistons mesecons_pistons:piston_normal_off / piston_sticky_off (push up to 20 blocks in the direction
  OPPOSITE to facing; facing up = pushes down), doors of the doors mod (doors:door_steel and others, with
  place_item) open while a powered wire or source touches them (mesecons_doors).
- Logic: mesecons_torch:mesecon_torch_on (inverter, powered from the block it hangs on), gates
  mesecons_gates:<not|and|or|nand|nor|xor|diode>_off and mesecons_delayer:delayer_off_1. They sit on a block;
  one-input parts have the input opposite the output, two-input gates take the inputs on both sides of the
  output axis. Output side by the facing they were placed with: facing south -> output east, west -> south,
  north -> west, east -> north. Check the facing get_node reports and replace a wrong one.

## Typical builds
- Lamp switch: lever on the wall, wire from the block behind it to the lamp (or lamp next to that block).
- Hidden piston door: 2 sticky pistons on each side of a 2x2 opening (or under it, facing down pushes up),
  blocks in front of them, a button or pressure plate on both sides, wires under the floor.
- Trapdoor floor: sticky pistons under the floor pulling blocks away, triggered by a pressure plate.
- Clock: blinky plant or a ring of a torch and delayers.

## Check
- get_area / render_view: every wire touches the next part, no gaps, no wire crossing where it must not connect.
- Tell the player which lever or button to use and where it is; you cannot press it yourself.
