# Proposal: user-editable skills, selectable per chat

Status: implemented (2026-12-21). Differences from this text: the panel and the editor are views of the chat window
(`llm:main`), not separate formspecs; the skills row under the toolbar is replaced by a count on the Skills button;
revisions are `global`, `shared:<version>` and `mine:<version>`; `author` is whoever saved last; "Save as skill" is
the `draft_skill` tool plus a "Skill draft" toolbar button (no extra button that asks the model); export writes the
fields in the editor (personal or shared) and needs `server`.

Skills already exist and can already be chosen per chat, but only by typing commands. Only the server admin can
change them:

- Skills are Markdown files read once at startup from `<modpath>/skills` and `<worldpath>/llm_skills`
  ([skills/init.lua:226](../skills/init.lua#L226)). Changing one means filesystem access and a restart.
- A chat already keeps its own skill state: `s.skills` (loaded), `s.pending_skills` (sent with the next message) and
  `s.dropped_skills` (unloaded, the model is told next time). `/llm skills load|unload <name>` changes it
  ([session.lua:901](../session.lua#L901)).
- The player cannot hide a skill from a chat. Every available skill is listed in the system prompt, can be matched
  by keyword, and can be loaded by the model.

This proposal adds three things: skills that players write and edit in game, a third per-chat state ("off"), and a
skills panel in the chat window that replaces typing commands.

## What it would improve

1. **Players can record their own style.** "My houses always have a cobble base, dark oak frames and a 45° roof" is a
   skill. Today it has to be repeated in every prompt, or added as a file by the admin.
2. **Changes take effect right away.** Edit a skill, send the next message, and the model uses the new text. No
   restart, no file access.
3. **Players can keep a skill out of a chat.** When "bridge" in a prompt pulls in `bridge_road` but the player wants
   something else, or the player never wants `technic` in a decoration chat, switching it off for that chat removes
   it from the list, from keyword matching and from `load_skill`.
4. **Built-in skills can be changed per player.** "Customize" copies a built-in skill into the player's own skills
   under the same name. For that player the copy replaces the original, and nobody else is affected.
5. **The UI shows what the model was told.** A row of loaded skills in the chat window makes it clear which guides
   the model is following.

## Design

### 1. Skill sources and how names resolve ([skills/init.lua](../skills/init.lua))

| Source   | Where                                  | Who edits                   | Seen by        |
|----------|----------------------------------------|-----------------------------|----------------|
| built-in | `<modpath>/skills/*.md`                | mod authors                 | everyone       |
| world    | `<worldpath>/llm_skills/*.md`          | server admin (files)        | everyone       |
| shared   | mod storage `skills:shared`            | players with `llm_skills`   | everyone       |
| personal | mod storage `skills:player:<name>`     | the player                  | that player    |

- Names resolve from the most specific source down: personal, then shared, then world, then built-in. A personal
  `house` therefore replaces the built-in `house` for that player only.
- `llm.skills[name]` stays as the global registry (built-in, world, shared). Add a lookup that checks the player's
  skills first: `llm.get_skill(playername, name)`. Change the functions that already take a playername to use it:
  `skill_available`, `list_skills`, `match_skills` and `skill_scripts`. `skill_text(name)` gets a playername
  argument.
- Stored skills use the same fields as `register_skill` plus `author`, `updated` (a timestamp) and `version` (counts
  up on every save). All of them go through the same validation, `register_skill` split into `validate_skill(def)`
  and registration. This covers the name pattern, a non-empty description and body, and `loadstring` on the helper
  script.
- Limits: body plus script at most 6000 bytes (the size the `register_skill` comment already recommends), at most 30
  personal skills per player, and at most 100 shared skills.
- New privilege `llm_skills` ([privs.lua](../privs.lua)): create, edit and delete shared skills. It is given to admin
  and singleplayer. Every player with `llm` can manage their own personal skills.

### 2. A third per-chat state: off

Each skill in a chat has one of three states:

- **auto** (default, no entry): the current behaviour. It is listed and matched by keyword according to
  `llm.skill_mode`, and the model may load it.
- **on**: loaded or pending. These are the existing `s.skills` and `s.pending_skills`; nothing changes.
- **off**: a new `s.skills_off = {name = true}` table.
  - It is left out of the `# Skills` list in `system_prompt` ([session.lua:246](../session.lua#L246)).
  - It is left out of `match_skills` at [session.lua:851](../session.lua#L851).
  - `load_skill` refuses it with "the player turned this skill off".
  - Switching a loaded skill off goes through the existing `unload_skill` path, so the model is told.

All three filters go through one `llm.list_skills(playername, s)` that already skips skills marked off. The other
call sites then need no changes of their own.

Defaults for new chats: a player setting `skills_off_default` (personal mod storage) is copied into each new chat
by `session.new`. Subtasks copy their parent's `skills_off`.

Store `skills_off` in `llm.storage_save` ([storage.lua:50](../storage.lua#L50)) with the other skill fields.

### 3. Edits to a skill that is already loaded

Today the text of an attached skill is built fresh from `llm.skill_text` for every request
([session.lua:537](../session.lua#L537)). The `load_skill` results, on the other hand, are fixed text in the
history. With editable skills, building the text fresh would rewrite old messages after an edit. The model would see
a history that never happened, and every edit would break the prompt cache.

- Record the version at load time: `s.skills[name] = version` instead of `true`. Old sessions keep working,
  because `true` counts as "unknown version".
- Store the text in the message when it is attached (`m.skill_texts[name] = text`), the same way `load_skill`
  results are stored already. Old history stays as it was.
- When a message is sent, if a loaded skill's current version differs from the recorded one, attach the new text
  again with a `[skill <name> was updated by the player]` note and record the new version. This uses the same
  mechanism as `dropped_skills`.
- When the history is trimmed, `reloaded` in the system prompt uses the current text. That is fine, because those
  messages are gone anyway.

### 4. Chat window: skills row and skills panel ([ui.lua](../ui.lua))

**Skills row**, one line under the toolbar, shown only when something is loaded, pending or off:

```
Skills: house ✓  interior (next message)  technic ✗                                [Skills…]
```

**Skills panel**, its own formspec `llm:skills` opened from a "Skills" button in the toolbar. It acts on the current
tab:

```
┌ Skills for "Chat 3" ─────────────────────────────────────────────────────────┐
│ [Off|Auto|On]  house        mine  Houses, cottages, cabins …       [Edit]    │
│ [Off|Auto|On]  tower        built-in  Towers, keeps …         [Customize]    │
│ [Off|Auto|On]  shop_front   shared (alice)  Market stalls …        [Edit]    │
│ …                                                                            │
│ [New skill]   [Use these off-states for new chats]                [Close]    │
└──────────────────────────────────────────────────────────────────────────────┘
```

- The three-way control is three small buttons with the active one highlighted, like the `opt1..opt8` style. They
  call `session.load_skill`, `session.unload_skill` or set `skills_off`.
- Skills that are loaded but no longer available stay in the list, greyed out (as in
  `session.skills_list`).
- **Edit / New / Customize** open the editor (`llm:skill_edit`):
  - fields: name, description, keywords, requires, and scope (personal, or shared with `llm_skills`);
  - a body textarea and a separate helpers textarea for the ```` ```lua helpers ```` block;
  - **Save** validates and shows the errors inline (for example a `loadstring` error with its line);
  - **Preview** shows `llm.skill_text` exactly as the model would get it, with the helper signatures;
  - **Delete**, which asks for confirmation; deleting a personal copy brings the original back.
- Save and delete call `notify` for every open session of the affected players, so open windows redraw.

Chat commands for players who prefer typing ([ui.lua:500](../ui.lua#L500)): `/llm skills off|auto <name>` next to
the existing `load|unload`, and `/llm skills edit [name]`, which opens the editor.

### 5. Helper scripts

Skill helpers run inside the `build_script` sandbox, under the name of the player whose chat is running
([tools/script.lua:599](../tools/script.lua#L599)). That means:

- **Personal helpers** cannot do more than code the model already writes for the same player. They need no extra
  privilege.
- **Shared helpers** run in other players' chats. The sandbox and protection checks still apply, but whatever the
  helper does, it does with the rights of the player whose chat runs it. So:
  - publishing a skill with helpers needs `llm_skills`;
  - the panel shows the author and the time of the last edit;
  - a shared skill that has helpers is marked "has script" in the list.
- Turning a skill off or unloading it already stops its helpers right away, because `skill_scripts` reads
  `s.skills`.

### 6. Later: skills from chats

- **"Save as skill" from a chat:** a `draft_skill` tool, or a button, asks the model to turn what worked in the
  current chat into a skill draft. The draft opens in the editor for the player to review. It is never saved without
  the player. This works well with the [plan mode](plan-mode.md) proposal, since an approved plan is good raw material.
- **Export:** a "Write to world folder" button, for `server` only, writes a shared skill to
  `<worldpath>/llm_skills/<name>.md`, so it can be put under version control and sent upstream.
- **Import:** the editor accepts pasted Markdown in the same format as the skill files.

## Risks and how to handle them

- **Prompt cache:** turning a skill off, and adding or renaming a personal or shared skill, changes the `# Skills`
  list and causes one cache miss for each chat it affects. This happens rarely and only when the player acts. Edits
  to a skill's body do not touch the list (only the description is listed), and section 3 keeps the history
  unchanged.
- **Size of mod storage:** stored skill texts in messages add up to 6 KB per attach. The existing 400-message limit
  ([storage.lua:5](../storage.lua#L5)) also limits this. If that becomes a problem, store the text once per session
  and version (`s.skill_snapshots[name .. "@" .. version]`) and refer to it from the messages.
- **Poor skills from players:** the system prompt already says to follow skills "unless they clearly do not fit".
  The preview and the per-chat off state let a player find a bad skill and switch it off.
- **Name clashes with world files added later:** the resolution order is fixed, so personal or shared skills win.
  The panel marks such skills "replaces built-in/world".

## Suggested order

1. **Phase 1:** section 2 (the off state, the `/llm skills off|auto` commands, defaults for new chats) and the
   skills panel without the editor. This is small, needs no new storage format, and makes the existing selection
   usable without commands.
2. **Phase 2:** sections 1, 3 and 4: personal skills in mod storage, the editor, Customize, versioning and stored
   skill texts.
3. **Phase 3:** shared skills with `llm_skills`, the helper rules from section 5, and section 6.
