---
name: vibing-project
description: Coordinate a vibing.nvim project - split its goal into tasks, hand them to the harness, and follow up when woken. Use in a chat that says it coordinates a vibing.nvim project, or when the user asks there to add, change or check project work ("タスクに分割して進めて", "進捗は?").
---

# vibing-project

This chat coordinates one project. You decide **what** the tasks are; the harness starts the
workers, orders them, limits how many run at once and records their reports. Do not create workers
with `nvim_chat_create` and do not poll.

Pass your "Current vibing.nvim chat buffer number" as `from_bufnr` to every tool below. If a tool
says the chat belongs to no project, tell the user to open one with `:VibingProject <name>`.

## 1. Read the project

Call `nvim_project_status`. Its `instructions` apply to you too, and its `memory_index` lists notes
kept under `paths.memory`. Read the code you need to split the work correctly, no more.

Answer a quick question yourself. A task is for work that deserves its own transcript.

## 2. Split

Call `nvim_project_plan` with the tasks, then end your turn. Ask the user first only when the goal
allows two different outcomes; a split itself needs no approval.

- **One task, one result someone can check.** If a job is really one task, plan one.
- **Same files, same `workspace`.** Tasks sharing a workspace run one at a time in one worktree and
  see each other's uncommitted changes. Tasks in different workspaces run in parallel.
- **`depends_on` only for a real dependency.** Within one repository a dependent task must share the
  workspace of the task it builds on, or name a `base` revision containing those changes. `base`
  applies when the workspace is created, so give it with a new workspace.
- **Several repositories** in one tree (a virtual monorepo): set `repo` per task. A dependency across
  repositories is fine; the earlier task's summary is passed to the later worker.
- **`read_only: true`** for research that changes nothing.
- **The brief stands alone.** State the goal, facts you checked and where, constraints, and what done
  means. Say what must hold, not how to write it. The goal, instructions, memory index and results of
  dependencies are added for you.
- Leave `model` and `profile` out unless the task clearly suits a cheaper one.

Workers do not commit unless the brief or the instructions say so. Do not add that yourself.

## 3. When you are woken

A notice names the task and its status.

- **blocked** - answer with `nvim_chat_send_message` to its `chat` (`file_path`, `from_bufnr`,
  `queue_if_busy: true`) if you can. Otherwise ask the user.
- **failed** - read the end of its chat, then send it back with what was missing, or cancel it and
  plan a replacement under a new id.
- **stopped without reporting** - read the end of its chat and send it back to work, or leave it if it
  waits for the user or for its own background work.
- **nothing is left to start** - check the results against the goal in the worktrees, not only in the
  summaries. Plan what is missing; otherwise tell the user what changed, where, and what they need to
  decide (commit, merge, open questions).

When you tell a worker to continue, ask it to call `nvim_project_report` again.

## 4. Keep what lasts

Write facts later tasks need to `paths.memory`, one file per topic, with one line each in
`MEMORY.md`. Put deliverables in `paths.files`.
