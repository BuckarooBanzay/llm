# Proposal: building with moreblocks microblocks

Status: proposal, not implemented (2026-12-22).

The [moreblocks skill](../skills/moreblocks.md) solves roofs well: `slope_roof` and `hip_roof` work out the piece and
facing for every cell, so the model never deals with orientation. Every other sub-node shape (slabs, panels, micros,
stairs used as trim) is still placed by hand with `facing` and `upside_down`, and the model gets that wrong. The fix is
the same idea as the roof helpers, made general: the model says **which part of the node** should be filled, and the
engine picks the node and param2.

## Problems today

1. **The `facing` words don't describe the shape.** A panel at rotation 0 fills the bottom-north edge
   (`{-0.5,-0.5,0, 0.5,0,0.5}` in stairsplus `defs.lua`), so it "faces south". The skill has to explain this as "panels
   and micros sit at the BACK (the side opposite facing)". This is the opposite of what the model expects, and it gets
   reversed easily. A micro fills one of 8 octants, but `facing` plus `upside_down` can only reach 10 of the 24 facedir
   values, and nothing states which octant each one gives.
2. **Vertical slabs and panels have no words at all.** Slabs and panels against a wall need facedir 4..19.
   `rotation.describe` returns `{facing="up"}`, `{facing="down"}` or `{rotation=N}` for them, and
   [skills/moreblocks.md](../skills/moreblocks.md) says "read the orientations get_node_def lists".
   [rotation.hint](../tools/rotation.lua) gives panels and micros the generic "use facing (the side its front faces)".
3. **The model cannot check the result.** `render_view` uses isogen, which colours whole nodes, so a micro looks like
   a full block. `get_node` reports `rotation 13`. Wrong trim cannot be seen, so it is never fixed.
4. **Detail costs a lot of tokens and calls.** Each trim piece is its own `set()` with a hand-picked shape name and
   param2. Anything rounded, such as a dome, an arch or a column, ends up stepped, because only full blocks are cheap to
   write.

## Design

### 1. Shape occupancy from nodeboxes (new `tools/subnode.lua`)

Work out the shape from geometry instead of using lookup tables:

- For each node with `paramtype2 = facedir` and a `fixed` nodebox, rotate the boxes by all 24 facedir values. Turn the
  result into an 8-bit **octant mask**: an octant counts as filled if the boxes cover more than half of it. Also store
  the thickness along the face normal (in sixteenths) for slabs and panels. Cache the result per node name.
- Doing this from the geometry covers moreblocks, `stairs:*`, mcl stairs and any other nodebox mod. It needs no name
  matching and stays correct if a mod changes its boxes.
- The reverse index is `(material, mask[, thickness]) -> {node, param2}`. The material's cut shapes are found as
  `mb_shape` already finds them, plus `llm.palette.stair_for` for other naming schemes.
- Slopes are meshes with no `fixed` boxes, so they stay with the roof helpers. Their collision boxes could be used
  later.

### 2. Describe a part by the sides it touches

Add one argument form, accepted wherever param2 tables are accepted (`set`, `fill`, `line`, and the `place` and `build`
tools):

```lua
set(x, y, z, "default:wood", {part = "bottom"})                     -- slab (half), any material with a slab
set(x, y, z, "default:wood", {part = "north", thick = 2})           -- vertical 2/16 slab on the north side
set(x, y, z, "default:tree", {part = "top north"})                  -- panel: beam along the top north edge
set(x, y, z, "default:stone", {part = "bottom north east"})         -- micro in that corner
set(x, y, z, "default:wood", {part = "stair", climbs = "north"})    -- keeps the existing stair words
```

- One side gives a slab, two sides give a panel along that edge, and three sides give a micro in that corner. The
  sides match the existing direction words: north, south, east, west, top/up, bottom/down.
