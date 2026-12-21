# Proposal: a plan mode for the build agent

Status: proposal, not implemented (2026-12-21).

The mod already has a plan checklist (`update_plan`), a way to pause and wait for the player (`ask_user`), and task
areas that clip builds (used by subtasks). Plan mode would mostly join these together: a read-only phase that ends in a
plan the player approves, and only then any building.

## What it would improve

1. **Wrong builds are caught before they cost anything.** A run like the [large factory](../prompts/large-factory/large-factory.md)
   takes about 25 minutes. Today the player only sees a wrong spot, size, style or material once it is built. Then it
   has to be undone or fixed, which costs more steps and more tokens. With plan mode, a wrong assumption costs one
   rejected plan.
2. **One review instead of several questions.** The system prompt allows at most one `ask_user` question per message
   and otherwise says "choose sensible defaults and build". A plan puts all the defaults in front of the player at
   once: where, how big, which materials, which parts, and what gets overwritten. The player can fix all of them in
   one reply.
3. **Approval gates destructive work more reliably.** "Ask before huge or destructive changes" is only a prompt
   instruction now, so the model decides for itself whether to ask. In plan mode the engine blocks writes until the
   player approves.
4. **Subtasks are better set up.** Plan items already carry areas. If the player approves them first, overlapping
   areas, missing joints and bad splits are caught before parallel subtasks start.
5. **Weaker models do better.** The recommended models are known for holes and missing floors. Making them look at the
   terrain and write down coordinates before building gives them a check step they tend to skip.
6. **Plans can be reused.** An approved plan is a short, editable description of the build. It could be saved and run
   again elsewhere.

## Design

### 1. Mark tools as reading or writing ([tools/init.lua](../tools/init.lua))

- Add `readonly = true` to tool definitions. Any tool without the flag counts as a write tool, so new or compat tools
  are blocked unless they opt in.
- Read-only tools: `get_*`, `find_nodes`, `list_*`, `search_items`, `get_node_def`, `render_view`, `suggest_palette`,
  `inspect_schematic`, `technic_network_info`, `ask_user`, `update_plan`.
- Blocked: everything else, including `run_lua`, `configure_device`, `save_schematic`, `teleport_player`, `undo` and
  `run_subtask`.
- Enforce this in both places:
  - `llm.tool_usable` ([tools/init.lua:30](../tools/init.lua#L30)), so blocked tools are not offered to the model;
  - `prepare` ([tools/init.lua:73](../tools/init.lua#L73)), so a blocked tool the model calls anyway is refused.
- The check is something like `if s.mode == "plan" and not def.readonly then`. It sits next to the existing
  `available` check.

### 2. Session state and how to turn it on

- `s.mode = "plan"` is stored with the session, like `s.plan`.
- Ways to turn it on:
  - `/llm plan <message>`;
  - a "Plan first" toggle next to the input in [ui.lua](../ui.lua);
  - a new setting `llm.plan_mode = off | manual | always`. The default would be `manual`.
- Subtasks never run in plan mode. They run unattended, and the parent's plan has already been approved.

### 3. A `propose_plan` tool that pauses like `ask_user`

- Parameters: `{summary, items[{id, title, area}], materials, estimate_nodes, risks}`.
- It writes `s.plan` the way `update_plan` does. It then sets `ctx.await` with the options **Approve / Revise /
  Cancel**, the same way [tools/ask.lua:41](../tools/ask.lua#L41) does. The existing pause at
  [session.lua:731](../session.lua#L731) handles the rest: the HUD shows the open question, it survives restarts, and
  the options appear as buttons.
- `session.answer` ([session.lua:963](../session.lua#L963)) gets a check for "is this a plan approval":
  - **Approve:** clear `s.mode` and record the approved areas. The tool result becomes "approved, build it now". The
    loop continues at `w.iteration + 1` with all tools offered again.
  - **Any other text:** it goes back to the model as feedback, and the session stays in plan mode.
  - **Cancel:** works like the existing dismiss.

### 4. System prompt ([session.lua:132](../session.lua#L132))

- In plan mode, add a `# Plan mode` section: build tools are unavailable, so look around and choose materials, then
  end with `propose_plan`.
- The plan must include:
  - a world-coordinate area for each part;
  - the materials;
  - an estimated node count;
  - anything it would overwrite or remove (existing builds, trees).
- Point 6 of "How to work" (write the steps down with `update_plan`) becomes a requirement in this mode, not a
  suggestion.

### 5. Hold the build to the approved areas

- After approval, store the union of the approved item areas as `s.approved_area`.
- Extend `util.task_area()` ([util.lua:104](../util.lua#L104)) to fall back to it. The clipping already in
  [tools/vm.lua:41](../tools/vm.lua#L41) (`skipped_outside_task_area`) and the refusal in build_script
  ([tools/script.lua:626](../tools/script.lua#L626)) then apply to the main chat with no further changes. This is the
  change that makes approval mean something to the engine, not just to the model.
- Allow a margin of a few nodes, and let the player choose "Approve (no area limit)".

### 6. Previews while planning (second phase)

- **`build_script` dry run:** the sandbox already collects nodes in `ctx` before writing them
  ([tools/script.lua:429](../tools/script.lua#L429)). A `dry_run = true` flag that is allowed in plan mode would return
  the node count, bounds, warnings and script errors. The plan would then show real numbers, and broken scripts would
  fail before approval.
- **In-world preview:** while a proposal is open, draw each item's area as a box (particle or entity edges, like
  WorldEdit markers).
- **Automatic checks at proposal time:** report non-air nodes inside each area and protected nodes (from
  `core.is_protected`) as warnings in the plan.

## Risks and how to handle them

- **The model stops without calling `propose_plan`** (it writes the plan as text instead). If a plan-mode run ends
  without a proposal, add one reminder and run one more step. If that also fails, show the text with the same
  Approve/Revise buttons.
- **Exploring forever:** use a separate step budget for planning, sent through `budget_note`
  ([session.lua:670](../session.lua#L670)), that tells the model to propose after N steps.
- **The prompt cache misses once when the tool list changes at approval.** This happens once per run and costs far
  less than a wrong build.
- **An extra wait for the player.** That is why `manual` would be the default rather than `always`.

## Suggested order

1. **Phase 1:** steps 1 to 4. Small: a flag on each tool, one new tool, and branches in `session.answer` and the
   system prompt. It mostly reuses the `ask_user` pause.
2. **Phase 2:** step 5. Small change, big effect on safety.
3. **Phase 3:** step 6, the dry run and the in-world preview.
