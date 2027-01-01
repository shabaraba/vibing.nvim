# Features

Each entry is the invariant that is easy to break from the code, plus where the reasoning lives.
Read the linked file before changing that path.

## Usage Limits and Scheduled Requests

`handbook/features/usage-limits.md`

- **`.vibing/limit-state.json` is scoped to the backend that hit the limit.** Writers ask
  `factory.agent_id(adapter)` about the adapter that actually ran; readers with no adapter yet
  (`<CR>`, `:VibingSchedule`, `:VibingCancelResume`) predict one with `Modes.resolve_agent`. An
  unscoped read parks codex chats behind a claude limit.
- **A parked message stays in the chat's own unsent `## User` section.** It is never copied into
  `.vibing/pending-resume.json`, so it stays editable and deleting it cancels the send.
- **Every field of the three rate-limit signals is optional.** None of the payload shapes is
  documented, so a schema change must degrade the feature, not break the stream.
- Both features spend tokens unattended, so `automation.limits.resume.enabled` defaults to `false`.
- **Giving up on the retry budget writes one line into the chat's own buffer, and that write is
  not a send.** `auto_resume.announce_gave_up` edits the buffer directly and saves it; it must
  never route through `ProgrammaticSender.send` / `ChatBuffer:send_message()`, which would start a
  new CLI turn and spend tokens exactly where the budget exists to stop that. Forwarding the same
  line to `orchestrated_by` is the one exception, and deliberately unconditional on
  `automation.orchestration.notifications.enabled`: a chat auto-resume gave up on will never resume itself, the same
  "cannot leave this stop on its own" shape as `asked_question` / `waiting_approval` / `error`.

## Subagent Output Visibility

`handbook/features/chat-ui.md`

- **Never test `parent_tool_use_id` directly.** Top-level events carry
  `"parent_tool_use_id": null`, which `vim.json.decode` makes `vim.NIL` — truthy in Lua. Go
  through the `parent_tool_use_id(msg)` helper, which requires a non-empty string. Testing the
  field routes every ordinary assistant message into the subagent buffer and silently stops all
  tool results from rendering.

## Background Subagents

`handbook/features/chat-ui.md`

- **A turn ending with subagents still unreported is a chat nothing will wake**, so the outstanding
  ledger is the wake signal — not what transcript recovery found. Recovery is empty for a subagent
  that is still running, which is exactly the case that needs the turn. Not gated on
  `automation.orchestration.notifications.enabled`; never for a `_cancelled` turn.
- **Only a process that will serve no more turns may conclude "nothing will report these."** On
  oneshot that is the end of the turn — `finish` _is_ the exit handler. Under duplex `finish` runs on
  `result` with the process resident, where a ledger entry is usually one still running, so duplex
  asks at `duplex_pool`'s reclaim instead (`BackgroundTasks.report_orphaned`, #840).
- **Under duplex the ledger belongs to the process, not the turn.** A `task_notification` arrives
  after the turn that launched the subagent — usually between turns, into `_idle_context` — so a
  per-turn ledger never sees the entry come off and reports a subagent that already reported.
- **A turn the CLI starts by itself between turns is adopted, never answered.** Its lines are held
  from its `init` (`duplex_foreign_turn.lua`) and replayed into a turn the chat opens with
  `_adopt_cli_turn`, which writes nothing to stdin. A turn of vibing's own must flush the held lines
  before it opens, or the held `result` ends it. `handbook/architecture/duplex-transport.md`.
- **A reclaim route declares what it meant; nothing downstream infers it.** `duplex_pool` resolves
  the route into a `Vibing.DuplexReclaimVerdict` before announcing it, so no reason name appears in a
  signature outside that module. Two separate bits: `reports` (false only for `QUIET_RECLAIM`'s four
  — a turn is coming, or there is nobody to tell) and `process_killed` (false for `exited`, the one
  route where the pool killed nothing; it says nothing about whether a subagent survived). **Reporting is
  the default**, so a route added later wakes rather than silently dropping the wake.

## Handoff State

`handbook/configuration.md` → "Handoff State"; the per-module reasoning lives in
`application/chat/handoff_state.lua`'s docstring.

