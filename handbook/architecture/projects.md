# Projects and the Task Harness

`:VibingProject` is a coordinator chat plus a scheduler on top of the orchestration layer
(`handbook/architecture/orchestration.md`). The coordinator, an LLM, decides what the tasks are. Lua
decides when each one starts. The workflow the coordinator follows is the bundled
`agent-plugin/skills/vibing-project/SKILL.md`.

## Flow

1. `presentation/project/controller.lua` creates the project and the coordinator's draft.
2. `nvim_project_plan` → `application/project/service.lua` validates and saves the tasks.
3. `application/project/dispatcher.lua` starts every task `domain/project/schedule.lua` returns:
   worktree (`workspace.lua`), chat, frontmatter, brief (`brief.lua`).
4. `nvim_project_report` → `task_report.lua` records the result and tells the coordinator.
5. `supervisor.lua` runs the dispatcher again when the worker's turn ends.

## Decisions

- **State lives in `.vibing/projects/<name>/project.json`, not in the coordinator's context.** A
  compaction or a restart loses nothing. Every change is load, modify, rename into place.
- **Nothing assumes a commit.** Workers may be forbidden to commit, so a dependent task in the same
  repository must share the workspace of the one it builds on, or name a `base`. The plan is refused
  otherwise, because the worker would silently start from a tree without those changes.
- **A workspace is held while its task is running, blocked or failed.** The tree is then half
  finished, and the next task would build on it.
- **Workers are briefed without `from_bufnr`.** With it, the delivery appends the instruction to
  report through `nvim_chat_send_message`, and the coordinator would receive every result twice. The
  link between the chats is still recorded, by `nvim_chat_create`'s own path.
- **A `done` report does not wake the coordinator while other work can proceed.** It is appended as
  a passive notice. `blocked`, `failed` and "nothing left to start" start a turn.
- **The next task starts at the end of the reporting turn, not at the report.** The worker may still
  be writing in the shared worktree until then. `workers.lua` asks the chat itself whether it is in a
  turn, so nothing extra is stored, and a finished worker that is given more to do holds its worktree
  again.
- **A worker that stops without reporting is announced once, by one of two parties.** The completion
  notifier's subscription is used up by the first stop, so the supervisor speaks whenever
  `completion_notifier.will_notify` says the notifier will not. The supervisor is registered before
  the notifier, because the notifier consumes the subscription on the same event.
- **A project remembers its root** (`project_root.lua`). Worker events arrive whatever directory the
  user has moved to, and every recorded chat path is relative to that root.
- **Branches are `vibing/<project>/<workspace>`**, because git cannot create `auth/store` beside a
  branch named `auth`. Workspace names are lowercased: two names differing in case are one directory
  on macOS.
- **A `base` the existing workspace does not contain fails the task** instead of being ignored.
- **Ids start with a letter**, because frontmatter reads `project_task: 007` back as the number 7.
- **A task left `running` without a chat was interrupted while starting.** Opening or resuming the
  project queues it again. One left `running` with a chat that is closed or idle lost its worker, and
  the coordinator is told.

## Limits

- One Neovim per project: two instances editing the same project do not see each other's starts.
- Worktrees and branches are never removed by the harness.
- `instructions.md` and the memory index reach a worker when it starts. Later edits reach only
  workers started afterwards.
