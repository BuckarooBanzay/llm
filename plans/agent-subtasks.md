# Plan: plans and sub-chats (agent subtasks)

Goal: let the model split a large job into smaller subtasks, each run in its own chat with its own context, and
collect the results in the chat that started them.

Each chat already runs its own async loop (`step` → `run_tools` → `step` in `session.lua`), tools receive
`ctx.session`, and protection and undo checks are concentrated in `tools/vm.lua` and `tools/place.lua`. A subtask
can therefore be an ordinary session with a parent.

## 1. Plan tool (no engine changes)

Add an `update_plan` tool that takes a list of `{id, title, status = todo|doing|done|failed, area?}`.

- Stored as `s.plan` and persisted in `storage.lua`.
- The result echoes the plan back.
- When history trimming drops the last `update_plan` result, the current plan goes back into the system prompt,
  the same way skills are restored through `reloaded` in `request_messages`.
- The UI shows it as a small checklist above the history.

This is useful on its own, and each plan item can later become a subtask.

## 2. Sub-chats as child sessions

Add a `run_subtask` tool:

```
run_subtask {title, instructions, area = {pos1, pos2}?, skills = {...}?, palette = "..."?}
```

It creates a normal session with these extra fields:

- `parent_uid`
- `task = {instructions, area}`
- `depth = 1`

It sends `instructions` as the first user message (the parent's `[context]` line plus the area, with the listed
skills attached) and runs the usual loop. When the child finishes, the tool returns a report to the parent.

Why a real session: tabs, HUD, stop, persistence and "send a message to continue" come for free, and the player
can open a child tab to watch or correct it.

Context isolation is the main win: large `get_area` dumps, scripts and render images stay in the child, and the
parent only sees a short report, so its context stays small and cache-friendly.

## 3. Engine change: async tools

`llm.run_tool` is synchronous today. A tool definition can set `async = true` with
`func(playername, args, ctx, done)`; `run_tools` then waits for `done(result, failed)` before moving on to `i + 1`.

- If the parent is stopped while it waits, the child is cancelled too.
- If the child ends with `limit`, `error` or `stopped`, the parent gets that status plus the child's last
  message, and can decide to retry, continue or report.
- The parent's status line shows "waiting for subtask: <title>".

## 4. Child system prompt

The same `system_prompt()` plus a stable `# Task` section, so prompt caching still works per child:

- "You are a worker for another chat. Do only this task. No one reads your replies until you finish, so don't
  ask questions; pick defaults."
- "Stay inside the area pos1–pos2." Enforced: `ctx.session.task.area` is checked next to the existing
  `core.is_protected` calls in `tools/vm.lua` and `tools/place.lua`; a build outside the area fails with an error.
- A different `# Replies` section: "End with a report: what you built, key coordinates (doors, floors, attach
  points), problems left open."

Tool filtering: `llm.get_tool_defs(playername, s)` takes the session, and tool definitions get an optional
`available(s)` predicate. `run_subtask` is hidden in children (no recursion).

## 5. Report to the parent

The child's final reply plus facts the engine collects itself (which, unlike the model's claims, can be trusted):

- bounding box of everything it changed
- number of build calls and failed tools
- steps used
- end status

For the bounding box, `undo.begin` needs the session: pass the uid through `ctx` into `undo.begin` (five call
sites: `tools/lua.lua`, `tools/place.lua`, `tools/script.lua`, `tools/vm.lua` ×2).

## 6. Undo per task

Tag undo entries with the session uid and add `undo_subtask {id}`, which reverts all of a child's entries in
reverse order. `MAX_ENTRIES = 20` in `tools/undo.lua` is too small for a build split into several subtasks: count
entries per task, or merge a child's entries into one when it finishes.

## 7. UI, HUD and lifecycle

- Child tabs are titled `↳ <title>` and grouped after their parent.
- The HUD shows children nested under their parent.
- Closing the parent closes its children.
- After a restart nothing is busy (as today): the parent's pending call becomes "not executed", the plan
  survives, and "continue" resumes it.
- Optional: `/llm task <text>` lets the player start a background sub-chat directly.

## 8. Settings

- `llm.subtasks` = `off|sequential|parallel` (default `sequential`)
- `llm.max_subtasks`: subtasks per user message
- Each child gets its own `llm.max_tool_iterations` budget

Start with sequential. Parallel children building next to each other can collide, which is only safe once areas
are enforced and don't overlap, and many local endpoints (e.g. ollama) serve one request at a time anyway. In
parallel mode `run_subtask` gets `wait = false`, and a `wait_subtasks {ids}` tool collects the results.

## Order

1. `update_plan` and the UI checklist.
2. Async tools; `run_subtask` with one child at a time and depth 1; child tabs; the report.
3. Area enforcement; undo tags and `undo_subtask`; HUD tree.
4. Parallel mode and `/llm task`.

## Open questions

- Child tabs: normal visible tabs, or hidden behind a toggle to keep the tab bar clean?
- A cheaper `llm.subtask_model` for workers? Easy, since `chat_completion` reads its config per call.
- Skills: inherit the parent's loaded skills, or only the ones listed in `run_subtask`? Leaning towards explicit
  only, to keep worker context small.