- `node` is the **material** (the full block). The engine picks `moreblocks:panel_wood` or similar and the param2. If
  the material has no such cut, the error names the shapes it does have (for example "default:dirt is not cut;
  materials with panels near this: …").
- `rotation.describe` and `rotation.label` give the same words back (`part=top north`). `get_node`, the `oriented`
  summary and `get_area` palettes then show what the model can check, not `rotation 13`.
- `rotation.hint` for slabs, panels and micros becomes "use part = the sides it touches".

This one form replaces the "sits at the BACK" rule and the vertical-orientation gap, and the skill text shrinks.

### 3. Half-resolution building: `fine()` (main gain)

The model builds in a grid of **half nodes**. Each real node is 2×2×2 fine cells, and the engine turns each real node's
8 fine cells into the shape that fits best:

```lua
fine(function(F)        -- F has the same API as the script (fill, sphere, cylinder, line, set, clear, get)
	F.sphere(0, 0, 0, 9, "default:stone", true)          -- a smooth dome: 4.5 node radius, edges cut to slabs/stairs
	F.fill(-12, 0, -1, 12, 1, 1, "default:wood")         -- a 1 node deep beam: whole nodes
	F.fill(-12, 2, -1, 12, 2, 1, "default:wood")         -- a half node deep beam: panels on the bottom
end)
```

How an 8-bit mask maps to a shape (each is found by the octant search in step 1):

| Filled octants | Shape |
|---|---|
| 0 / 8 | air / full block |
| 1 | micro |
| 2, on one edge | panel |
| 4, on one side | slab |
| 4, on two opposite edges (bottom south and top north) | `stair_alt` |
| 6 (3 stair_half, 5 stair_outer, 7 stair_inner) | stair and stair corners |
| anything else (such as two octants on a diagonal) | the nearest shape by Hamming distance, reported in the result |

- **Materials mix per real node.** A node takes the material most of its fine cells have. The result reports
  `mixed: N nodes` so the model can see where the fine grid gave more detail than the nodes can show.
- **Slopes go through the same function.** A fine mask that is a ramp (bottom slab plus one top edge, if the 2×2×2
  grid is too coarse) could optionally map to a slope. The first version keeps stairs and leaves slopes to the roof
  helpers.
- Limits: the fine volume counts against `script_max_nodes` (it is 8× the real volume). The usual one undo step and
  the task-area clipping apply to the real nodes after conversion.

The model is already good at writing `fill` and `sphere` calls. Doubling the resolution gives it round domes, smooth
arches, half-thick walls, beams and window sills **without having to reason about orientation**. The weaker
recommended models gain the most from this.

### 4. Make microblocks visible to the model

- **`render_view`:** for nodes with a known octant mask, draw each node at 2× scale (2×2×2 sub-cells) using the mask,
  so slabs and panels show up as thin. This is a scale option in the isogen color callback, or a pre-pass that
  expands the virtual box. Turn it on with `fine = true` or automatically if a `fine()` build is in view.
- **Text check:** `get_area` with `fine = true` prints the fine-cell layers of a small area (`#` filled, `.` empty).
  Models without vision can then compare it with what they meant to build.

### 5. Smaller skill text and new helpers

When steps 2 and 3 are in place, [skills/moreblocks.md](../skills/moreblocks.md) can drop its orientation section and
gain short recipes that use `part`:

- `trim_edge(x1,y,z1, x2,y,z2, material, "top north")`: a beam or fascia along a line.
- `sill(x, y, z, material, outward)`: a 2/16 slab sticking out under a window.
- `round_column(x, y, z, h, material)`: a 1-node column with micro corners missing.
- Eaves fascia under the roof's lowest row: `part = "top <outward>"` instead of a panel that is upside down and faces
  outward.

## Order and size

1. `subnode.lua` octant masks, the reverse index and tests (`subnode.spec.lua`, against copies of the stairsplus
   boxes). This is the base for everything else, about 250 lines.
2. The `part` argument in `rotation.resolve`, `describe`, `label` and `hint`, then trimming the skill text. Small, and
   it fixes problems 1 and 2.
3. `fine()` in the script sandbox, with the mask-to-shape conversion and the `mixed` and `approximated` result fields.
   This step brings the most new capability.
4. Fine rendering and `get_area fine`. Without it, problem 3 stays open.

Steps 1 and 2 are worth doing even if `fine()` is not built.

## Open questions

- **Materials without cuts.** Should `fine()` fall back to full blocks (rounding up at more than 4 cells) and warn,
  or should it fail? Warning fits better with "choose sensible defaults and build".
- **Mixing two materials in one node.** Moreblocks cannot do it. Two materials could share a node by stacking, such as
  a wood bottom slab and a stone top slab, but that is two nodes. Keep "majority material" for now.
- **Thickness in `fine()`.** The 2× grid only gives half-node steps. A 4× grid (1/4 node, 64 cells per node) would
  also use the `_quarter` and `_three_quarter` slabs, but most masks would fall back to an approximation. Start with
  2×.
- **Ownership.** Should `part` and `fine()` live in core even without moreblocks? `stairs:slab_*` and `stairs:stair_*`
  already give slabs and stairs, so the code is useful without moreblocks, and the skill only adds panels, micros and
  slopes.
