---
name: interior
description: Furnishing rooms: living room, kitchen, bedroom, bathroom, library, shop, workshop; furniture and decoration
keywords: interior, furnish, furniture, decorate, decoration, kitchen, bedroom, bathroom, living room, library, tavern, shop, workshop
---
## Find the furniture first
Furniture comes from mods and differs between servers: list_mods, then search_items with words like
"table", "chair", "sofa", "bed", "shelf", "bookshelf", "kitchen", "sink", "toilet", "lamp", "carpet",
"curtain", "painting", "plant", "barrel". homedecor, cottages and moreblocks have most of it; without them use
default blocks (bookshelves, chests, slabs as tables, stairs as chairs, wool as carpet). get_node_def tells
which orientation an item takes and whether it is several nodes (then place_item). If the unifieddyes skill
is listed, load it for colored sofas, curtains, beds and lamps.

## Layout
- Read the room with get_area (floor level, walls, door, windows) before placing anything.
- Keep a free walkway (1 wide) from the door through the room; nothing in front of doors or windows.
- Big furniture against the walls, facing into the room (facing = the room side). Tables in the middle or
  under a window with chairs around them facing the table.
- Per room: bedroom = bed (place_item), chest or wardrobe, a light, a carpet. Kitchen = counters and stove
  along one wall, a table with chairs. Living room = sofa/chairs around a table, shelves, a fireplace or
  lamps. Library = bookshelves along the walls, a reading table. Workshop = workbench, furnaces, chests.
- One accent: a carpet area, paintings or banners on the walls, potted plants in corners.
- Lights: about every 6 nodes, wall or ceiling mounted, not blocking the walkway.

## Placing
- Furniture: set_nodes with facing (one call per room); facing = the side its front faces. A chair at
  z=244 next to a table at z=245 (north of it) faces north; one at x=506 next to a table at x=505 faces west.
- A footprint in get_node_def (benches 2 long, standing lamps 2 high) does not make an item multi-node: set
  it at its own position and keep the footprint cells free (nothing else there, not even a plant pot).
- Only items with separate parts (beds, doors) need place_item; set_nodes refuses them with a message.
- Outdoor terraces and raised floors: a step up goes just outside the edge, in the floor's y layer, with
  climbs toward the floor.
- Never overwrite walls, the door or windows; place on the floor level + 1.

## Check
- render_view from the top at floor level + 1: walkway free, furniture facing into the room.
- Read the orientation warnings (chests and furnaces with their front to a wall).
