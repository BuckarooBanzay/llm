---
name: unifieddyes
description: Colored furniture and blocks (unifieddyes palettes): sofas, armchairs, beds, curtains, cabinets, lamps, tiles and plastic blocks in any color
keywords: color, colour, colored, coloured, colorful, colourful, dye, dyed, paint, painted, color scheme
requires: unifieddyes
---
## Coloring
Nodes with a unifieddyes palette take a color argument; everything else keeps its own texture.
- set_node, set_nodes, fill_area, build_layers palette entries: color = "dark_blue" next to facing.
- build_script: set(x, y, z, node, {facing = "north", color = "dark_blue"}) or {color = "red"} for nodes
  without a rotation; place(x, y, z, item, facing, color) for beds and other multi-node items.
- place_item: color in each item (beds).
- get_node_def shows "color" for nodes that can be colored, with their color names. get_node and
  get_area report the color of placed nodes. Color an existing node by setting it again with the same
  orientation and a new color.
- Some blocks turn into a colored variant (scifi_nodes:white -> scifi_nodes:white_colored, without a
  rotation): use the plain name with color, the tools pick the variant.

## Color names
- Basic: red, orange, yellow, green, cyan, blue, violet, magenta; white, light_grey, grey, dark_grey,
  black; pink, brown. Shades: medium_<hue>, dark_<hue> everywhere; light_ and pastel_ only on the
  256-color nodes below.
- Everyday words work too: purple, navy, beige, cream, tan, maroon, teal, gold, olive, silver, charcoal.
- Furniture (sofas, armchairs, beds, curtains, cabinets, chairs, desk lamps, shutters) has 32 colors:
  the basic hues in plain, medium_ and dark_, the greys, pink, brown, light_green, light_blue. Other
  names are mapped to the closest one; the result notes say when that happened.
- Lamps, tiles, lava lamps and plastic blocks have 256 colors: 24 hues (also vermilion, amber, lime,
  chartreuse, turquoise, cerulean, azure, sapphire, indigo, mulberry, fuchsia, rose, crimson, ...) with
  faint_, pastel_, light_, bright_, medium_, dark_ in front and _s50 (less saturated, e.g. dark_red_s50).

## Color schemes
- One accent color per room on 1-3 kinds of items (sofa and armchairs, curtains, a lamp), the rest
  neutral: white, light_grey, beige, brown or the natural wood.
- Matching sets: all seats of a group in one color; curtains in the same or a darker shade.
- Muted rooms: _s50 colors or medium_/dark_ shades; bright rooms: plain hues on few items.
- Kitchens and bathrooms: cabinets in one color, tiles neutral or a pale shade of the cabinet color.
- When the player names colors, use exactly those, on the items they name.

## Check
- get_area over the room: the color= labels show every colored node.
- Trust get_area for exact color names, not the colors in a render_view image.
