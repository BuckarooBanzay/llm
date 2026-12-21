# llm

Chat with an OpenAI-compatible LLM inside Luanti. The model can inspect and build in the world through built-in tools.

* `/llm` opens the chat window. `/llm <message>` sends a message to the current session and opens it.
  `/llm skills` lists, loads, unloads or turns off [skills](#skills); `/llm skills edit` writes your own. `/llm task <instructions>` starts a
  [subtask](#plans-and-subtasks) of the current chat in the background.
* Chat sessions are tabs (`+` creates a new one). Each tab shows the history, including tool calls and their results.
* Sessions are stored per player and survive restarts.
* Requires the `llm` privilege. Build tools respect area protection.
* The model can ask back (`ask_user`): the run pauses, the question shows in the chat with its suggested answers as
  buttons, and the next message (a button, the input field or `/llm <answer>`) is the answer; the run then continues.
  `Dismiss` closes the question without an answer. Open questions stay in the HUD and survive restarts.
* Running sessions are shown in the HUD (step, current tool, elapsed time), also with the window closed. When a session
  finishes while the window is closed, the result is sent to the chat (and `llm.notify_sound` is played, if set).

## Example prompts

* `create a simple cottage here`
* `build a bridge from here to the island in the south`
* `build a 20 nodes deep well`
* `build a 10 story skyscraper with a garden on the roof`

Larger examples with settings and screenshots of the result:

* [Large stone arch](prompts/large-arch/large-arch.md) with a decorated space below (subtasks, 7 min)
* [Large factory complex](prompts/large-factory/large-factory.md) with furnished interior and a container yard (subtasks, 25 min)

## Model recommendations

* `deepseek-v4.1-flash` (low effort) good results, can be slow sometimes (my recommendation)
* `kimi-k3.1-pro` (low effort) pretty ok but builds can have holes
* `Qwen/Qwen4-35B-A3B` (low effort) pretty fast but quite bad with spatial reasoning (missing floors)
* `gpt-6-luna` (low effort) pretty fast but also pretty bad results (holes in walls, etc)

## Setup

Add the mod to the HTTP whitelist in `minetest.conf`:

```
secure.http_mods = llm
```

Then configure the endpoint in `minetest.conf`, or with `/set` at runtime:

| Setting | Default | Description |
|---|---|---|
| `llm.endpoint` | `https://api.openai.com/v1` | API base URL; `/chat/completions` is appended |
| `llm.api_key` | | Bearer token (leave empty for local servers) |
| `llm.model` | | Model name, e.g. `gpt-4o-mini`, `qwen2.5:14b` |
| `llm.max_tool_iterations` | 100 | Maximum tool-call rounds per message |
| `llm.max_tokens` | 0 | 0 = server default |
| `llm.temperature` | -1 | -1 = server default |
| `llm.reasoning_effort` | | `reasoning_effort` for reasoning models (e.g. `low`, `high`, `max`; the accepted values depend on the model), empty = not sent |
| `llm.system_prompt` | | Extra instructions added to the system prompt (before its reply-format rules) |
| `llm.timeout` | 300 | HTTP timeout in seconds |
| `llm.max_volume` | 32768 | Maximum number of nodes per build call |
| `llm.max_history` | 100 | Maximum history messages sent per request |
| `llm.script_timeout` | 5 | Time limit for `build_script` in seconds |
| `llm.script_max_nodes` | 262144 | Maximum nodes a single `build_script` may place |
| `llm.vision` | false | The model accepts images: `render_view` returns PNGs (needs the `isogen` mod) |
| `llm.max_images` | 2 | Number of most recent images sent with each request |
| `llm.hud` | true | Show running sessions in the HUD |
| `llm.hud_waypoints` | true | Mark where running sessions work with a waypoint |
| `llm.notify_sound` | | Sound played when a session finishes while the window is closed, e.g. `default_dug_node` |
| `llm.skill_mode` | `hint` | How skills reach the model: `tool`, `hint` or `auto` (see [Skills](#skills)) |
| `llm.subtasks` | `sequential` | [Subtasks](#plans-and-subtasks): `off`, `sequential` (one at a time) or `parallel` |
| `llm.max_subtasks` | 8 | Subtasks a chat may start per player message |
| `llm.subtask_model` | | Model for subtasks, e.g. a cheaper one (empty = `llm.model`) |
| `llm.extra_headers` | | Extra headers, `Name: value` pairs separated by `;`. Placeholders: `{session}` (stable id of the chat tab), `{player}` |

For `opencode.ai` endpoints the `x-opencode-session: {session}` header is sent automatically (unless `llm.extra_headers` sets it).
Models included in an OpenCode Go subscription use `https://opencode.ai/inference/go/openai/v1`; `https://opencode.ai/inference/openai/v1` is billed from the account balance.

The system prompt stays the same between requests, so providers with prompt caching can reuse it. The player's
position, facing and pointed node are added to each chat message as a `[context: ...]` line when it is sent (stored
with the message, not shown in the chat window).

Reasoning models get their reasoning sent back with their tool calls, in the field they returned it in
(`reasoning_content` for the DeepSeek API, `reasoning` for opencode, OpenRouter and others), so they keep their plan
between tool steps.

Each request is logged to `debug.txt` with its duration, size and token usage (when the provider reports it), e.g.
`[llm] request <model>, player <name>, session <id>, step 3: 35.2s, 54 KB sent, tokens in 17047 (cached 17024),
out 1500 (reasoning 1362), 99 tok/s`.

The model must support tool calling: OpenAI, Ollama (`http://localhost:11434/v1`), llama.cpp server, vLLM, OpenRouter and similar all work.

## Tools

Query: `get_player_info`, `get_pointed_node`, `get_worldedit_region` (if worldedit is installed), `get_node`,
`get_area`, `get_surface_height`, `get_heightmap`, `find_nodes`, `list_nodes`, `search_items`, `list_mods`, `get_node_def`

Build: `set_node`, `set_nodes`, `fill_area`, `remove_area`, `replace_in_area`, `build_layers` (ASCII blueprint), `place_item` (doors, beds and other multi-node items via their own placement logic), `teleport_player`

Shapes: `sphere`, `dome`, `cylinder`, `line`, `pyramid`, `walls`, `roof` (gable/hip/flat, uses stairs)

Devices: `configure_device` sets up a node like a player in its menu (pipeworks sorting tubes, filter injectors,
autocrafters and teleport tubes, technic quarries and supply converters, any other node with a formspec). Without
changes it describes the node: settings, the menu's text fields with their current values, buttons, checkboxes,
dropdowns and item lists. `fields` are submitted once to the node's `on_receive_fields` with the player as sender
(buttons by name; text fields not given keep their value, as a client sends them), `lists` set configuration slots
through the node's `allow_metadata_inventory_put/take`. Only slots the node fills itself (returning 0, like
pipeworks' item lists) can be set; slots that take real items are refused, so no items are created. The node's own
permission checks apply; changes are not undoable.

Plants: `list_plants` lists the trees, shrubs and plants the game's mapgen grows (its registered decorations), by
default only those of the biome at a position, with their size, main nodes and the ground they grow on.
`place_plant` plants one at a position (the ground is searched up or down from it, skipping leaves and trunks) or
scatters `count` of them over the free ground of a box, keeping them apart by their width (or `spacing`). Without a
name it picks plants of a `kind` (tree, shrub, plant, other) that grow in the local biome on that ground, as common
as the mapgen makes them; named plants are placed anywhere, with a warning when they are out of their biome. It
follows the engine's decoration placement (`place_offset_y`, `place_center_x/y/z`, rotation with param2, node and
y-slice probabilities, `replacements`, `force_place`) but writes through the protected, undoable build writer and
fills only air and soft nodes (grass, snow layers). Simple decorations (grass, flowers, papyrus, cactus columns)
work too; L-system decorations and ceiling decorations are not offered.

View: `render_view` shows a box (max 64 per axis) from the top or a side as a character grid with legend, which works
with every model. With `llm.vision = true` and the optional [isogen](https://content.minetest.net/packages/buckaroobanzay/isogen)
mod it renders PNG images instead, including isometric views from each corner. Images go to the model as a user message
after the tool results, only the most recent `llm.max_images` are sent, and they are not stored with the session.

Materials: `suggest_palette` lists the game's building blocks by family (wood, log, stone, brick, plaster, metal, wool,
other) with their stairs and slabs (found by craft recipe or name), glass, lights and fences, doors, trapdoors and
beds (with a rough material and whether they go through `place_item`), furniture by category (seat, table, storage,
kitchen, bathroom, lamp, decor; found by words in the node name or description, with how to orient it and the
neighbouring nodes it takes; only the best piece of each category unless `family = "furniture"` or a filter is
given), plus a few ready-made style combinations
that include a door. Map colors are included when `isogen` is installed. The `roof` tool uses the same lookup to find
stairs for materials outside the `stairs:` naming scheme.

Multi-node items: `place_item` places doors, beds and similar items through their own `on_place`, with a proxy of the
player whose look direction and position follow `facing` (the side a player stands on to place it: for doors the side
you walk in from, for beds the foot end; the proxy stands 2 nodes out on that side, so facedir nodes the engine turns
by the placer's position agree). All parts, variants (double door wings) and metadata (door state, owner) are set by the
item's mod, and the result is undoable. `set_node` and `set_nodes` hand such items (e.g. `doors:door_wood`,
`beds:bed`) to `place_item` automatically. Door nodes that are their own item and write a `<name>_top` node in their
`on_place` (the sliding doors of scifi_nodes) count as such items too; their `_top` and `_opened` nodes are parts. So
do nodes that only work when their `after_place_node` runs: the elevator mod's motor and cabin (`elevator:motor`,
`elevator:elevator_off`; `elevator:elevator_on` and the placeholder are parts). The other build tools and
`build_script` refuse them, and refuse their
parts (`doors:door_wood_a`, `doors:hidden`, `beds:bed_top`) with a pointer to the item to place instead. In
`build_script`, `place(x, y, z, item, facing)` plans such an item; it is placed after all nodes are written, in the
same undo step. When a build overwrites one half of a door or bed (VoxelManip writes run no `on_destruct`), the half
left next to it is removed in the same undo step and reported as a warning.

Orientation: `set_node`, `set_nodes`, `fill_area`, `line`, `build_layers` palette entries and `build_script` accept
`facing` (north/south/east/west/up/down: the direction the node's front faces, as if placed by hand), `climbs`
(stairs: the direction you walk going up), `upside_down` (stairs, slabs), `along` (fence gates and flat panes: x or z,
the line they run along), `axis` (x/y/z for logs) and `attach` (direction of the solid node a torch, sign or ladder
hangs on) instead of a raw `param2`. The value is computed from the node's `paramtype2` (facedir, 4dir, wallmounted
and their color variants). `get_node` reports a placed node's orientation the same way and `get_node_def` says which
arguments apply.

Torch-like nodes that come as separate floor/wall/ceiling nodes (`default:torch`, `default:torch_wall`,
`default:torch_ceiling`) get the variant matching `attach`. Wallmounted nodes placed without any orientation hang on a
neighbouring solid node (lights prefer the floor, signs and ladders a wall); `set_node`, `set_nodes` and
`build_script` warn when one is attached to a non-solid node. Fences, walls and connected panes have no orientation:
orientation arguments for them are ignored with a note.

Orientation feedback: every build tool reports the oriented nodes it placed as `oriented`
(`{"stairs:stair_wood": {"climbs=north": 8}}`), and after writing checks them against the world. A stair warns when
the neighbouring steps of its flight rise in another direction, or (without a flight) when its low side faces a solid
block while its high side is open; chests, furnaces and other facedir nodeboxes/meshes warn when their front faces a
solid block while their back is open. A raw `param2` on an orientable node gets a note with its meaning
(`param2=1 on 'stairs:stair_wood' = climbs=east`). `get_area` and the text views of `render_view` give each
orientation of a node its own palette entry or legend character; `get_area` labels each row with its z.

Wallmounted furniture: homedecor sofas, armchairs, chairs and beds use a `(color)wallmounted` param2 that their mod
only turns horizontally after placing them (`unifieddyes.fix_rotation_nsew`, `lrfurn.fix_sofa_rotation_nsew`,
detected also inside wrapper functions). They take `facing` (the side their front faces, as when a player places
them) instead of `attach`, report `facing`, are not given a support, and get the same front/back check as facedir
furniture.

Colors (with `unifieddyes`): the same tools and `place_item` take `color` (a dye name like `dark_blue`, `pink`,
`light_grey`) for nodes with a unifieddyes palette: the 32-color `colorwallmounted` palette (sofas, armchairs, beds,
curtains, cabinets), the 256-color `color` palette (lamps, tiles) and the split `colorfacedir` palettes, whose hue
picks another node (`homedecor:banister_wood_horizontal_green`). Nodes with an `airbrush_replacement_node` are swapped
for it (`scifi_nodes:white` -> `scifi_nodes:white_colored`). The index comes from `unifieddyes.getpaletteidx`, so it
matches dyeing by hand; the rotation is kept. Everyday names (purple, navy, beige) and colors a palette lacks map to
the closest one, with a note. In `build_script` it goes in the param2 table (`{facing = "north", color = "red"}`) or
as the last argument of `place()`. `get_node` and `get_area` report the color of placed nodes (`color=dark_red`),
`get_node_def` says whether a node can be colored and which names its palette has.

Footprint: `get_node_def` lists the nodes a node's shape reaches into besides its own position, per orientation
(`"facing=north": "3 nodes: its position and 2 west"`). It comes from the selection, collision and node boxes rotated
by param2 the way the engine does, or the bounds of the `.obj` mesh when there are no boxes. `set_node` and
`place_item` report the area a placed node `occupies`, and every build tool warns when a shape reaches into a
taken position or into the shape of another node it placed.

Script: `build_script` runs model-written Lua in a sandbox that can only plan nodes (`set`, `fill`, `box`, `walls`,
`clear`, `line`, `sphere`, `cylinder`) and read the world (`get`, `ground`, `exists`), in coordinates relative to an
optional `origin`. The plan is written in one undoable step when the script finishes; if it fails, nothing is built.
Time and memory are limited, but the limits are best effort: a determined script can still stall the server briefly.

Ask: `ask_user {question, options?}` pauses the run until the player answers; the answer is returned as the tool
result, so the run continues where it stopped. It must be the last tool call of a step (calls after it are not run).
The system prompt tells the model to ask only when the answer changes what it builds and it cannot find it out itself,
or before huge or destructive changes.

Undo: `undo` reverts the last build changes of the chat it runs in (a top-level chat also reverts its finished
subtasks); the player's other chats are not touched, also when they run at the same time. Nodes that a later step
still on the stack changed again are left as they are, and that step's undo then restores the state from before
both. Snapshots hold only the nodes a step changed, are kept in memory (20 steps per player) and are lost on restart.
Node metadata is not restored.

Admin: `run_lua` runs arbitrary, **unsandboxed** Lua code. It is only offered to players with the `server` privilege. Its `set_node`/`build` helpers can be undone; direct `core.*` calls cannot.

## Plans and subtasks

Plan: `update_plan {items = [{id, title, status = todo|doing|done|failed, area?}]}` keeps a checklist of the model's
steps in the chat. The chat window shows it above the history (`Clear` removes it) and it is stored with the chat.
When history trimming drops the last `update_plan` result, the current plan is added to the system prompt.

Subtasks split a large job: `run_subtask {title, instructions, area?, skills?, palette?}` opens a new chat tab
(`↳ <title>`, after its parent) that gets the instructions (with the area and materials) as its first message and
runs its own agent loop with its own `llm.max_tool_iterations` budget. The parent waits ("waiting for subtask" in its
status line and the HUD) and gets a report back: the subtask's final reply plus what the engine saw itself (the box
it changed, build calls, failed tool calls, steps, end status). Large `get_area` dumps, scripts and images stay in
the subtask, so the parent's context stays small.

* Subtasks get a `# Task` section in their system prompt: do only this task, don't ask (`ask_user` is not offered),
  end with a report (what was built, key coordinates, open problems). They cannot start subtasks themselves.
* With an `area`, build tools in the subtask skip nodes outside it (`skipped_outside_task_area` in the result),
  `place_item` refuses such positions and `build_script` refuses plans that leave it.
* Skills: a subtask gets only the skills listed in `skills` (no keyword hints), to keep its context small.
* Stopping the parent while it waits stops the subtask too. Closing a tab closes its subtasks; closing a running
  subtask's tab reports `closed` to the parent. A subtask that ends with `limit`, `error` or `stopped` reports that
  status and its last message: `continue_subtask {id, message?}` lets it go on in its own chat.
* Undo: a finished subtask's changes are merged into one undo step; `undo_subtask {id}` reverts all of them.
* The player can open a subtask's tab to watch it, or send it a message to correct or continue it.
* After a restart nothing is running: the parent's pending `run_subtask` call counts as not executed, and the plan
  and the subtask tabs are kept.
* `llm.subtasks = parallel`: `run_subtask {wait = false}` starts a subtask in the background (it needs an area that
  does not overlap other running subtasks) and `wait_subtasks {ids?}` collects the reports. Many local endpoints
  (e.g. ollama) serve one request at a time, so this only helps with providers that run requests in parallel.
* `/llm task <instructions>` starts a background subtask of the current chat directly (no area); its result is
  shown like that of any other chat.

## Game and world notes

Games and worlds can give the model standing instructions in a `BUILD_AGENT.md` file (Markdown, read at startup):

* `<gamepath>/BUILD_AGENT.md`: notes on the game, e.g. its node name prefixes or how its doors work. Shipped with
  the game. When a game has none, `<modpath>/games/<gameid>.md` of this mod is used instead.
* `<worldpath>/BUILD_AGENT.md`: notes on the world, e.g. its building style, road materials or areas to keep clear.

They are added to the system prompt as `# Game notes` and `# World notes`, before `llm.system_prompt`, so the more
specific text comes later. Each file is cut at 8000 bytes; keep them short, they are sent with every request. The
name is not `AGENTS.md` so that coding agents working on a game's code don't mistake it for their instructions.

## Skills

Skills are short guides for one kind of build. Built in: `house`, `tower`, `bridge_road` (roads, paths, bridges),
`terrain` (levelling, ponds, hills, gardens), `interior` (furnishing rooms), `mesecons` (circuits; only with
mesecons installed), `scifi` (sliding doors, windows and lights of scifi_nodes; only with scifi_nodes installed),
`factory_bridges` (steel catwalks, stairs, caged ladders and trapdoors; only with factory_bridges installed),
`moreblocks` (slope roofs with hips and valleys, trim; only with moreblocks installed), `unifieddyes` (colored
furniture and blocks; only with unifieddyes installed), `elevator` (elevators between floors; only with the elevator
mod installed), `advtrains` (railways: track lines, curves, switches, slopes, stations, trains; only with
[advtrains](#advtrains) installed), `pipeworks` (item tubes, sorting, filter injectors, water pipes; only with
[pipeworks](#pipeworks) installed) and `technic` (power networks: cables, switching stations, generators, batteries,
machines; only with [technic](#technic) installed). The system prompt lists only their names
and descriptions, so it stays the same and cacheable; the model reads a skill's text with the `load_skill` tool when a
task matches. A skill stays loaded for the whole chat: when the history is trimmed (`llm.max_history`), skills loaded
in the dropped messages are added to the system prompt instead.

`llm.skill_mode` decides how the matching skills are chosen:

* `tool`: the model decides alone (one extra request per skill).
* `hint` (default): skills whose keywords occur in a message and are not loaded yet are named in its
  `[context: ...]` line; the model still loads them itself.
* `auto`: those skills are attached to the message right away (no extra request; for models that rarely call
  `load_skill` on their own). The chat window shows an info line with the attached skills.

Keywords match whole words, case-insensitive, also with a plural ending (`towers`).

Players can manage the skills of each chat tab themselves. The **Skills** button in the chat window opens a list
where every skill has one of three states for that chat:

* **Off**: the model does not see it. It is left out of the skill list in the system prompt, keyword matching skips
  it, and `load_skill` refuses it. Turning off a loaded skill unloads it.
* **Auto** (default): the model, and `llm.skill_mode`, decide when to load it.
* **On**: loaded; a skill that was not loaded yet is attached to the next message (in every mode).

"Use these off-states for new chats" makes new chat tabs start with the same skills turned off. Subtasks always
start with their parent's off-states, and `run_subtask` cannot hand them a skill that is off.

The same from the chat:

* `/llm skills` lists the available skills and their state in the current chat.
* `/llm skills load <name>` attaches the skill to the next message (On).
* `/llm skills unload <name>` removes it (back to Auto): its `build_script` functions stop working right away, and
  the next message tells the model to stop following it.
* `/llm skills off <name>` and `/llm skills auto <name>` turn it off and back to Auto.

Only these exact forms are commands; any other text after `/llm` is sent as a message.

### Your own skills

Every player with `llm` can write skills in game, which only they see. In the Skills panel:

* **New skill** opens the editor: name, keywords, required mods, a one-line description (what the model sees in the
  skill list), the instructions, and an optional helper script (the same as the `lua helpers` block of a skill file).
  **Preview** shows exactly what the model gets. Errors, such as Lua syntax errors in the helper script, are shown
  when you save.
* **Customize** on a built-in, world or mod skill makes your own copy under the same name, which replaces the original
  for you only. Deleting the copy brings the original back.
* **Edit** changes one of your skills; you can rename or delete it there.

`/llm skills edit [name]` opens the editor directly. A player can have up to 30 skills, each with at most 6000 bytes
of text and helper script. They are kept in the mod storage, not in files.

A chat keeps the text a skill had when it was loaded. When you change a skill that a chat has loaded, that chat's
next message carries the new version with a note that it replaces the earlier one. The skill's helper functions
change right away.

**Shared skills.** Players with the `llm_skills` privilege (given to the admin and in singleplayer) choose
"Every player (shared)" at the top of the editor to save a skill for everybody. Shared skills replace built-in, world
and mod skills of the same name; a player's own skill replaces a shared one for that player. Only `llm_skills`
players can edit or delete them (others can Customize a copy), and there can be up to 100. The panel shows who last
changed a shared skill (the button's tooltip has the time), and `[script]` in front of the description marks
skills with a helper script. A helper script runs in `build_script` with the rights of the player whose chat uses it,
the same as code the model writes there. Saving one of your own skills as shared moves it.

**Skills from a chat.** Ask the assistant to keep what worked as a skill ("save this house style as a skill"): it
writes a draft with the `draft_skill` tool, and a **Skill draft** button appears in the toolbar (or use
`/llm skills draft`). The draft opens in the editor; nothing is saved until you press Save. Discard throws it away, a
new draft replaces the previous one, and subtasks cannot write drafts.

**Files.** **Read file** fills in all fields from a skill file (the format below) pasted into Instructions.
Players with the `server` privilege get **To world folder**, which writes the skill to
`<worldpath>/llm_skills/<name>.md`. That file is read at the next start, and a shared or personal skill of the same
name still comes first.

### Skill files

Skill files are Markdown with a header, read at startup from `<modpath>/skills/*.md` and `<worldpath>/llm_skills/*.md`
(world files replace built-in skills of the same name):

```markdown
---
name: bridge
description: Bridges over rivers and gaps: deck, railings, supports, ramps
keywords: bridge, viaduct
requires: stairs
---
## Plan
- ...
```

`name` defaults to the file name, `requires` lists mods that must be installed and `privs` the privileges a player
needs (both optional).

A skill can add functions to `build_script`: a ```` ```lua helpers ```` block in the file (or `script` in
`llm.register_skill`) runs in the same sandbox before the model's code in every `build_script` of a chat in which
the skill is loaded, under the same limits. Its global functions, with the `--` comment lines directly above them,
are listed at the end of the skill text, so the model knows their arguments. The built-in skills add
`foundation` and `windows` (house), `wall_stair`, `battlements` and `round_battlements` (tower), `road` and
`bridge` (bridge_road), `flatten`, `pond` and `scatter` (terrain), `scifi_door`, `window_run` and
`ceiling_lights` (scifi), `steel_deck`, `catwalk`, `steel_railing`, `steel_stairs`, `steel_ladder` and `support`
(factory_bridges), `mb_shape`, `slope_roof` and `hip_roof` (moreblocks) and `elevator` (elevator):

````markdown
```lua helpers
-- Pillar of node from y1 to y2 with a light on top.
function lamp_post(x, z, y1, y2, node, light)
	fill(x, y1, z, x, y2, z, node)
	set(x, y2 + 1, z, light)
end
```
```` Keep the text below about 6000 bytes (tool results are cut at 8000). Other mods register
skills with Lua:

```lua
llm.register_skill("mesecons_basics", {
	description = "Mesecons circuits: wires, switches, lamps, pistons",
	keywords = {"mesecon", "circuit", "piston"},
	requires = {"mesecons"},
	body = [[...]],
})
```

## Adding tools from other mods

```lua
llm.register_tool("my_tool", {
	description = "What it does",
	parameters = {
		type = "object",
		properties = { pos = llm.schema.pos() },
		required = { "pos" },
	},
	privs = { interact = true }, -- optional
	func = function(playername, args, ctx) -- ctx.session: the chat session (nil outside the agent loop)
		local pos = llm.util.pos(args.pos) -- raises a clean error on invalid input
		return { result = "..." } -- table (sent as JSON) or string; error() to fail
	end,
})
```

`llm.vm.write(playername, pos1, pos2, fn)` is the protection-checked, undoable bulk writer used by the built-in tools.

## Mods that track node positions

The build tools write with VoxelManip or `core.set_node`, which runs no `after_place_node` and no `on_dignode`. Mods
that keep their own database of node positions register a write hook to hear about every change the build tools,
`place_item` and `undo` make to their nodes:

```lua
llm.register_on_write({
	nodes = {"group:my_tracked", "mymod:node"}, -- a change is reported when its old or new node is one of these
	-- optional, before a build tool changes the node: a reason string refuses the change (reported to the model as
	-- skipped_refused / refused_because); not asked for undo and for what an item's own on_place wrote
	check = function(playername, pos, oldnode, newnode) end,
	on_change = function(pos, oldnode, newnode) end, -- after the change is in the map
})
```

`llm.place.register_floor_item(name)` makes `place_item` point at the node below the position (for items that place
at `pointed_thing.above` on the ground), `llm.place.register_direct_node(name)` lets the build tools write a node
that otherwise counts as a part of its item (a hidden node that drops a different craftitem),
`llm.place.register_setup_item(name)` sends a node to `place_item` because its `after_place_node` needs the placer
(owner, facing from the look direction).

### advtrains

With [advtrains](https://content.luanti.org/packages/orwell/advtrains/) installed (`compat/advtrains.lua`):

* Tracks written or removed by any build tool or by `undo` are kept in advtrains' node database, so trains see them
  right away (and don't drive on removed ones).
* Changing a track needs the `track_builder` privilege, and tracks with a train, a track circuit break or a signal
  influence point on them are left alone.
* `place_item` uses the track placers (`advtrains:dtrack_placer`, `advtrains:dtrack_slopeplacer` and the other
  placers) like a player placing them on the ground, so new tracks connect to their neighbours and pick curves.
* Plain tracks (straights, curves, switches, slopes, bumpers) can be written directly with `set_nodes`. ATC, LuaATC,
  stop and detector rails set up metadata in their own placement code and still need their placer.
* Placers used more than about `active_block_range` mapblocks away from the player only update the database; the
  node appears when its mapblock is loaded again (advtrains does this, not the mod).
* `lay_track` (needs `track_builder`) plans and builds a whole line from `from` to `to`: straight and diagonal runs,
  45 degree curves (two curve nodes joined by a knight's step) and ramps for the height difference (`slope`: gentle,
  3 nodes per height, or steep, 2). It continues an existing track whose open end is at or next to `from` (switch
  branches included) and joins one at `to`; otherwise `start_heading` / `end_heading` fix the direction. `via`
  points shape the route, existing tracks are avoided, `bed` puts a node under the track, `clearance` (default 3)
  clears the profile wagons collide with: the nodes above the track and the solid nodes in the 3x3 around it from
  track level up (platforms, signals and other tracks stay), and `dry_run` only plans. The route is an A* search over position, heading and turn state
  (`compat/advtrains_route.lua`); the nodes are looked up from advtrains' own connection tables and written
  through the build writer (protection, undo, node database). The result lists the segments, ramps and the open
  ends of the new line.
* `list_wagons` lists the wagon types (locomotive, driver stand, seats, freight, length, max speed). `place_train`
  (needs `train_operator`) puts a train of those wagons, front first, on a track: the front at `pos`, the wagons
  behind it on the track, which must be long enough and free of other trains; `facing` picks the direction, by
  default the one with room behind and the longer track ahead. Trains are not covered by `undo`: `remove_train`
  removes one (by id or a position it stands on; own trains only, all with `train_admin`, not with players aboard).

### pipeworks

With [pipeworks](https://content.luanti.org/packages/VanessaE/pipeworks/) installed (`compat/pipeworks.lua`):

* Tubes, pipes and the devices they connect to, written or removed by any build tool or by `undo`, run pipeworks'
  own neighbour scan, so tube and pipe lines connect (and reconnect after a removal) as if a player placed them.
  `build_script` runs `on_construct` of the connected variant (sorting tubes keep their inventory).
* Filter injectors, node breakers, deployers, dispensers and teleport tubes store their owner (and the wielders
  their facing) when placed: the build tools send them to `place_item`.

### technic

With [technic](https://content.luanti.org/packages/RealBadAngel/technic/) installed (`compat/technic.lua`):

* Cables, machines and switching stations written or removed by any build tool or by `undo` drop technic's cached
  power networks around them; the switching station rebuilds its network within a second, as technic itself does
  when a cable in the middle of a network is dug. A switching station written without its `on_construct` gets its
  node timer started. (Node timers, and with them the networks, only run in active blocks near a player.)
* `technic_network_info` takes the position of a cable, machine or switching station and reports the network read
  from the world (tier, cables, switching stations, machines with their role and status text) and, once it runs,
  supply, demand and battery charge from technic's cache, with the problems found: no switching station, a
  station without a cable below it, a machine touching no cable of its tier, overload, no producer, demand above
  supply.

## Tests

Integration tests use [mtt](https://github.com/BuckarooBanzay/mtt): enable the `mtt` mod in a world with
advtrains, pipeworks, technic and minetest_game and start a server with `mtt_enable = true` and `mtt_filter = llm` (singlenode
mapgen). It runs the tests and exits with code 0 on success.

## License

* Code: MIT, see [license.txt](license.txt)