- **`handoff_state` is not `## summary`.** The summary is a body section regenerated from the
  whole conversation for a human reader; the handoff state lives in frontmatter as a list of
  per-purpose bundles (evidence rides on the claim's own line, never as a separate list) and is
  updated incrementally (previous state plus only the unreflected exchanges)
  for a fresh session to resume from. Neither one's update may touch the other. The older flat
  six-field map is still read; the next update rewrites it in bundle form.
- **The frontmatter marker is count + cumulative fingerprint, and a mismatch means "nothing
  reflected".** The `handoff_state_count` beside `handoff_state` alone would silently skip
  exchanges after a hand edit of the history; the `handoff_state_hash` beside it covers every
  folded exchange, and any mismatch resends everything. A marker whose fields were deleted is
  likewise ignored and rebuilt from all exchanges (the legacy nested `count`/`hash` inside the
  old map is read the same way). The frontmatter
  region ends only at a column-0 `---`: indented ones are block-scalar content (`handoff_state`
  items legitimately contain them).
- **A failed update never advances the marker.** The last good state stands and the same exchanges
  are resent next turn; a result generated over a hand edit made during the call is discarded, not
  saved over the edit. Error, cancelled and rate-limited turns never trigger an update at all.
  Unreflected exchanges beyond one update's budget fold oldest-first in batches — the marker
  advances only over exchanges actually sent, never over omitted ones.
- **`/recall` falls back, never truncates.** With no field, or a payload over
  `MAX_RESUME_CHARS`, `/recall` keeps its full-re-read prompt; unreflected exchanges are embedded
  and budget omissions are flagged, never dropped silently. Margin-truncation schemes for recall
  payloads are not an acceptable way to fit the limit.
- **One lightweight helper call per completed turn, off by default** (`chat.handoff_state.enabled`),
  like the other token-spending features. Updates are coalesced per buffer and deferred while the
  next turn is sending; nothing discards a session automatically.

## AskUserQuestion

`handbook/features/chat-ui.md`; the invariants are in `permissions.md` → "Asking a Question".

- **A question and a model-raised confirmation are queued tool calls.** `nvim_ask_question` /
  `nvim_request_approval` validate, append to the turn's queue and return at once; the chat draws
  them when the turn ends. Nothing is held open. The `vibing-question` block remains the fallback
  where the bundled MCP server is unreachable (Copilot, Pi, and the oneshot half of Grok and
  Command Code). `on_approval_required` still may not add an inner `vim.schedule` (#649): it is
  already on the main thread when `permission.lua` calls it.

## Message Timestamps and Delivered Sections

`handbook/features/chat-ui.md`

- **The header grammar `## <Kind> <!-- <unsent|timestamp>[ from <path>] -->` is defined only in
  `timestamp.lua`**, and every reader goes through `parse_header`. `Request` / `Report` / `Notice`
  are chosen by `orchestration_link.direction`, never guessed from the text.
- **`extract_user_message` does not check whether the section is unsent.** It scans back for the
  last **user-role** header and reads to the next header, and `extract_role` answers `user` for
  every Kind except `Assistant` — so a **timestamped, already-sent** `## User` / `## Request` /
  `## Report` / `## Notice` matches exactly like an unsent one. Anything written below such a
  header is readable as the user's next message, whatever its timestamp says.
- Legacy headers with no timestamp (`## User`, `## Assistant`) stay supported.

## Code Tour and Debugger Analysis

`handbook/features/editor-integration.md`

- **`nvim_win_open_file` restores focus before returning**, so carry the `winnr` into
  `nvim_set_cursor`. Without it the chat's cursor moves — and succeeds, so the tour looks like it
  is working while the code window never moves.
- **`nvim_set_qflist` pushes a new list, so a tour calls it exactly once**, or `:cnext` walks a
  different list than the one being narrated.
- **Every nvim-dap entry point reports "not installed" / "no session" rather than erroring**, and
  a handler issuing several DAP requests spends **one shared `vim.wait` budget** across them
  (`deadline()` in `dap.lua`), not one per request.
