# Multi-Agent Orchestration

Detail behind `.claude/rules/architecture.md` → "Multi-Agent Orchestration". One chat can create
and drive other chats. The whole feature is three MCP calls and a skill — plus a fourth call,
off unless the user opts in, that answers a worker's tool-approval prompt ("Answering a worker's
tool approval", last section). Nothing new was needed to keep the workers apart, since parallel
workers are the existing concurrency guarantee being used rather than extended.

The long middle of this file is the completion-notification machinery, and it is long because
almost every rule in it exists to stop a specific silent failure — a worker that stopped and told
nobody, or a parent woken about a chat that had already restarted.

One chat can create and drive other chats: `nvim_chat_create` (MCP) →
`infrastructure/rpc/handlers/chat.lua` → `application/chat/use_cases/create_chat.lua` →
`view.render`. The orchestrator briefs each worker with `nvim_chat_send_message` and polls it with
`nvim_get_buffer`. The workflow is the bundled
`agent-plugin/skills/vibing-orchestrate/SKILL.md`; there is no command and no scheduler at this
level. `:VibingProject` adds both on top of it (`handbook/architecture/projects.md`).

Nothing new was needed to keep the workers apart. Each chat buffer already owns its own session
id, CLI process and turn (see `handbook/architecture/chat-lineage.md`), so parallel workers are the
existing concurrency guarantee being used rather than extended.

The use case is the fork/subagent shape: it returns a `ChatSession` and touches no presentation
code, and the RPC handler is what renders it. That is also why position validation sits in the
handler — it is an argument the RPC caller supplied, not a property of the session.

Four things it does differently from `:VibingChat`, each for a reason:

- **`position` defaults to `back`.** The chat exists as a listed buffer with no window. A worker
  the model created is not something the user asked to look at.
- **The chat file is written immediately** (`save_now` in the handler), matching `fork.lua`.
  `:VibingChat` leaves the file unwritten until `update_session_id` fires on the first response,
  so returning the path any earlier would name a file that does not exist.
- **`working_dir` is validated up front.** It is a git-root-relative path like the frontmatter
  field, resolved through `Git.resolve_working_dir`. A missing directory is rejected at creation;
  accepted, it would produce a chat that only fails on its first request, in a buffer the user
  is not watching.
- **The chat file still goes to the configured `save_dir`,** not inside `working_dir`. A worker
  attached to a worktree has to outlive `git worktree remove`, and this matches
  `vibing-worktree-create`, which only rewrites an existing chat's frontmatter. (The pre-existing
  and never-called `use_case.create_new_in_directory` does the opposite; `create_new` takes an
  optional `working_dir` instead.)

## Worker cost: reuse vs. new chat, and brief completeness (#810, #811)

Two decisions that look independent — reuse a worker chat across tasks or start a new one,
and how much verified fact to put in a brief — are linked by the same failure mode: an
incomplete brief costs a re-investigation round-trip whichever one you picked. What is
actually measured below is the brief-completeness axis, isolated by holding "reused" fixed:

| Chat | PRs produced | requests | read tokens | notes                                                                                 |
| ---- | ------------ | -------- | ----------- | ------------------------------------------------------------------------------------- |
| 882  | 4            | 209+     | 34.2M+      | reused across tasks; 3 mid-task design round-trips, each re-reading code already read |
| 954  | 5            | 107      | 12.1M       | reused across tasks; brief carried verified facts, no re-reads                        |

