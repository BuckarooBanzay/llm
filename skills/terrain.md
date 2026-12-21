---
name: terrain
description: Landscaping: levelling ground, gardens, ponds, hills, forests, planting trees, flowers, grass and bushes
keywords: terrain, landscape, landscaping, terraform, flatten, garden, pond, lake, hill, park, meadow, plants, flowers, tree, forest
---
## Plan
- Read the ground with get_heightmap and what grows there with find_nodes (grass, dirt, sand, snow): use the
  same surface nodes so the result blends in (list_nodes/search_items "dirt", "grass", "flower").
- Work in the order: level or shape the ground, water, paths, then plants.
- Edges: blend into the surrounding terrain with 1-high steps over 2-3 nodes, never leave cliffs or floating
  overhangs at the border.

## Build (build_script with the functions below)
- Levelling a building site: flatten(...) with the dirt-with-grass node on top and dirt below, 1-2 larger than
  the building.
- Pond or lake: pond(...), a sand or clay rim, a few plants on the shore.
- Hill: stacked shrinking ellipses (or the dome tool) of dirt with the grass node on top; slopes of at most
  1 per node where it should be walkable.
- Garden: beds of dirt bordered by a low wall or slabs, a gravel path through it, then scatter(...) flowers,
  grass and bushes on the grass only.
- Trees, forests, natural vegetation: list_plants (what grows in this biome), then place_plant: one tree at pos,
  or kind/name with count over a box (pos1, pos2) for a forest or meadow. Never build trees node by node.
  Planted after the terrain is shaped: they need the biome's ground node (dirt with grass, snow, sand) on top.

## Check
- render_view from the top and a side: no holes, no floating blocks, smooth edges to the old terrain.

```lua helpers
-- Level x1..x2, z1..z2 to height y: removes everything from y + 1 up clear_h nodes (default 16), fills the
-- gaps below y with fill_node (default top_node) down to the ground and puts top_node on top.
function flatten(x1, z1, x2, z2, y, top_node, fill_node, clear_h)
	fill_node, clear_h = fill_node or top_node, clear_h or 16
	if x2 < x1 then x1, x2 = x2, x1 end
	if z2 < z1 then z1, z2 = z2, z1 end
	clear(x1, y + 1, z1, x2, y + clear_h, z2)
	for x = x1, x2 do
		for z = z1, z2 do
			local g = ground(x, z, y - 32, y - 1)
			if g and g < y - 1 then fill(x, g + 1, z, x, y - 1, z, fill_node) end
			set(x, y, z, top_node)
		end
	end
end

-- Pond around (cx, cz) with radii rx and rz, water surface at y, depth (default 2) in the middle and 1 at the
-- edge; bed (default: leave the ground) lines the bottom and the sides, everything above the water is cleared.
function pond(cx, cz, rx, rz, y, water, depth, bed)
	depth = depth or 2
	for x = -rx, rx do
		for z = -rz, rz do
			local d = (x / (rx + 0.5)) ^ 2 + (z / (rz + 0.5)) ^ 2
			if d <= 1 then
				local dep = math.max(1, math.floor(depth * (1 - d) + 0.5))
				local px, pz = cx + x, cz + z
				clear(px, y + 1, pz, px, y + 4, pz)
				fill(px, y - dep + 1, pz, px, y, pz, water)
				if bed then
					set(px, y - dep, pz, bed)
					for _, n in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
						local nx, nz = x + n[1], z + n[2]
						if (nx / (rx + 0.5)) ^ 2 + (nz / (rz + 0.5)) ^ 2 > 1 then
							fill(cx + nx, y - dep, cz + nz, cx + nx, y, cz + nz, bed)
						end
					end
				end
			end
		end
	end
end

-- Plants node on the ground in x1..x2, z1..z2 with the given chance (0..1) per column, only where the space
-- above the ground is air and (if on_nodes, a list of node names, is given) the ground is one of them.
-- Ground is searched between y_min and y_max (default -32..32). Returns the number planted.
function scatter(x1, z1, x2, z2, node, chance, on_nodes, y_min, y_max)
	local on
	if on_nodes then
		on = {}
		for _, n in ipairs(on_nodes) do on[n] = true end
	end
	if x2 < x1 then x1, x2 = x2, x1 end
	if z2 < z1 then z1, z2 = z2, z1 end
	local count = 0
	for x = x1, x2 do
		for z = z1, z2 do
			if math.random() < chance then
				local g, name = ground(x, z, y_min or -32, y_max or 32)
				if g and (not on or on[name]) and get(x, g + 1, z) == "air" then
					set(x, g + 1, z, node)
					count = count + 1
				end
			end
		end
	end
	return count
end
```
