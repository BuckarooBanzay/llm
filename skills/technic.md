---
name: technic
description: Technic power networks: LV/MV/HV cables, switching stations, generators, solar, water and wind power, batteries, machines, supply converters and nuclear reactors
keywords: technic, power, electricity, electric, generator, solar, battery, cable, switching station, grinder, quarry, reactor, power plant, wind mill, water mill, supply converter
requires: technic
---
## How a network works
One tier per network: LV, MV or HV. A network is the connected cables of one tier
(technic:lv_cable, technic:mv_cable, technic:hv_cable; flat in a floor or wall: technic:lv_cable_plate_1
...), every machine of that tier touching one of them, and a technic:switching_station standing directly
ON TOP of one of its cables. Without a station nothing runs. Cables of different tiers do not connect,
and an LV machine on an MV cable does nothing. Never let one machine touch two separate networks of its
tier (overload). The cable shows its connection on a machine's bottom, back or sides: run it there.
Write cables, stations and machines with set_nodes or build_script (not fill_area / build_layers:
machines need their setup). A network starts about a second after it was built or changed.

## Producers (name: what it needs)
- LV: technic:solar_panel and technic:lv_solar_array (open sky above, daytime, more power the higher
  up), technic:water_mill (flowing water on its 4 sides, e.g. a stream running past), technic:geothermal
  (water on one side and lava on the opposite side, both also one node lower for full power; keep water
  and lava apart from each other), technic:lv_generator (the player adds fuel).
- MV: technic:mv_solar_array, technic:hydro_turbine (flowing water on its 4 sides), technic:wind_mill
  (at y >= 30 on a column of 20 technic:wind_mill_frame directly below it), technic:mv_generator.
- HV: technic:hv_solar_array, technic:hv_generator, technic:hv_nuclear_reactor_core (below).
- Batteries store power: technic:lv_battery_box0, mv_battery_box0, hv_battery_box0 (cable underneath).

## Consumers
- LV: technic:lv_electric_furnace, lv_grinder, lv_extractor, lv_compressor, lv_alloy_furnace, lv_lamp,
  lv_led, music_player.
- MV: technic:mv_electric_furnace, mv_grinder, mv_extractor, mv_compressor, mv_alloy_furnace,
  mv_centrifuge, mv_freezer, tool_workshop.
- HV: technic:hv_electric_furnace, hv_grinder, hv_compressor, quarry (digs out the ground below it, output
  into a tube on its top; configure_device fields {enable = "", size = "<radius 0-8>", max_depth = "..."}
  starts it), forcefield_emitter_off.
- technic:supply_converter moves power between tiers: from the cable on its top to the cable below it.
  Both cables need their own switching station; configure_device fields {enable = ""} switches it on,
  {power = "<EU>"} sets how much it moves.
facing = the side with the machine's front (its door/display); keep the cable off the front.

## With pipeworks
MV and HV machines take items from tubes on any side but the front (into their input). To get the
output out, put a pipeworks:filter next to the machine pulling from it into a tube (load the pipeworks
skill for the filter facing). LV machines have no tube connection.

## Nuclear reactor (only when asked: it needs fuel and is dangerous if broken)
technic:hv_nuclear_reactor_core in the middle of a 7x7x7 cube of shells around it: distance 1 water
(water source in all but at most 1 node), distance 2 technic:lead_block, distance 3
technic:blast_resistant_concrete (each all but at most 2 nodes). An HV cable reaches the core through the
gaps; an outer shell of technic:concrete is extra protection.

## Typical builds
- LV starter: a row of solar panels on a roof, all on one LV cable, a switching station on that cable,
  a battery box, furnace and grinder along the cable inside.
- Water mill: mills in a stream channel with flowing water past them, cable underneath to the house.
- MV factory: hall with a row of MV machines on a cable under the floor (cable plates), a chest and
  filters feeding them with tubes, solar arrays or a wind mill tower outside.

## Check
technic_network_info at any cable, machine or station: state, supply, demand, battery charge and
problems. Fix every problem. configure_device describes and sets a machine's menu (buttons, fields). Tell the player what they must do themselves: fuel generators and reactors,
fill the machines.