Read:new token ratios of 16:1 to 85:1 were measured separately (#807), so **the bill is
dominated by re-reading context, not by generation.**

The difference between 882 and 954 was not "reused vs. not" — both reused the same worker
chat across tasks. It was **whether the worker had to re-investigate**. 882's brief left
facts unverified, so three design round-trips each triggered a fresh read of code already
read earlier in the same chat. 954's brief stated facts as already checked, and the chat
never re-read anything.

A third chat, 884, ran a single task in a fresh chat with a complete brief and no
round-trip (1 PR, 120 requests, 13.2M read) and is deliberately left out of the table above.
Dividing its total by "PRs produced" would compare it to 882 and 954 as if all three chats
were doing the same size of unit work, but 884's one task is not known to be the same
granularity as one of 882's or 954's four-to-five tasks — nothing in the source measurement
(#810, #811) breaks its 120 requests down further, so a per-PR ratio built from it would be
read as evidence about reuse-vs-new cost that this data does not actually support.

### Generalization

- **Reusing a worker saves exactly one brief.** Everything accumulated in that chat's
  context is billed again on every later request, so what a chat saves once, it spends back
  every turn it stays open.
- **A new chat's added cost is the floor (currently ~51k–61k tokens, the number #807
  narrows) plus the brief.** Continuing an existing chat instead costs
  `accumulated context × remaining requests`. Once the remaining work exceeds a few
  requests, that arithmetic favors a new chat — but only if the brief is complete. This is
  the cost model, not a chat-for-chat measurement: 882 and 954 are both reused chats, so
  nothing in the table above is a matched pair of "same work, reused vs. fresh."
- **An incomplete brief buys a round-trip, and a round-trip costs a re-read** — the same
  failure mode whether it happens inside a reused chat (882) or a freshly created one. A
  thicker, fact-checked brief is not only more correct
  (`vibing-orchestrate/SKILL.md` → "Say what must hold, not how to do it", #803); the same
  facts that make it correct are what keep the worker from re-reading, which is where the
  cost actually sits.
- **Compaction is not a saving, it is deferred billing.** A chat that needed compaction was
  already carrying more context than the task needed, and the detail it loses forces
  exactly the re-reads a complete brief exists to avoid.

These are not two independent policies: a complete brief is what makes "start a new chat by
default" cheap, and reuse is only worth it when a task's remaining requests are too few for
the floor to matter — one without the other does not hold.
`agent-plugin/skills/vibing-orchestrate/SKILL.md` → "Reuse a worker chat or start a new
one?" carries the operating rule; this section is the reasoning and the measurement behind it.

## What the floor is made of, and profiles

The floor is re-read on **every request** of a worker, not paid once, so it is the multiplier the
"new chat by default" rule above leaves on the table. `tests/perf/system_prompt_floor.lua` breaks
it down by changing one flag at a time against the argv vibing.nvim actually builds. Measured on
claude 2.1.295, haiku, in this repository, with the vibing-nvim MCP server connected and
`CLAUDE_CODE_REMOTE` unset (as on a local machine):

| Variant                                           | Floor (tokens) | Delta   | Tools |
| ------------------------------------------------- | -------------- | ------- | ----- |
| vibing chat, as sent                              | 66,974         | —       | 80    |
| without the two editor-watching lines             | 66,654         | −320    | 80    |
| no `--append-system-prompt` at all                | 66,192         | −782    | 80    |
| no `--plugin-dir` (vibing skills, MCP)            | 63,555         | −3,419  | 31    |
| `--setting-sources ""` (CLAUDE.md, rules, skills) | 36,895         | −30,079 | 80    |
| `--strict-mcp-config`, no servers                 | 65,274         | −1,700  | 31    |
| `--tools` six built-ins, no ToolSearch            | 50,914         | −16,060 | 55    |
| `--tools` six built-ins + Skill                   | 60,657         | −6,317  | 56    |
| `--tools` six built-ins + Agent                   | 53,636         | −13,338 | 56    |
| `--tools` six built-ins + ToolSearch              | 36,898         | −30,076 | 56    |
| **six + ToolSearch, no editor lines, user,local** | **11,266**     | −55,708 | 56    |
| bare `claude -p`, no vibing flags                 | 61,207         | −5,767  | 29    |

And the first request of a **subagent**, launched from a bare `claude -p` (61k):

| Subagent                                         | First request |
| ------------------------------------------------ | ------------- |
| `general-purpose`                                | 50,343        |
| custom, `tools: [Read, Edit, Bash]` (`--agents`) | 29,392        |
| `Explore`                                        | 13,024        |

What the numbers say:

- **vibing.nvim's own additions are small** — 782 tokens of instructions, ~1.7k for 49 deferred MCP
  tools. Trimming them cannot be the lever: the two editor-watching lines (−320) were what an
  earlier built-in `worker` profile dropped, and that profile was removed for saving nothing. A
  profile narrows the tools and the setting sources instead; the instruction block is always sent.
- **The two large parts are the built-in tool set and the project's own settings, ~30k each.**
  The tool part is mostly not the six tools an implementer uses: the Skill tool's description
  carries every skill (+9.7k on top of the six) and the other ~20 built-ins the rest. The settings
  part is CLAUDE.md, `.claude/rules/` and the project's skills.
- **`ToolSearch` must stay in a narrowed tool list.** Without it the CLI has nowhere to defer MCP
  tools to and loads every schema (50.9k vs 36.9k, the same six tools). `--tools` narrows built-ins
  only: `nvim_chat_send_message` stays reachable either way, so a narrowed worker can still report.
- **A subagent is not free either.** `general-purpose` is ~50k, close to a chat; it is `Explore`
  (read-only) that is cheap. A narrowed chat (11k) is cheaper than a `general-purpose` subagent and
  can run on another CLI — which is what profiles are for.
- **Dropping the project settings is a correctness trade.** Those files are the invariants a worker
  would otherwise break, and a worker that has to rediscover one pays for it in re-reads (chat 882
  above). `context_files` exists so a profile can carry the few that apply to its kind of work.

What the built-in profiles come to, read off the table (the rows were measured before the
profiles existed, with the flags each one now sends):

| Profile    | Floor (tokens)                                                                |
| ---------- | ----------------------------------------------------------------------------- |
| `default`  | 66,974 measured ("as sent")                                                   |
| `focused`  | 36,898 measured ("six + ToolSearch", the same `--tools` list)                 |
| `reviewer` | ~36k **estimated**: four of the same tools, Edit and Write not measured apart |

The 11,266 row is the `implementer` example in `handbook/configuration.md` (`focused`'s tools,
`user,local`), measured without the two editor lines; with them it is ~11.6k **estimated**.
`tests/perf/system_prompt_floor.lua` now has `profile: focused` / `profile: reviewer` rows and a
`focused`-based lean row, not yet re-run.

Two caveats bound the table: rows where the model made more than one request report a sum, not a
floor (the script prints `turns`; the `--strict-mcp-config` row needed three attempts), and a
plugin MCP server that is still connecting when a one-request run ends contributes nothing.

### What a switch reaches: the system prompt is recorded

`claude -p` records the system prompt on a conversation's **first** request and replays it on
every resume (`--system-prompt-snapshot`, default `on`). Measured: a session started with
`--append-system-prompt "codename ALPHA"` and resumed with `"codename BETA"` still answered ALPHA;
a resume with `--system-prompt-snapshot off` saw the new text, and the next default resume went
back to ALPHA — the record is not replaced. So for a profile switch:

- `context_files` (inside `--append-system-prompt`) stay as the chat started.
- `tools` and `setting_sources` are re-read per launch: a resume with the full tool set rose from
  31.6k to 61.2k, and a CLAUDE.md fact unknown under `--setting-sources ""` was answered correctly
  after a resume with `project`. Narrowing again did **not** shrink it (61.6k): what a request
  loaded stays in the conversation's history.

That is why `/profile default` on a narrowed chat is the direction that works, and why a profile is
chosen at creation rather than toggled to save tokens on a running chat.

The same recording broke two older assumptions. An `orchestrated_by` entry added **after** a chat's
first message — a chat later messaged by a second orchestrator — never reached its report line;
every delivered `## Request` now ends with where and how to report
(`delivery_message.reply_instructions`), since the per-turn body is the one thing the recording
does not freeze. `.vibing/system-prompt.md` is still not read "on every request" as far as the
model is concerned: an edit reaches new chats only, and that is left for a fix of its own.

## Task assignment (`orchestrated`'s `task`, #696)

`nvim_chat_create` and `nvim_chat_send_message` both take an optional `task`: one free-text line
naming what the orchestrator is asking that chat to do (`"PR #688 — review fixes, merge,
cleanup"`). It exists because #692's postmortem lost exactly this — a 5-chat orchestration run
tracked "which worker does what" only in the orchestrator's own context, and after a restart or a
context compaction there was no way to rebuild the bufnr ↔ PR/issue ↔ assignment table.

**It is written on the orchestrator's own `orchestrated` entry, never on the driven chat's own
frontmatter.** An `orchestrated` list item is a bare `<path>` scalar, or a `{path, task}` map
(`application/chat/orchestrated_entry.lua`'s `encode`/`decode`/`find`/`paths`); `orchestrated_by`
never carries a task, since the assignment belongs to whoever gave it, not whoever received it.
`nvim_chat_list` (`rpc/handlers/chat.lua`'s `list_chats`) expands every open chat's `orchestrated`
list and projects each decoded task onto the matching bufnr's row — so an orchestrator reconstructs
every worker's assignment from **its own frontmatter alone**, no per-worker file to open and no
transcript to re-read.

```yaml
orchestrated:
  - .vibing/chat/worker-docs.md
  - path: .vibing/chat/worker-auth.md
    task: review fixes, then merge
```

A task is quoted on write only when a plain scalar would change its meaning — a leading `-`, a
colon-space or a space-`#` inside it, or text that would read back as a boolean or a number.
`PR #688 -- review` comes out as `task: "PR #688 -- review"`, because a `#` after a space opens a
comment in plain YAML.

**The projection matches on a canonicalized path, and it has to.** Decoding the entry correctly is
only half of it — the two sides of the match are spelled by different code: an `orchestrated` entry
is written from `nvim_buf_get_name`, where Vim has already followed any symlink, while the row it
must land on is keyed by the path `create_chat` assembled. Reach the chat directory through a link
and one file has two spellings, the string match misses, and the only symptom is a `task` that is
silently absent, which reads as "never assigned" rather than as a failure. `project_tasks` and both
of its callers therefore go through one `canonical_path` (`resolve` ∘ `:p`, the same normalization
`turn_state.lua` uses to key a chat), and a spec pointing `save_dir` at a symlink pins it — a
developer on macOS hits it through `$TMPDIR` (`/var` → `/private/var`) while Linux CI stays green,
so the platform that shows the bug is not the one that gates it.

One design was rejected on the way here:

- **A `task` field on the driven chat's own frontmatter** (the first shape this feature shipped
  with). Once the orchestrator's `orchestrated` list became the thing a caller actually reads back
  (to answer "what is each of my workers doing"), a copy on the worker's own file was a second
  source of truth for the same fact with no reader that needed it — the worker already depends on
  `orchestrated_by` to know who to report to, so depending on it to recall its own assignment is no
  new cost. Removed once `orchestrated` could carry the task itself.

**It was not always a map (#712 → #717).** The first shipped encoding was `<path>|<task>` — one
opaque scalar — because `infrastructure/storage/frontmatter.lua`'s hand-rolled parser read a list
item only as `^%s+%-%s*(.*)$` and there was a second, independent line-editing parser in
`presentation/chat/modules/frontmatter_handler.lua` that had to agree with it. #717 replaced both
with `core/utils/yaml.lua`, so the entry is now what a real YAML document would look like.
`decode` still splits a `|` it finds in a scalar, so chats written before #717 keep working; the
entry is rewritten into map form the next time it is touched (a rename, or a new `task`).
**`encode` never writes the pipe form again.**

**The `gf` property survived the change.** #712 chose `|` partly because Vim's default `'isfname'`
excludes it while including `-` and `#`, so `gf` from anywhere in an `orchestrated` path stopped at
the pipe instead of reading into the task text. With the task on its own line, the path line
contains nothing but the path, so the structure gives that for free.

**The assignment is mutable: "the latest instruction wins."** Both call sites go through
`OrchestrationLink.link(from_bufnr, to_bufnr, task)`. If the link already exists and `task` is
given and differs from what is currently recorded, `link` removes the old entry and adds
the new one; a call with no `task` (the ordinary case — a status check, an approval, "go ahead")
leaves the existing assignment untouched, so a plain follow-up can never blank out a good one-line
summary. `nvim_chat_send_message`'s queued path (`message_queue.lua`'s `write_links`) applies the
same rule across everything queued for one sender before the single deferred `link_or_warn` call:
the **last** queued `task` for that sender wins, not the first.

`task` without `from_bufnr` has nowhere to be recorded — there is no `orchestrated` entry to write
it into — so the RPC handler warns and drops it rather than silently discarding it.

`view.render` now returns its `ChatBuffer` and replaces the `window` table before applying a
one-off `position`. It used to assign straight into `chat_buf.config.window.position`, and
`ChatBuffer` holds a reference to the live `config.chat` table — so a single `back` render changed
the user's default position for the rest of the session, right down to `Config.defaults`, which
survives a later `setup()`. Harmless enough at one `:VibingChat back` a day; not harmless when an
orchestrator opens three workers that way. Note that `vim.tbl_deep_extend("force", {}, cfg)` does
**not** fix it: with an empty base nothing collides, so every nested table is assigned by
reference and `config.window` stays the same table.

**Completion detection is a status field, not a text heuristic.** `nvim_get_buffer` passes
`include_chat_status` to `buf_get_lines`, which attaches `presentation/chat/modules/chat_status`'s
verdict: `"waiting_approval"` when a hook of this chat is actually blocked, then `"responding"`
when `ChatBuffer:is_responding()`, then one of `"waiting_approval"` / `"asked_question"` /
`"error"` when the last turn stopped for a reason worth naming, `"idle"` otherwise, and nothing at
all for a buffer that is not a chat. Reading the transcript's shape instead would call a turn that
died on an error, or one part-way through silent tool calls, complete.

**The approval check comes first, and from the registry rather than from `_stop_reason`** (#778).
Once an approval can be answered without killing the CLI, a chat waiting on one has a turn that is
still open — `is_responding()` stays true — so asking that first would report `responding` for up
to `permissions.approval_wait_sec`, and an orchestrator would read it as healthy progress. The
source has to be `pending_approvals.list_for_chat` and not `_stop_reason` for the opposite reason:
`_stop_reason` keeps the previous turn's value until the next send, so reading it first would
report a genuinely running turn as waiting. The registry empties the moment an answer lands, so it
is the only one of the two that is never stale in either direction.

`is_responding()` needs two signals, and the second one is **not** `_current_turn_id`'s
existence. `_is_sending` covers `<CR>` until the adapter spawns the CLI; after that the turn id
is what marks the run — but `send_message.lua` deliberately never clears it on completion, so the
next `send_message()` can kill a process that outlived its own `result` event. (That is also why
`ChatBuffer` keeps `_current_process_id` next to it: the reaping cancel happens after the turn has
ended, when the registry can no longer resolve the turn back to a process.) Read as a boolean
that field therefore reports every chat as `responding` forever after its first turn, which is the
one answer an orchestrator's polling loop can never recover from. So the second signal is
`TurnRegistry.get(turn_id)`: all four adapters `open` a turn when the stream starts and
`close` it in `wrapped_on_done`, which makes the registry the only place that knows a run is
over without also being the place that has to remember how to kill it.

One window stays uncovered: `_handle_response` clears `_is_sending` before the `vim.schedule` that
appends the next `## User`, so a poll landing in that tick reads `idle` while the buffer is still
growing. The reply itself is already complete by then — what is pending is the diff footer. The old
boolean check did cover this window, but only as a side effect of being true forever.

The flag is opt-in rather than a new return shape because the MCP server installs at Claude
Code's _user_ scope and updates independently of the plugin: without a parameter to key on, a
newer Neovim answering an older server would hand it an object where it calls `.join()`. Both
directions of that skew are covered — the Lua side returns the bare array unless asked, and the
Node side accepts either shape.

`idle` means "no request in flight", not "succeeded". The three named stops carve out the cases
that used to hide inside it — a turn that ended on an error, one holding a tool-approval prompt,
one that asked a question — but what is left is still only "nothing is running": a worker that
finished half its brief and stopped is `idle` too. Whether the _task_ is done is something only the
worker's own report can say, which is why the notification below never claims it.

The reason lives on `ChatBuffer._stop_reason`, and **each of its three writers sets it at the moment
the fact becomes true** rather than a single pass reconstructing it at the end:
`insert_choices` writes `asked_question`, `insert_approval_request` writes `waiting_approval`, and
`mark_turn_error` — a callback `_handle_response` fires on its two failure paths — writes `error`.
Last write wins, which is right because each of those events is itself where the turn stops.

Deriving it at the end instead is the version that looks tidier and is worse: `add_user_section()`
clears `_pending_choices`, so the derivation would have to be ordered ahead of that call, and an
ordering rule that only a comment enforces is one a later edit silently breaks. `send_message()`
clears the field, which is the one piece of bookkeeping left: a turn that dies before its next send
must not leave its reason describing the following turn.

`mark_turn_error` skips two kinds of turn, and both exclusions are load-bearing rather than tidy:
what `chat_status` calls `error` is what branch 2's exception wakes the parent for, so anything
that is really still _waiting_ must stay out of it.

- **`_cancelled`** — a question and an approval prompt both stop the turn _by cancelling it_, and
  the reason was already written by `insert_choices` / `insert_approval_request`.
- **`_rate_limit_info`** — the limit branch above has already parked the turn as a scheduled send
  or an auto-resume, so it will restart on its own. `response.error` still holds the limit text
  (`RateLimit.merge` reads it as one of its inputs and does not clear it), so without this guard
  _every_ parked turn reports `error` and an orchestrator reads a healthy worker as failed.

A parked turn is therefore `idle`, which is the pre-#640 behaviour: distinguishing "waiting on a
reset" would be a fourth stop reason, and that was deliberately left out of this change.

**A parked stop does not consume the subscription.** With no stop reason, branch 3 used to read the
limit stop as the chat finishing and use the edge up, so when the resumed turn really did finish
there was nobody left to tell — the orchestrator lost the worker for good. The limit branch of
`send_message.lua` marks the chat (`ChatBuffer:mark_parked_on_limit`) when it actually armed a
restart — a scheduled re-send, or `auto_resume.on_rate_limited` returning true — and the next
send clears it. `is_parked_on_limit` reads that mark and holds the stop as branch 2 does, with the
same exception for a stop the chat cannot leave on its own. It is marked at the event rather than
inferred from `pending-resume.json` afterwards: a `waiting` entry also exists for a request the
user scheduled by hand, which says nothing about this turn.

**The resumed turn keeps the request's provenance.** A continuation written as a bare `## User`
names no sender, and the orchestrator line tells a worker that such a turn was typed by the user,
which releases it from reporting. `delivery_message.resumption` therefore writes the continuation
of an interrupted `## Request` under the same header, names the requester in the body and repeats
the report instructions — on both routes, `_reschedule_rejected_message` and `auto_resume`'s
`fire`. A body re-sent because the limit rejected it at the door keeps its original header too;
that body already names its sender.

A status the MCP server has no wording for is **named rather than dropped**. `CHAT_STATUS_TEXT` is
a lookup table, and rendering nothing for `error` or `waiting_approval` would read as a healthy
chat — the same silent-ignore failure `plugin_dirs`' manifest check exists to prevent — so a miss
falls back to a line carrying the raw status. That matters because the server is versioned
separately from the Lua side and can be handed a value added after it shipped.

**The relationship is recorded in frontmatter, not in the transcript.** `orchestrated` on the
orchestrator, `orchestrated_by` on the worker, both git-root-relative path lists written by
`application/chat/orchestration_link.lua` when `nvim_chat_create` or `nvim_chat_send_message` is
given an optional `from_bufnr`. `infrastructure/link/orchestration_chat_scanner.lua` keeps them in
step through `:VibingSetFileTitle`, alongside `ForkedChatScanner`.

Before this, the only record was prose the skill told the orchestrator to write into its own
reply, and it decayed two ways: **bufnrs are per-session** (a restart makes the number point at
some unrelated buffer) and **file paths get renamed out from under it** by `:VibingSetFileTitle`.
Frontmatter plus a rename scanner is how `forked_from` already solves exactly this, so the shape
is borrowed rather than invented.

Four details are load-bearing:

- **`from_bufnr` is optional, in both directions of version skew.** The wire format carries no
  protocol version, so an older Neovim ignores the extra key and an older MCP server never sends
  it. Requiring it would turn a forgotten argument into a refused send — a worse failure than a
  missing link, and one that would break every existing caller at once. Present-but-wrong is the
  opposite case and errors the call (`bufnr.resolve_from_bufnr`, #661): a number that names no
  chat buffer — typically one remembered from before a Neovim restart — used to drop the link
  _and_ the completion subscription in silence while the caller was told the call succeeded, and
  the MCP caller is the one party that can correct it. The check runs before any side effect, so
  a refused `nvim_chat_create` leaves no orphaned worker chat behind.
- **The link is written before the message is sent.** `update_frontmatter_list` edits the buffer
  directly, so writing after the worker's reply starts would race its streaming.
- **`update_frontmatter_list` writes to the buffer, not to disk**, and the rename scanner reads
  disk. So `orchestration_link` saves both files itself. The sender is the one that needs it:
  `:VibingChat` holds the first write until the first response, so an orchestrator that dispatches
  on its opening turn has no file for a scanner to find.
- **One scanner reads both keys.** Splitting it per direction would double the full-file reads and
  the `git rev-parse` calls over the same directory, and a rename has to update whichever side
  names the old path anyway.

Copying `ForkedChatScanner` wholesale is the trap here. `forked_from` is a scalar, so its
`update_link` hands the whole key to `Frontmatter.update`; doing that to a list drops every other
element. `OrchestrationChatScanner` replaces the matching element and dedupes afterwards, since a
rename can collide with an entry the list already had. Two parser behaviours bite the same way: an
empty list parses to a **truthy** `{}`, and a hand-written `orchestrated: path.md` parses to a
**string** rather than a list.

**A send whose reverse is already recorded writes no link**, and that is what keeps the record a
tree rather than a set of pairs. A push report (#643) is a `nvim_chat_send_message` in the opposite
direction from the dispatch, so writing it as a new relationship put each worker into its
orchestrator's `orchestrated_by` — and `cli_command_builder` builds the worker prompt out of that
key, so the orchestrator was then told to report to its own worker. Reproduced across three chats
before fixing. The mechanism still cannot tell a report from a request at send time, which is the
constraint `completion_notifier` documents; what it can read is whether the recipient is already
this chat's orchestrator, and that answers the direction question on its own. One side recording it
is enough, since `link` tolerates a half-written pair. The cost is that a genuine A⇄B mutual
orchestration cannot be recorded — a cycle, and not a shape worth supporting.

A one-sided write warns rather than failing the send: the link is a record, and rename sync still
works from whichever side did get written. Fork and subagent chats do **not** inherit these fields
— `inherited_frontmatter.from_source` is an explicit whitelist, and a fork claiming its parent's
relationships would be claiming work it was never given.

**Completion is pushed, not polled** — `automation.orchestration.notifications.enabled`, default `false` because
it spends tokens unattended. The whole mechanism is that **the send is the subscription**: when
`nvim_chat_create` / `nvim_chat_send_message` receive `from_bufnr`, `completion_notifier.subscribe`
records an A←B edge, and when B's turn ends A is given a new turn saying "B stopped, go read it".
A worker asking its orchestrator a question is the same path in reverse — it just calls
`nvim_chat_send_message` itself.

There is no waiting anywhere, and there cannot be: the CLI process dies when its turn ends, so the
only way to deliver anything to a chat is to _start a new turn on it_.

**What that flag gates is narrower than it reads.** It governs the
watchdog — the notice vibing.nvim volunteers about a chat that stopped normally. It does **not**
gate a stop the chat cannot leave on its own: `asked_question`, `waiting_approval` and `error` are
delivered to every subscriber whatever the setting is. Three facts make that the only coherent
line. Each of those three ends the turn by killing it or failing it, so the chat has no
opportunity to call `nvim_chat_send_message` — the report convention, which is ungated, cannot
cover them by construction. None of them clears without someone outside acting. And a worker's
buffer is a windowless `back` chat nobody is looking at. Put together, gating them behind an
opt-in meant that on the default configuration a worker hitting its first tool-approval prompt
stopped the whole tree in silence, which is the failure this module exists to remove.

So `subscribe` no longer refuses while the flag is off — the edge is the _precondition_ for a
delivery, not the delivery — and `process_done` reads the flag only after establishing that the
stop carries no reason. The edge is still consumed on a real stop either way, so switching the
flag on does not fire a backlog of old subscriptions. `max_round_trips` and `max_wakes` bound both
kinds of delivery, since a runaway is a runaway.

The same correction applies to the worker's system-prompt orchestrator line, which
`send_message.lua` also used to skip while the flag was off, on the reasoning that "there is no
route to wake the orchestrator anyway". That reasoning was wrong in the same way: a worker's
report is an ordinary `nvim_chat_send_message`, and both the direct send and `queue_if_busy` have
always been ungated. The default configuration was therefore running workers that had never been
told who to report to — disabling the _primary_ path in order to disable the watchdog.

`enqueue_notification` carries the reason through to the delivered text, so the notice reads
`- .vibing/chat/w.md (chat buffer 12) — status: waiting_approval` and says which of the three it
is. A repeat notice about the same chat still coalesces into one line, but the **newer** reason
wins: what the reader needs is that chat's current state, not the first thing it was.

The completion event fires from the `callbacks.add_user_section` wrapper in `buffer.lua`, and
every word of that placement is load-bearing:

- **The four completion paths in `_handle_response`** (session corruption, mote `finalize`,
  no-file-change, git patch `finalize` — two of them inside `vim.schedule`) all converge on that
  one callback. Nothing else does.
- **Not `ChatBuffer:add_user_section()` itself**, which the slash-command path also calls — that
  would report a completion for a turn the model never ran.
- **Not next to `clear_sending()`**, which under `diff.tool = "mote"` runs before `finalize()`
  writes `### Modified Files`. A reader woken there would see an unfinished transcript, the same
  window `chat_status` documents.
- **After the turn id mismatch guard**, so a cancelled turn completing late fires nothing.

It goes out as a `User VibingResponseDone` autocmd rather than a direct call so a user's own config
can hook it too — before this there was no `nvim_exec_autocmds` anywhere in `lua/`.

**Delivery refuses a busy buffer, and that is the sharpest edge in the feature.**
`ChatBuffer:send_message()` cancels the in-flight request before starting a new one, so delivering
into a responding chat would kill the turn it is in the middle of; and its `_is_sending` guard
returns _silently_, so `ProgrammaticSender` used to report success for a message it never sent —
leaving an orphan `## User` section that became the body of the user's next `<CR>`. A dispatched
chat normally keeps working after dispatching, so the shorter the worker's task the more likely
this window is. So `ProgrammaticSender` now refuses before appending (rather than appending and
rolling back), and `application/chat/message_queue.lua` queues instead, flushing on the
recipient's own completion event. Queued items coalesce into one message: three workers finishing
while the orchestrator is busy is one turn, not three.

**That queue carries bodies as well as notices**, which is what `nvim_chat_send_message`'s
`queue_if_busy` is (#642). Both kinds need the same wait — the only way to deliver anything is to
start a turn, and a turn can only be started on a chat that is not responding — so they share one
queue and one flush, and a turn woken by it can carry both. An item with a `body` is a relayed
message and one without is a completion notice — there is no separate kind flag, because a
derivable one goes stale. `application/chat/delivery_message.lua` renders the coalesced turn and
keeps the notice-only case byte-identical to what it was, since that is still the common shape;
splitting it out keeps prompt wording out of the queue's state machine.

Four things about it are not incidental:

- **`queue_if_busy` is not gated on `automation.orchestration.notifications.enabled`, and the drain is not either.**
  That flag decides whether vibing.nvim volunteers a watchdog wake-up; a queued message is a
  delivery the caller explicitly asked for. Gating it would mean a worker's report vanishing in
  silence on the default config. So `on_response_done` drains first and unconditionally, and the
  `edges` half below it reads the flag only for a chat that stopped with no reason attached
  (see the flag's own note above).
- **It is off by default on the tool, in both directions of version skew.** An older Neovim
  ignores the key and refuses a busy chat exactly as before, which is what a caller that did not
  ask to queue already expects; an older MCP server never sends it. It also only covers
  `"responding"` — an invalid buffer or an empty message is not something waiting fixes, so those
  still error. That is why `ProgrammaticSender` grew a `is_responding` predicate rather than the
  caller matching on the error _text_ `validate` raises, which would stop working the day the
  wording changed, silently.
- **The orchestration link is written just before delivery, not when the message is queued.**
  `update_frontmatter_list` edits the recipient's buffer, and the precondition for queueing is
  that the recipient is streaming — so the usual "link before the send" ordering has to be kept by
  moving both, not by writing early. Flush only ever delivers into an idle chat, which makes that
  the one safe moment. A message whose recipient is deleted before delivery therefore leaves no
  record of an exchange that never happened.
- **The queue is capped per buffer (20) and a message past the cap is refused, not dropped.** A
  notice can be deduplicated by the bufnr it is about; a body cannot, so a worker in a retry loop
  would otherwise pile up without bound. The refusal is returned to the sender as an error, which
  is the whole point — a report that disappears quietly is the failure this mechanism exists to
  remove. The one case that cannot be reported back is a _notification_ arriving at a full queue,
  since its edge is already consumed by then; that one warns. `forget` follows the same rule when
  a chat is deleted: a notice _about_ that chat has lost its subject and goes, but a queued body
  whose **sender** was the deleted chat is still deliverable, so it loses only the sender's name
  and arrives anonymously.

**The queue is written to disk on every change, because "wait and it resolves" outlived the
process** (#697). `queue_if_busy` promises the sender that a message refused for being untimely is
still going to arrive; the recipient it is waiting on is very often parked on a usage limit, which
is a wait measured in hours and the exact window `pending_resume.lua` was built for — so a Neovim
restart across it took the whole in-memory `pending` table with it, and the report the sender was
told was safe was gone with nothing on disk to show it had existed. The live queue is still the
in-memory table; `infrastructure/storage/message_queue_store.lua` is a mirror written by `persist()`
after every mutation and read back by `M.restore()`, deferred with `vim.schedule` out of `setup()`
in `init.lua` next to `auto_resume.restore()`, for the same reason and off the startup path.

Three consequences of it being a mirror rather than the primary copy:

- **The store is keyed by chat _file path_, not bufnr**, since a bufnr is only meaningful inside the
  process that issued it. `restore` resolves each path back to a buffer the way `auto_resume` does
  (load it, attach it if it is not a tracked chat buffer yet), and delivery is attempted immediately
  via `flush`. An entry whose **destination file no longer exists** is deleted from the store; one
  that merely fails to resolve this time is left alone, so a transient failure retries on the next
  start rather than discarding the message.
- **A destination with no file name is not persisted at all** and does not warn. A chat created by
  `:VibingChat` and not yet saved has no path to reopen after a restart, and that state is ordinary
  rather than exceptional — but such a chat is also reachable right now, so the in-memory queue is
  the only copy that was ever going to matter for it.
- **A corrupt or unreadable `message-queue.json` yields an empty table**, saying so once per read
  and never raising. Failing
  toward "nothing restored" is the safe direction while the in-memory copy is authoritative; failing
  loudly at startup would break every chat in the session over a file that only matters after a
  crash. `save` writes an explicit `{}` for an empty store, because `vim.json.encode` renders an
  empty Lua table as `[]` and that decodes back as a list, breaking every keyed lookup afterwards.

**A message the sender delivered itself silences the watchdog for one stop.** A send is one event
with two opposite consequences, so `completion_notifier.on_sent(from, to)` performs both rather
than leaving the pairing to each caller: it records `edges[to][from]` (the send _is_ the
subscription), and marks `edges[from][to]` as already-reported, dropping any notice about `from`
already sitting in `to`'s queue. "B stopped, go and read it" is the same errand as B's own report,
and A does not need waking twice for it. The reversed indices are the reason it is one function:
written out at a call site, `subscribe(a, b)` next to a suppression of `edges[a][b]` reads like a
typo.

**Only the dispatch half of that is conditional: an edge never points up the tree.** The notice's
own wording — "the chats you sent a message to have stopped without reporting back … do not treat
its task as done" — is a statement about the tree going _down_. An orchestrator stopping is the
tree's terminal state, not a failure a worker has to go and read. And the cost of getting it wrong
is not an inapt sentence: a wake is a whole CLI turn, which is why `wakes` is budgeted at all. So
`subscribe` takes the send's direction and **refuses a `Report` outright**. The suppression mark
and `drop_notification` stay unconditional: not subscribing upward and not reporting your own stop
twice are separate obligations.

**The refusal lives in `subscribe`, not in `on_sent`, because `subscribe` is the only function
that writes `edges`.** `rpc/handlers/chat.lua`'s direct call is then covered by the same guarantee
rather than by the accident that a chat created one line earlier cannot have a reverse link yet.

**The direction is passed in, never re-derived.** `orchestration_link.direction` costs a blocking
`git rev-parse` plus a frontmatter parse, and both callers already hold the answer when they call:
`delivery_message.deliver` returns the `kind` its heading was chosen from, and `approval_delegate`
has it as `section.kind`. Threading it is not only cheaper — it is what makes "what renders as
`## Report` is exactly what does not subscribe" true by construction instead of by two independent
evaluations agreeing across an intervening `link_or_warn`. The one site with nothing to pass is
`queue_for_later`, which deliberately defers the link write, so it asks once.

The symptom without any of this is not the fan-out case, where the worker's edge is masked by
`is_waiting_on_others`'s "exclude my own subscribers" clause. It is the case where the
orchestrator's subscription has already been spent: a user types into a worker directly, the
worker reports up, and from then on **every** turn the orchestrator finishes wakes that worker
with a watchdog notice about its own parent. Edges are one-shot, so `edges[worker][orchestrator]`
is gone by then and the exclusion does not fire.

**That exclusion clause stays, and is now the backstop for this guard's own failure mode.** A send
whose direction cannot be determined — no recorded link, or a buffer with no file name, which is
the window an unsaved `:VibingChat` orchestrator sits in — still subscribes, so an upward edge can
still be created. The clause is what keeps that from becoming a mutual wait in which neither chat
ever reports, and a permanent hang is worse than the spurious wake fixed here.

The price is one wake-up: a worker that asks its orchestrator a question through
`nvim_chat_send_message` no longer hears about an orchestrator that stops without answering. The
question itself still arrives — delivery is `message_queue`'s job and never went through this
edge — so what is lost is a notice about silence, not the channel.

**It is a mark and not a deletion, and that distinction is the whole of #638 again.** Nothing at
send time can tell a final report from a progress note — and in a tree the middle node's first
message is _always_ a progress note, because it stops once to wait for its own worker and only
writes the real answer after that worker reports. Deleting the edge there would lose the
orchestrator's subscription permanently, defeating the hold this PR's base branch added. So the
mark suppresses exactly one stop: `on_response_done` clears it when the drain restarts the chat
(the report was not final after all), and otherwise consumes the subscription silently, since the
one-shot edge was spent on a delivery the subscriber already received. That consumption happens
**before** the `enabled` gate, not after — a mark is a one-stop temporary, so a completion the
gate declines to act on still has to spend it, or a spell of the feature being off leaves a stale
mark that silences the first genuine edge after it is turned back on.

**Queued messages do not spend hop budget.** A direct send to an idle chat has never counted
against `max_hops` — it just starts a turn — and `queue_if_busy` is that same send arriving late.
Only notices carry a `depth`, and the queue treats it as an opaque number it hands back on delivery
so the notifier can raise its counter; the queue itself never interprets it. Bounding A⇄B
ping-pong through direct sends is #644's pair-wise counter, not this.

**A chat drains its own queue before it notifies anyone, and a turn that drained is not reported as
a completion at all.** `on_response_done` tries `flush(bufnr)` first and returns leaving
`edges[bufnr]` intact when it delivered, because a delivery _is_ a restart — so the turn that just
ended was an intermediate one, and the real answer is still being written.

The order used to be the reverse, on the reasoning that draining first would let a subscriber be
told "B stopped" about a B that had already started again. It does not prevent that. The order
fixes only who is _sent to_ first within one tick, and a subscriber is a separate CLI process that
reads seconds later — by which time the synchronous drain has long since restarted B. The edge is
one-shot, so B's actual report, the turn after the restart, then had nothing left to notify
through. In a tree of chats where a middle node waits on a leaf this happens every time rather than
sometimes: "B's queue is non-empty" _means_ "B is about to restart" (#638).

A drain the recipient **refuses** — it is responding, or the user has a draft in it — restarts
nothing, so subscribers are notified exactly as before.

**The mirror ordering is covered by a second branch, which is #640.** When the leaf finishes
_after_ the middle chat's dispatch turn rather than before — the commoner case, since dispatching
takes seconds and the leaf takes minutes — that turn's queue is empty, so the drain above catches
nothing. #646 reported that same ordering separately, before #640's branch shipped; what it asked
for is exactly this branch, so the only thing it left to do was pin it on the path an orchestrator
actually takes. The spec that held it went through `subscribe` directly, which is what
`nvim_chat_create` calls — the dispatch case is `nvim_chat_send_message` → `on_sent`, which also
lays down the suppression mark, so branch 2 and that mark have to survive the wait together.
`completion_notifier_spec.lua`'s `(#646)` case walks both hops through `on_sent` and asserts both
endings: B reports for itself and the watchdog stays quiet, or B stops silently and the held edge
fires. The signal that does catch it was already in the table: `edges[c][b]` exists from B's send
until C completes and means "B is waiting on a chat that has not finished". So `on_response_done`
now reads as three branches, tried in order:

1. **The queue drained** — B restarts in this tick, so nothing is delivered and `edges[b]` is kept.
2. **B is waiting on chats it messaged** — the turn that just ended was B parking on a barrier, so
   the parent's notification is held and `edges[b]` is kept.
3. **Neither** — B has really stopped, so subscribers are notified and the edges consumed. This is
   the watchdog.

Branch 2 has one exception, and it is what stops the barrier becoming a trap: a chat that stopped
to **ask a question, wait on a tool approval, or fail** fires to its parent anyway. Nobody is
looking at a worker's buffer, so holding those would leave the whole tree waiting on an answer no
one can give.

The predicate reads `ChatBuffer:get_stop_reason()` directly and asks only whether it is non-nil —
**not** `chat_status`. Going through that vocabulary would mean encoding "must not match
`responding` or `idle`" here, so a stop reason added later would be classified as "needs no
attention" by omission, in silence. Testing the primitive puts a new reason on the firing side by
default, which is the safe direction. `chat_status` stays what it is: the presentation join of
`is_responding()` and the reason, for the MCP field.

**Branch 2 excludes edges pointing back at its own subscribers, and that exclusion is what keeps
it from deadlocking.** `on_sent` makes every send a subscription in both senses — B reporting to A
subscribes B to A's completion — so counting edges naively, a worker that reports to its
orchestrator is "waiting on" that orchestrator. Holding B's completion for A while A waits for B's
completion is a standoff neither side leaves. Nothing in the table says which send was a report
and which was a request, but the direction that _is_ readable is "this chat is waiting on my
completion", and someone waiting on you is not someone to hold your stop from.

What remains, after that exclusion, is the shape branch 2 is actually for: B is waiting on a chat
that is not waiting on B — a leaf it dispatched to.

Two limits are worth writing down, because the rules read more general than they are.

- **The hold is gated on a turn actually starting, not on the send being accepted.**
  `send_message()` returns "treated as a request", which is also true for a message _parked_ behind
  a usage limit (`_try_schedule_instead_of_send`) and for one `SendMessage.execute` drops at its
  no-adapter or shared-session guards — both `clear_sending()` and return without a stream, so no
  `VibingResponseDone` is ever coming. `flush` therefore reports the recipient's `is_responding()`
  rather than the send's own result: a turn that never began cannot be the one a subscriber waits
  for, and notifying now is exactly what the old order did.
- **A held edge still has no exit but `BufDelete`, and branch 2 widens the window.** Every edge
  used to be consumed on the subscribed chat's next completion; one that waits on a follow-up turn
  is stranded silently if that turn dies before reaching the `add_user_section` wrapper. Branch 2
  extends that from "until B's next turn" to "until every chat B messaged has completed", so a
  leaf whose Neovim-side turn vanishes without firing `VibingResponseDone` leaves its parent
  waiting for good. A leaf that merely _fails_ is fine — the failure path still reaches the
  wrapper, which is exactly what the `error` exception is there to convert into a notification.
  What is left uncovered is the process dying under it, and the recovery for that is the same one
  #639 names for a Neovim restart: a human sends a message in the stalled chat, which re-creates
  the edges. Accepted for the reason the module holds no timers.
- **A chat created and never briefed is an edge that never resolves.** `nvim_chat_create`
  subscribes at creation rather than at the first send, deliberately — so a forgotten `from_bufnr`
  on the brief cannot silently cost the notification. Branch 2 now reads that same edge as "the
  creator is waiting on this chat", and a worker that is created and then never messaged runs no
  turn, so nothing ever consumes it. Its creator holds its own parent's notification indefinitely.
  Harmless at the top of a tree (the user is the parent), and the normal flow — create, brief,
  worker completes — clears it. Narrow enough to accept rather than key the barrier off a second
  "has been messaged" table.

None of that promises B's next turn is a report for A rather than a reply to the leaf either. Under
a one-shot edge, "when B next stops" is simply the best moment available.

Edges are **one-shot** — delivering consumes them, so a worker completing again without a fresh
send is silent, and A messaging B three times still notifies once.

**The chain is bounded per chat pair, not per chat.** A→B→A→B is a legitimate question-and-answer,
so this counts rather than detecting cycles: `max_round_trips` (default 8) is how many
notifications may be delivered between one pair of chats without a human `<CR>`, and `subscribe`
refuses once the pair is spent — with a warning, rather than declining in silence.

The pair is **undirected**. What is bounded is the A⇄B ping-pong, and a worker asking its
orchestrator a question arrives as `subscribe(B, A)` while the orchestrator's brief was
`subscribe(A, B)`. Two directional counters would give one conversation two budgets and put the
real ceiling at twice the configured one. The cost of that choice is that the unit is a
_delivery_, not a full exchange: an orchestrator waking on its worker's completion spends one,
but a worker's question and the orchestrator's answer spend two.

It used to be one counter per chat — `depth[bufnr]`, how many times that chat had been woken —
and in a tree that stopped the wrong thing (#644). An orchestrator is woken once per worker
completion, so five workers reporting in spent five of its eight hops before any ping-pong
happened at all: the limit fired on fan-in, which is the normal shape of the feature, and left
A⇄B free until that same shared budget happened to run out. Keyed by pair, fan-in costs each pair
one and only the ping-pong accumulates.

Moving to pairs also removed machinery, and the removal reaches across the module boundary. The
old counter had to be monotonic across a chain, so each edge carried the depth it was created at,
every queued item carried it onward as `Item.depth`, `MessageQueue.flush` returned the deepest of
them, and delivery raised the recipient to `max(current, deepest + 1)` — all of that to stop an
edge subscribed early and delivered late from lowering the count. A pair counter is incremented
from the delivery's own `(from, done)`, which _is_ the pair, so the queue stops carrying a number
it never interpreted. `flush` now reports **which** chats the delivered notifications were about
instead, and that list doubles as the "did anything go out" signal the wake budget needs — an
empty table for a turn that carried only queued bodies, `nil` for no delivery at all.

`max_wakes` (default 50) is the second bound: notifications delivered without a human `<CR>`,
counted across the whole editor. It exists for the shapes a pair counter is bad at, which are the
ones that spread deliveries over many pairs — an unbounded fan that never reaches the same chat
twice, and a long cycle (A→B→C→A advances three counters by one per lap). Which of the two limits
fires first depends on the shape and the configured values; at the defaults a 3-chat cycle is
still caught by `max_round_trips` first, at 24 deliveries, well under the budget.

It is deliberately **not** scoped to a connected component, and the reason is sharper than "more
work". The budget is checked in `subscribe`, and the escape it exists to catch — a fan reaching
chats never contacted before — has no `round_trips` entry at that moment, so component membership
is precisely unknowable for the case it guards. `edges` cannot supply it either: edges are
one-shot and consumed on delivery, so the live set is a transient slice rather than the chat
graph. The accepted cost is that two unrelated orchestrations share one budget — either can
exhaust it for the other, and a `<CR>` in either refills both.

Both reset on a manual `<CR>`, through `on_manual_send(bufnr)`. It is named for the event rather
than for the buffer, matching `on_response_done`, because it is not "clear this chat's state": it
is "a human acted", and what that implies is the module's to decide. So it drops every pair that
chat belongs to _and_ zeroes the tree-wide budget — a human typing anywhere breaks the "running
unattended" premise that budget guards, and keeping it would leave a chain the user is actively
steering unable to notify anyone until Neovim restarts.

The reset lives in the `<CR>` keymap callback rather than in `send_message()`, because delivery
itself goes through `send_message()` — resetting there would zero the counters on every hop and
disable the limits entirely.

**Both limits are checked only when the subscription is created, never again at delivery.** An
edge that was authorized while budget remained is still delivered after other edges have spent it,
so either limit can be exceeded by however many edges were live at that moment. Checking again in
`flush` was rejected: it would drop an already-authorized completion notice, and an orchestrator
silently never hearing that its worker finished is the exact failure this whole mechanism exists to
remove — worse than a one-off bounded overshoot, after which every further `subscribe` is refused
and the chain stops anyway.

A deleted buffer's pair counters go with it (`forget`), since Neovim reuses buffer numbers and a
stale entry would throttle an unrelated new chat on its first send. Emptied inner tables are
dropped along with the entry, in `round_trips`, `edges` and `reported` alike: `forget` runs from a
pattern-less `BufDelete` and short-circuits on `next()` over those three, so a table left holding
zero entries would disarm that fast path for the rest of the session and put a full scan back on
every ordinary buffer close.

The removed `max_hops` is not silently ignored: `config.lua` drops it and warns through
`notify.warn_once`, so the message appears once per Neovim session rather than once per `setup()`
— a config that calls `setup()` again does not repeat it. That is the same treatment
`diff.tool = "mote"` gets, and the three of them share the mechanism rather than each keeping a
flag. A limit that reads as configured while doing nothing is worse than one that was never set.

**The notification says "stopped", never "succeeded".** `idle` is also what a failed turn, a
pending tool approval, and a question the worker asked look like, so judging outcomes from the
event would repeat `chat_status`'s mistake. The message names each finished chat by path (with its
current bufnr in parentheses) and instructs A to read the transcript's tail — not the worker's
text, which would pull B's context into A for no reason.

**Reporting is the worker's job; the notification is a watchdog** (#643). A worker is told — by the
system-prompt line below, and again by the brief `vibing-orchestrate` has the orchestrator write —
to finish by calling `nvim_chat_send_message` on its orchestrator's path with `queue_if_busy: true`
and a summary that stands on its own — and stays brief: the conclusion, failures, and what needs
the orchestrator's action. The working detail is deliberately left in the worker's transcript,
which already exists for free — a report that replays it is paid for twice, once written and once
read, for context the orchestrator can fetch on the rare occasion it wants it. That is the path a
healthy fan-out takes, and it needs
nothing from `automation.orchestration.notifications`: `queue_if_busy` and the drain are ungated, so a report is
delivered whether or not the watchdog is switched on.

Which is what lets the notice be worded as a warning rather than a status line. `on_sent`'s
suppression mark drops the watchdog for the stop that follows a worker's own report, so a chat that
reaches `enqueue_notification` is one that stopped **without** reporting — likelier a failure, a
question or an approval prompt than a finished task. `delivery_message.lua` says so in as many
words, and the skill's step 5 splits the two wake-ups on that line: a report is read as text, a
watchdog notice sends the orchestrator to the transcript.

The suppression mark has the same exception branch 2 does, and for the same reason: a report is
only redundant with a stop that says nothing new. A worker that reports and _then_ falls into
`waiting_approval` has produced a fact its report does not carry, so that stop is delivered even
to the chat it just reported to. Where a reason is known, `delivery_message` drops the "stopped
without reporting back" wording — that phrasing is an inference about a silent stop, and stating
it about a chat whose state is established would be a guess printed over a fact.

**Fan-in is a convention, not a barrier.** A chat that is both a worker and an orchestrator holds
its own report until every worker of its own has reported — stated in `vibing-orchestrate` step 7,
enforced by nothing. A barrier in the mechanism would have to answer "what if a child never
reports", and both honest answers are bad: a timeout, or a tree that stalls for good. The
convention instead tells the middle node to report early, naming the stuck child, when a child
stops on `asked_question` / `waiting_approval` / `error` — the same three exceptions branch 2
already makes. Worth revisiting if a middle node forgetting turns out to cost anything in practice.

A worker learns its orchestrator from a system-prompt line built out of its `orchestrated_by`
frontmatter, on every turn regardless of `automation.orchestration.notifications.enabled` (see above; the report
path that line describes was never gated). Only that direction is exposed: a worker's list
is written once at creation and stays byte-stable across turns (#469), while an orchestrator's
`orchestrated` grows with each dispatch and would move the cached prefix mid-conversation.

**Out of scope, deliberately:** the orchestrator still does not poll inside its own turn, and the
subscription table stays in memory only. The delivery queue no longer does (#697, above), and the
split is the point: a queued message is a promise made to a sender that must outlive the wait, while
an `edges` entry is a one-shot subscription to a _stop event_ — and the turn whose stop it was
waiting for died with the process, so restoring it would arm a wake-up that can never fire.
Backends other than claude can be _notified_ because the event is backend-agnostic. Codex can also
_subscribe_ through the bundled MCP server; Grok cannot, because it reaches no MCP server — the
same constraint `features.md` records for AskUserQuestion.

## Branch conflict warning (`nvim_chat_conflicts`, #699)

`nvim_chat_conflicts` (`rpc/handlers/chat.lua`'s `chat_conflicts`) answers one question: do any two
live chats' branches touch the same file? It exists because of a real incident in #692's
postmortem — one PR renamed a marker (`### Tokens` → `### Tokens <!-- context=N -->`) that a
second, concurrently-running PR's code still parsed by the old, fixed pattern. Both PRs' own tests
stayed green (the second PR's test used its own fixture), so nothing caught the collision until a
human happened to be holding both diffs in mind at once — the orchestrator. This tool does that
comparison mechanically instead of relying on a human noticing.

**Warning only; it never blocks anything**, and v1 is file-level — it reports that two chats
touched the same file, not that their hunks actually conflict. Whether and how to act on a
reported collision (look closer before merging, re-brief one of the workers) is left to whoever
reads the result.

**A chat that could not be compared is reported, never dropped.** `diff_against_base` fails when a
worktree has no merge base with the base branch (an orphan branch, a shallow clone whose local
`main` is stale) or has been removed from disk; that chat goes under `skipped` with git's own
message, and a repository with neither `main` nor `master` returns a `warning`. The first cut
excluded such chats silently, and the first real run of the tool — in a shallow container clone —
answered `conflicts = {}` for two worktrees that both touched `README.md`. An empty list is exactly
the answer an orchestrator acts on ("nothing collides, merge"), so "not compared" has to look
different from "compared and clean".

**Only chats with their own `working_dir` are compared.** A chat with no `working_dir` uses the
Neovim instance's own working directory rather than a worktree of its own, so there is nothing
meaningful to diff against the base branch — comparing it would either always be empty (if the
instance itself sits on the base branch) or attribute someone else's edits to "the chat using the
main worktree," which is not a chat's own change. Excluding it is a deliberate v1 choice, not an
oversight; the same limitation as `nvim_chat_list`'s `task` projection applies here too — only
chats attached in _this_ Neovim session are visible, so a worker chat that was never opened this
session cannot be compared even if its branch exists on disk.

**Each worktree is diffed against `main`/`master` with three-dot notation against `HEAD`**
(`git diff --name-only <base>...HEAD`), not against a literal branch name — refs are shared across
all worktrees of one repository, so `HEAD` inside a given worktree already names the right commit
without needing a `git branch --show-current` round trip. The base branch name is resolved once
per call (`git rev-parse --verify --quiet main`, falling back to `master`), not once per chat,
since it is a repository-wide fact; a repository with neither returns `conflicts: []` rather than
erroring, consistent with this being a warning feature that must never be the reason a call fails.
`.vibing/` is excluded from the diff the same way `git_snapshot.lua`'s pathspec excludes it from a
turn's own diff — a worktree never legitimately has anything of its own to report there.

**`task` is projected the same way `nvim_chat_list` projects it** — from each contributing chat's
orchestrator's own `orchestrated` entry, sharing the same `project_tasks` helper so the two RPC
methods do not each re-implement the git-root lookup and the `orchestrated_entry.decode` loop.

## Tree operations

`:VibingOrchestrationTree [path]` draws the tree a chat belongs to with each node's status,
`:VibingCancelTree [path]` stops a subtree, and `automation.orchestration.max_concurrent` (default
`0` = unlimited) caps how many chats may be responding at once (#645). Three decisions carry
the design:

- **The tree is read from frontmatter, buffer-first.** `orchestration_tree.lua` resolves each
  node through the open buffer when there is one and the file on disk otherwise. Most nodes are
  windowless `back` workers, and an orchestrator appends to `orchestrated` on every dispatch, so
  either source alone silently truncates the tree. Reading frontmatter is also what makes the
  tree survive a restart; the _status_ half does not — it lives only on attached buffers, so a
  chat running in another Neovim renders as `[not open]`. Rendering always starts from the root
  (`root_of` follows the first `orchestrated_by` entry when a hand-edited file lists several —
  picking one beats refusing to draw), and a cycle is cut with `(shown above)` rather than
  followed.
- **`:VibingCancelTree` drops every target's queue and subscriptions before the first cancel**
  (`use_cases/cancel_tree.lua`). `cancel()` runs `wrapped_on_done` synchronously, which drains
  the queue — cancelling in order with the queues intact restarts nodes as fast as they are
  stopped. Dropping the edges also keeps the watchdog quiet about these stops: the human asked
  for them, so "this chat stopped without reporting" would be false. The subtree is computed
  from the same frontmatter as the visualization, so a hand-written cycle makes "descendants"
  reach ancestors — a cancel inside such a loop stops chats above the named node. The loop is
  visible in the tree beforehand; accepted rather than special-cased.
- **The concurrency cap gates machine-started sends only** (`concurrency.lua`, enforced in the
  RPC send handler and the queue drain, never in `ChatBuffer:send_message()` — a human `<CR>`
  always goes through). The count includes every responding chat, the user's own manual turns
  included, so one long hand-driven turn occupies a slot. It also includes every chat's in-flight
  subagents (Task/Agent tool calls with no `tool_result` yet, tallied on
  `turn_registry.lua`'s per-turn entry as `cli_event_processor.lua` sees the tool_use
  and its result go by) — otherwise five chats safely under `max_concurrent` can still fan out to
  twenty real CLI-equivalent processes, which is exactly the shape that hit a session limit in
  #692. `max_concurrent_subagents` is a second, independent cap on that subagent count alone, for
  throttling fan-out without also limiting how many chats may run. A send held by the limit is
  **not** a
  stop: the hold is treated like branch 2 above (edges kept, no notification), redelivery when a
  slot frees is limited to `held_by_limit` entries — retrying every non-empty queue on each
  completion re-delivers refused messages, which a spec pins — and a `queue_if_busy` message
  held against an _idle_ recipient registers via `hold_for_capacity`, since no completion event
  of the recipient's own is ever coming to trigger the retry.

  It inherits branch 2's exception as well, and that is not decoration. A chat holding an
  approval prompt or a question keeps it in the unsent `## User` section, so when the slot frees
  the retry is refused as a draft — the same refusal that makes `flush` safe. That chat runs no
  further turn and fires no further completion event, so a hold decided **before** the stop
  reason was read stranded the parent for good, on exactly the stops this mechanism exists to
  surface. `process_done` therefore reads `stop_reason_of` ahead of the hold, and a held chat
  with a reason notifies its subscribers like any other blocked one. Reachable only with
  `max_concurrent` set, since the default `0` never holds anything.

### A delivery refused because of a draft (#831)

`flush` refuses for two reasons that leave the queue intact, and they are not symmetrical.

**The recipient is responding.** Transient, and its own turn end calls `flush` again through
`process_done`. Nothing has to remember it.

**The recipient has an unsent draft.** There is no event for "the draft went away". So the next
`flush` came only from the next turn ending, and the thing that ends a turn is normally the user
sending — which is the same act that clears the draft. A delivery therefore waited on the very
wake it was supposed to produce. Measured on a real worker chat: a background job finished at
00:43:13 and its `notify: always` notice reached the chat at 00:48:00, when the user happened to
ask an unrelated question. Nothing was lost — the item stayed in `pending` and `has_pending` stayed
true — but the chat reported `idle`, the agent believed no notice had arrived, and had the user
written half a message and walked away it would never have arrived at all.

`application/chat/draft_hold.lua` closes it by watching for the one signal that does exist: the
buffer changing. Four things about its shape:

- **It watches only the draft refusal.** Arming it on the responding refusal too would give that
  case a second, redundant trigger, and every redundant trigger is one more way to deliver twice.
- **`TextChanged` and `InsertLeave`, not `TextChangedI`.** The gate reads
  `extract_user_message`, which scans the whole buffer back to the last user header; per keystroke
  that is an O(buffer) walk on the editor's hot path. The same cost is why the callback asks
  `is_responding()` **before** it reads the draft — a streaming turn rewrites the buffer
  continuously, so the cheap check has to come first or the scan runs on every rendered chunk.
- **The retry goes through `completion_notifier.retry_delivery`, never straight to `flush`.**
  `wakes` and `round_trips` — the loop budgets that stop A⇄B from waking each other forever — are
  advanced by `drain` alone. A retry that bypassed it would let a delivery woken through a draft
  spend no budget, which is the one hole the budgets cannot be audited for from the outside.
  `retry_held` was folded onto the same function: the two refusals clear on different signals, but
  what to do when one clears is identical.
- **The user is told once, at INFO.** Same level as `auto_resume`'s "an unsent message is waiting
  in the chat", and once per episode rather than once per refused `flush` — a notice on every
  refusal is how the notices that matter get trained away. It is the honest half of the fix: the
  retry alone cannot deliver past a draft that never clears, so something has to say _why_ nothing
  is arriving. Deferring the notice by a few seconds (so a draft the user is about to send never
  earns one) was rejected for reintroducing a timer, which is what the event-driven design exists
  to avoid.

  **The notice names the state and prescribes no single action**, because what is in the way is
  "a non-empty unsent section", not necessarily prose a human typed. A killed turn leaves its
  rendered approval or question block there (the same state branch 2's exception above is about),
  and that one is answered rather than deleted; a send that failed after
  `ProgrammaticSender.send` already wrote the body leaves vibing's own delivery text there. "Clear
  the unsent message" would be wrong advice in both.

Watching stops when the wait ends, whichever way it ends — `message_queue.lua`'s `clear_queue` is
the one place a queue goes away, so delivery and both warn-and-drop paths release the watch
together. Splitting them left `is_watching` reporting a watch over a queue that no longer existed,
and on the vanished-buffer path nothing could ever self-heal it, since the buffer-local autocmd
Neovim already deleted can no longer fire. `MessageQueue.forget` releases it too, **before** its own
empty-queue early return: `BufDelete` leaves the buffer alive, so its autocmds survive and would
otherwise fire a delivery into a buffer nobody reads.

## Delivered sections

A message that arrived from another chat is written as its own section kind — `## Request`,
`## Report` or `## Notice` — instead of the `## User` a human types into. The grammar and the
three kinds are in `features.md` → "Message Timestamps"; what belongs here is why the seams are
where they are.

**`extract_role` answers `user` for all three, and that is the whole safety argument.** A
section's body _is_ the prompt handed to the CLI (`conversation_extractor.extract_user_message`
takes everything under the last `user` header), so a genuinely separate role would have to be
taught to the send path, the conversation extractor, `commit_user_message`, both daily-summary
parsers and the jump commands — and forgetting any one of them fails toward a delivered turn that
is never sent, which is the silent-loss shape this whole area exists to remove. Only the display
needed splitting, so only the display splits: callers that care read `parse_header().kind`.

**The header grammar has one home.** `timestamp.lua` writes and reads it; `grep_parser` used to
carry its own `^## User` patterns and now calls `extract_role`, because a second reader is a
reader that goes stale — delivered turns would have dropped out of the daily summary without
anything saying so. Its `grep -E` prefilter still names the kinds, which is the one place the list
is repeated, and deliberately: it only decides which lines are handed to the shared parser.

**Both delivery paths build the same text.** `handlers/message.lua` (immediate) and
`message_queue.flush` (queued) both go through `delivery_message.deliver`, which owns the
`section_for` → `build` → send ordering. Leaving those three at each call site is what let them
diverge — the queue wrapped each body in a `### From` heading and the direct send passed the raw
text through — so the same worker's report looked different depending on whether its orchestrator
happened to be mid-turn when it arrived. `section_for` names the sender in the section header only
when the delivery is exactly one body from one chat; a coalesced delivery keeps the per-item
`### From` headings and leaves the header unnamed.

**A delivery is measured for `auto_compact` at that same seam, and a compaction is not a
delivery.** `deliver` asks `auto_compact.before_delivery` first; over the threshold it sends a
plain `## User` turn of `/compact` and returns `compacting = true` **without** the message. The
callers keep the message where a busy target would have kept it — `flush` leaves the queue in
place, the immediate path enqueues — and the compaction turn's own `VibingResponseDone` brings
`flush` round again, where the cooldown lets it through. The rejected alternative was to park the
built text inside `auto_compact` and re-send it from its own `VibingResponseDone` handler, the way
the `<CR>` path parks the user's message: two subscribers to the same event, one of them `flush`
delivering whatever queued up during the compaction, and whichever ran second found the chat
responding and dropped its message with nothing saying so. `flush` returns `restarted` but no
`delivered` for the compaction — the chat is running, so its stop must not reach subscribers, but
the round-trip and wake budgets count the turn that actually carries the message.

**The body names the sender even when the section header already does.** `build` used to drop the
`### From` heading that would repeat the header two lines later, and that dedup is exactly what
made a delivered brief indistinguishable from a user-typed message to the receiving model: the
header exists only in the buffer rendering, while the prompt the CLI receives is the body below it
(`extract_user_message`). The worker's reporting duty (`cli_command_builder`'s orchestrator line)
is scoped to turns that open by naming their sending chat — without the body-side sender line a
worker reported the user's own turns to its orchestrator, waking it for work it never dispatched.
The buffer-side repetition is the accepted cost. So is the marker being plain text: a user who
pastes something that happens to open like a delivery makes the worker misread the turn as
orchestrated, but that failure mode is a spurious report — exactly the pre-change behavior —
where a structured signal would buy its complexity only to prevent an extra wake-up.

**A delivery fills the empty unsent section rather than appending below it.** Every turn ends with
`add_user_section()` writing `## User <!-- unsent -->`; a human types into it, but
`ProgrammaticSender` appended a second section, so each delivered turn left a stranded empty
`## User` above it — one per turn, visible in any orchestrated transcript. It now drops a trailing
unsent section that is empty. Only empty: the approval prompt and the question list are rendered
into that same section, and dropping those would delete what the user was about to answer.

**The unsent-then-commit dance is kept for delivered sections too.** Writing the timestamp
directly at delivery would be simpler, but a send that lands under a usage limit is parked as an
unsent section and fired later (`auto_resume`), so the unsent form has to exist for these as well.
`commit_user_message` therefore stamps whatever kind it finds and preserves the `from`, instead of
replacing the header with a `## User`.

## Addressing a chat

**The chat file path is the identifier; the bufnr is a per-session resolution of it** (#641).
`nvim_chat_send_message` and `nvim_get_buffer` both take `file_path` or `bufnr`, and the system
prompt's orchestrator line leads with the path — `.vibing/chat/x.md (currently buffer 12)`.

The problem it fixes is that the durable layer was already right and only the volatile one was
being spoken. `orchestrated` / `orchestrated_by` hold paths, `OrchestrationChatScanner` keeps them
correct across renames, and none of that reached the model: a bufnr means nothing in a Neovim other
than the one that issued it, so a chat network resumed the next morning pointed every edge at some
unrelated buffer. Recovery is by design "a human kicks a node" (see #639), and a kicked node can
only re-attach if what its frontmatter records is also what it can address.

Five details are load-bearing:

- **A path that names no open chat is opened, not refused.** `application/chat/chat_locator.lua`
  does `bufadd` + `bufload` + `view.attach_to_buffer` — the same three steps `auto_resume` already
  used for exactly this case — and sets `buflisted`, matching what a `back` chat gets. Refusing
  instead would leave the restart case unreachable, which is the whole point.
- **It opens chat files and nothing else.** The check runs on the file's own content _before_ a
  buffer is created, so a rejected call leaves nothing behind. This is not fussiness about scope:
  a `file_path` that reaches `send_message` gets a `## User` section written into it, so accepting
  an ordinary source file would make sending a destructive edit of the user's work.
  `nvim_load_buffer` remains the way to read anything else.
- **Passing both `bufnr` and `file_path` is an error, on both sides of the wire.** Two names for
  one target is a sign the caller is confused about which chat it means, and quietly preferring
  one delivers into a chat nobody intended with nothing saying so. The advertised JSON Schema
  requires neither, since a `required` list naming two mutually exclusive keys reads as "pass
  both". `handlers/bufnr.lua`'s `resolve_chat_target` enforces it on the Lua side and
  `validation/schema.ts`'s `validateChatTarget` on the Node side — one function per side rather
  than one per tool, since the two tools disagree only about whether _neither_ is allowed
  (`nvim_get_buffer` falls back to the current buffer; a send has nothing to fall back to).
- **`from_bufnr` stays a bufnr**, and the asymmetry is deliberate: it names the _calling_ chat,
  whose number the system prompt restates every turn, so it is never stale.
- **The bufnr half of the prompt line is the cache-unstable half.** Closing or reopening the
  orchestrator changes it; so does `:VibingSetFileTitle`, which moves the path too. Each costs one
  #469 cache miss, accepted for a line that now survives a restart at all.

`ChatLocator.resolve_all` keeps an entry for a path it could not resolve, with no `bufnr`. Its
predecessor (`orchestration_link.resolve_bufnrs`) dropped those, which meant a worker whose
orchestrator was merely closed lost the prompt line entirely — the one case the path form exists
to serve.

**`bufnr` is a `0` that stays `0` on the send path.** `handlers/bufnr.lua` has two resolvers and
they differ in exactly this: `resolve` maps `0` to the current buffer, which is what the
annotation and highlight tools want, while `resolve_chat_target` hands it through. A send appends
a `## User` and starts a turn, so reading `0` as "whichever chat the user is sitting in" is the
same misdelivery the both-arguments refusal exists to prevent — and `nvim_get_buffer` advertises
`0` as the current buffer, so a model will try it here too. Passed through, `nvim_buf_get_lines`
still reads it as the current buffer while `view.get_chat_buffer(0)` refuses the send. Both
resolvers also treat an explicit JSON `null` as absent: `vim.json.decode` turns it into the truthy
`vim.NIL`, so a model spelling the unused argument as `null` would otherwise be told it named the
target twice.

**Under Lua/Node skew the read path now fails loudly**, which is the one place this differs from
`include_chat_status`. A Neovim too old to know `file_path` ignores it and answers for `bufnr or
0` — the current buffer — and that reads as a perfectly healthy transcript of the chat that was
asked for, reported `idle`. So `buf_get_lines` reports the buffer it actually read, and the MCP
handler refuses an answer that omits it whenever a `file_path` was passed. The send path needs no
equivalent: it errors outright when it can find no target.

## Answering a worker's tool approval

A worker that reaches a tool in its `ask` list is the one stop in this machine that nothing in it
can clear, on either shape an `ask` takes (`rpc/handlers/permission.lua`): the turn is killed before
the prompt is drawn (`cancel_and_deny`), or — on a backend with a `measured_wait_floor_sec` — the
worker sits blocked inside its own PreToolUse hook waiting for the `.res` (#778). Either way it
cannot continue and cannot report; the watchdog delivers `status: waiting_approval`
to whoever messaged it, and — by default — the only thing that orchestrator can do with that is
name the worker and the tool and hand it to the user. With a fan of five workers all hitting the
same `Bash` prompt, that is five buffers the user has to find by hand.

`permissions.delegated_approval` (default `false`) lets the orchestrator answer instead,
through the MCP tool `nvim_chat_answer_approval` →`rpc/handlers/chat.lua:answer_approval` →
`application/chat/approval_delegate.lua`. Set to `true` it delegates unconditionally; set to
`"scoped"` (#703) it delegates only `allow_once`/`allow_for_session` answers whose tool and input
match a pattern the _worker itself_ declared in its own `delegated_scope` frontmatter (same
pattern syntax as `permissions_allow`, checked with the same `matchers.matches_permission` every
other allow/deny list uses) — a denial always goes through, since denying cannot grant anything a
scope would need to bound. `delegated_scope` is declared at `nvim_chat_create` time (or later, by
editing the worker's frontmatter directly) and lives on the worker's own file, not the
orchestrator's `orchestrated` entry: `approval_delegate` is answering on behalf of _that chat_, and
what it may auto-approve is that chat's own property, independent of which chat happens to be
driving it this turn.

**The default is off for what it buys, not for what it costs to build.** The `ask` list is the
user asking to be consulted; an agent that can clear it for another agent has changed the
permission model, and that is a decision to make once, deliberately, in `setup()` — not something
to acquire by installing an update. `"scoped"` narrows the blast radius of that decision but does
not remove it: nothing can auto-approve anything unless a human first sets
`delegated_approval` to `true` or `"scoped"`. The refusal is worded for the model that will read
it: it says what to do instead (name the blocked chat and the tool) and names the setting, so a
chat running without it does not spend a turn probing.

Codex native actions travel unchanged through MCP; the prompt in Lua owns the accepted values.
Command prompts provide `input.scope_tool = "Bash"` so scoped delegation uses the same command
matcher as hooks. File prompts retain their descriptive tool name and require a bare scope entry.
The adapter marks execpolicy amendments `delegation_requires_unscoped`: they can remember a
broader pattern than the command being judged, so matching the current call is insufficient.
Only full delegation (`true`) may select them; the human option and reply path stay the same.

Four things about the implementation:

- **The answer takes exactly the human path.** `approval_delegate` writes the chosen option line —
  the same `1. allow_once - Allow this execution only` the renderer drew — into the worker's
  buffer and calls `ChatBuffer:send_message()`. Everything that decides what an approval _means_
  (`update_session_permissions`, the `:once` bookkeeping, dropping `_pending_approval`, the
  substitution to `I approved the Bash tool (command: …)`) stays in the one block that already
  did it. A second implementation of that, reachable only through orchestration, is precisely the
  kind of divergence that shows up as "the delegated grant did not survive the retry" months
  later.
- **The prompt is replaced, not left behind.** `ProgrammaticSender.send` normally drops the
  trailing unsent section only when it is empty, because that section is also where the approval
  prompt and the question list are drawn. Delegated answers pass `replace_unsent`, the one case
  where that section _is_ the thing being answered; without it an answered prompt sits in the
  transcript forever and every later `extract_conversation` re-sends it to the CLI.
- **The section header is what records who granted it.** A delegated answer lands as
  `## Request <!-- <ts> from .vibing/chat/orchestrator.md -->`, so the substituted first-person
  body ("I approved the Bash tool") resolves to the chat the header names. That is also why
  `from_bufnr` is **required** on this tool while it stays optional on `nvim_chat_create` and
  `nvim_chat_send_message`: a call that cannot say whose decision it was should not be made, and
  the compatibility argument does not apply to an RPC method older Neovims do not have at all.
- **The watchdog's wording follows the setting.** `delivery_message.notification_section` asks
  `approval_delegate.mode()` and picks one of three `waiting_approval` bullets: "only the user can
  clear that one" (off), "answer it ... when the tool is plainly within the brief" (`true`), or
  "try it — it only succeeds if the tool matches the declared scope" (`"scoped"`). Telling the
  model to answer while the setting is off would buy one guaranteed failed call per blocked worker
  before it did the right thing anyway; `"scoped"` is the one case where trying first is cheap,
  because the call itself is the judge.

What `true` mode deliberately does not do: decide on the orchestrator's behalf. Nothing inspects
the tool input, and there is no allow list of "safe" tools to delegate — the judgement lives in the
skill's prose (`vibing-orchestrate` → "Answering a worker's tool approval"), which tells the
orchestrator to read the prompt, answer only what its own brief plainly covers, and prefer
`allow_once` over the frontmatter-persisting `allow_for_session`. A mechanical rule here would have
to guess at the task, which is the one thing the orchestrator knows and this module does not.
`"scoped"` mode exists for the opposite case: when the orchestrator _can_ state the bound up front
(at `nvim_chat_create` time, as part of the brief) rather than judge each prompt as it arrives, a
mechanical check is strictly safer than a fresh judgement call every time a fan of workers hits the
same prompt.
