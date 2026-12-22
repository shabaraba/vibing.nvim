# CLI Integration: the Hook Protocol and Backend Seams

Detail behind `.claude/rules/architecture.md` → "Communication Flow". The rules file states the
flow and the two invariants it imposes (the hook fails closed; a backend name belongs in that
backend's own module). This file is why each is shaped that way — including the measurements
taken against the real CLIs and the alternatives that were rejected.

## The PreToolUse Hook

The PreToolUse hook is synchronous and blocks the tool call: it writes the hook payload to
`/tmp/vibing-hook-<port>/<request_id>.req`, sends a one-line JSON-RPC notification to the RPC port
with `nc`, then polls for `<request_id>.res` (up to 120s). It **fails closed** — if `nc` cannot
connect, or the response never arrives, the hook exits 2 and the tool is denied. `VIBING_PROCESS_ID`
is passed through so concurrent chats don't cross-wire each other's approval UI; it names the CLI
**process**, since an environment variable is fixed at spawn, and `rpc/hook_scope.lua` resolves
which turn that process has open (`handbook/architecture/processes-and-turns.md`). The comm
directory path comes from
`infrastructure/rpc/comm_dir.lua` (the single source of truth shared by the handlers, the cleanup
routine and `bin/hooks/*.sh`). It is machine-wide shared state keyed by port, so it has two
escape hatches: `$VIBING_HOOK_COMM_DIR` overrides it outright (tests use this), and without a
listening port it falls back to a PID-suffixed path rather than a single shared `vibing-hook-0`.
The directory is created mode 0700 and the files in it are mode 0600. When the RPC server binds,
it writes a session token (32 bytes from `/dev/urandom`, hex) to `token` in that directory. Every
JSON-RPC request — the hook's `nc` line and the MCP server's TCP client — carries it as a
top-level `token` field, and a request that does not match is rejected before a handler is
scheduled. The token is a file rather than an environment variable: Codex and Grok forward
environment by an explicit list, Grok copies those values into the ACP session request, and
`/proc/<pid>/cmdline` is world-readable, so an argv secret would be too. A same-user client that
already knows the port can read the file. Another account on the host can open `127.0.0.1` and
cannot read it. The instance registry does not contain it.
The instance registry has the same treatment via `$VIBING_INSTANCES_DIR` (honoured by both
`rpc/registry.lua` and `agent-plugin/mcp-server/src/handlers/instances.ts`).

The `.res` file carries **three** decisions, not two, and the difference is the whole permission
contract with the CLI:

- **`deny`** — the hook exits 2 with the reason on stderr, which is how a deny rule's `message`
  reaches the model.
- **`allow`** — the hook prints the JSON verbatim on stdout, and the CLI skips its own permission
  gate. Note that exiting 0 in silence is **not** an approval: the CLI reads it as "no opinion".
- **`defer`** — vibing.nvim permits the call but leaves the CLI's gate, and with it the user's own
  `settings.json` rules, in charge. The hook exits 0 silently.

Only vibing-nvim's own MCP tools get `allow`; everything else vibing.nvim permits gets `defer`.
Granting everything would override the user's `settings.json` deny rules, which
`--setting-sources user,project,local` still pulls in.

Those MCP tools are the exception because `--allowedTools` cannot express them reliably: it takes
literal prefixes, and the plugin-scoped one is `mcp__plugin_<plugin>_<server>__`, built from
`agent-plugin/.claude-plugin/plugin.json`. `can_use_tool.is_vibing_nvim_mcp_tool` matches on the
suffix instead, so the grant survives a rename that `VIBING_NVIM_MCP_TOOL_PATTERNS` would not.
Before #564 every allowed call took the silent path, so under any mode but `bypassPermissions` the
CLI refused those tools while vibing.nvim's own log said "allow".

The match is on the name and nothing else, and that is worth stating plainly because an `allow`
skips the user's own `settings.json` rules. It requires the separator both registration styles put
before the server name (`_vibing-nvim__nvim_<tool>`), so a server merely _ending_ with the name
(`mcp__my-vibing-nvim__…`) does not match. A third-party server genuinely registered as
`vibing-nvim` and exposing `nvim_*` tools **would** be granted — nothing in a tool name says who
registered it. That needs an untrusted MCP server already in the user's own Claude Code config, so
it is accepted rather than solved.

Each comm directory records its owner's pid in `owner.pid` (`comm_dir.OWNER_NAME`, mode 0600,
written by `rpc/comm_owner.lua` when `SessionToken.install` runs; the hook scripts and the MCP
server do not read it). `hook_cleanup.cleanup_stale_dirs()` (run at startup) treats a directory as
stale only when that pid is gone (`vim.uv.kill(pid, 0)`; `EPERM` counts as alive). The instance
registry could not do this alone: it lives under `stdpath("data")`, so a Neovim started with another
`XDG_DATA_HOME` or `NVIM_APPNAME` saw no other instance and deleted a running one's directory and
token, which fails every hook closed until a restart. A directory without `owner.pid` (written by an
older version) is kept while the registry lists its port, and otherwise only removed once its mtime is
older than `hook_cleanup.LEGACY_MIN_AGE_SEC` (7 days).

The same pid guards the other direction, but **only for a directory that came from
`$VIBING_HOOK_COMM_DIR`** (`comm_owner.protected_owner`). `SessionToken.install` refuses to write a
token into such a directory when a different running pid owns it, and the startup sweep of this
instance's own directory is skipped for the same reason. That is the case of a child Neovim inheriting
the variable: it would otherwise replace the parent's token and delete its in-flight requests. The
refusal takes the existing "token file was not written" warning path.

A port-derived directory is never protected. A port can be bound by one process at a time, so having
bound it is the proof that no live vibing owns that directory; a live pid recorded in it belongs to a
crashed Neovim whose pid an unrelated process reused. Refusing there would leave the new instance
without a token (every hook fails closed), which is worse than before `owner.pid` existed, so install
overwrites both files. The same reused pid makes the _other-directory_ sweep keep such a directory
until the next Neovim binds that port and overwrites it.

## What the System Prompt May Not Contain

vibing.nvim starts a fresh CLI process for every turn and re-attaches it to the session with
`--resume`. That is the one structural difference from every other way the CLI is run, and it has
a consequence that only shows up on the bill: **anything the CLI computes once at process start
and places in the system prompt is re-computed on every turn.** The system prompt is the first
thing in the prefix, so a value that moves invalidates the cache for it _and_ the whole
conversation behind it — floor plus history, re-written at cache-creation price, which is 12.5× the
read price. A long-lived process pays that once per session; here it is once per change.

`ai.agents.claude.extensions.git_instructions` is the case that was found (#681). The CLI embeds a block like

```text
This is the git status at the start of the conversation. ...
Current branch: ...
Status: <git status --short>
Recent commits: <git log --oneline -10>
```

computed once per session id and cached in memory (`refreshReason: "session_start"`). One edit,
one commit or one untracked file changes those bytes. Measured against 2.1.231 on a 128k-token
session, the turn following a one-line edit reports `new=128,456 / read=144,076` with the block on
and `new=9 / read=272,424` with it off — the same input volume, 6.4× the input cost. The
fixed prefix ahead of the block stays cached, so what misses is exactly the conversation, which is
why the loss grows with `context` (`handbook/configuration.md` → "Token Usage").

Read out of the 2.1.231 binary, the gate is:

```js
function () {
  let e = process.env.CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS
  if (isTruthy(e)) return false
  if (isFalsy(e)) return true
  return settings().includeGitInstructions ?? true
}
// ... and at the call site:
let n = env.CLAUDE_CODE_REMOTE || !includeGitInstructions() ? null : await gitStatus(e)
```

So Claude Code on the web has never carried the block at all — its process is long-lived, and the
block was still judged not worth it. `claude_cli.lua` therefore sets
`CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS=1` in the child environment by default. Three things about
that shape:

- **The environment, not the `--settings` file.** `includeGitInstructions` is a real settings key,
  but `--settings` is written per cwd by `settings_generator.lua` and is skipped entirely on the
  lightweight path, which would leave title generation and `/summarize` carrying a block that
  changes under them. The environment is the one channel every call goes through.
- **Both settings write the variable**, because the CLI reads it as a tri-state: `"1"` suppresses,
  `"0"` forces on, unset defers to `includeGitInstructions` — which
  `--setting-sources user,project,local` still loads. So `ai.agents.claude.extensions.git_instructions = true` writes
  `"0"` rather than nothing; writing nothing would leave the opt-in unable to deliver what it
  promises to a user who has that key set to `false`. Verified against the CLI: `0` and `false`
  both put the block back, `1` removes it.
- **A value already in the environment wins over both.** Setting `CLAUDE_CODE_REMOTE` instead is
  not an option: it changes other behaviour (this repository's own `SessionStart` hook keys on
  it), and a variable that means "you are in a container" is not a variable to lie about.
- **What is lost is small and recoverable.** The model no longer starts a turn knowing the branch,
  the recent commits or the changed files, and the CLI's built-in "match the style of recent
  commits" instruction goes with them. One `git status` or `git log` call buys that back, and one
  tool call is orders of magnitude cheaper than re-writing the prefix. Commit-message conventions
  belong in `.claude/rules/` or `.vibing/system-prompt.md`, where they are part of the stable
  prefix rather than re-derived.

The invariant generalises past this one block: **a per-turn process makes every startup-time
computation a prefix variable.** That is also the argument for #774 — a resident process pays each
of them once per session, and this whole section stops applying to it. The CLI version string, the
date and the cache-breaker phrase are
the other candidates; none has been measured moving, and #674's re-write detection is what is meant
to catch the next one rather than a hand-maintained list here. vibing.nvim's own
`--append-system-prompt` was byte-stabilised for the same reason in #469.

## Backend Seams

These are the seams that stop backend identity leaking into shared code. The rule they encode:
**a backend name belongs in that backend's own module, and shared code takes what it is handed.**
`bin/hooks/pre-tool-use.sh` is the one deliberate exception, and the last bullet says why. Since
ADR 009 each backend is a descriptor (`adapter/backends/<id>.lua`) that names its hook transport
and dialect from `hooks/transports.lua`; the five generators described below are those transports.

- **Pi has no external-process hook, and no gate of its own.** The original PR author reported on Pi 0.87.1: its only
  interception point is an in-process TypeScript `tool_call` handler, and its own documentation
  states it "does not ask for approval before every tool call" while print/JSON/RPC modes cannot
  show even the trust prompt. Both halves matter separately. The first is why the `extension_file`
  transport resolves a shipped bundle (`pi-extension/`) instead of writing a settings file, passed
  with `--extension`; the bundle spawns `bin/hooks/pre-tool-use.sh` and reads its exit code, so the
  dialect is `claude` and there is still exactly one implementation of what a decision means. The
  second is why a failed installation cannot be the usual warn-and-continue:
  `pi_command_builder.permission_args` drops the run to `--no-mcp --tools read,grep,find,ls` instead, except
  under `bypassPermissions` where no configured rule is being skipped. The original author reported:
  `deny` reaches the model as the tool result verbatim, `allow` runs the tool, and an
  unreachable RPC server blocks every call.
- **Pi's extension enforces its own deadline, and fails closed doing it.** Every other transport
  reports a timeout its CLI was configured with, and the ordering
  `approval_wait_sec < script wait < CLI timeout` exists because past its own timeout every CLI
  measured **fails open**. Pi applies no timeout to a handler at all, so the number
  `pi_settings_generator.hook_timeout_sec` reports is the one the extension itself applies, handed
  over in `VIBING_PI_HOOK_TIMEOUT_SEC`. Both come from `wait_budget`, so they cannot drift — and
  because expiry here denies rather than proceeds, this is the one backend where the last
  inequality is a convenience rather than the thing keeping a gate applied.
- **Pi's stream ends on `agent_settled`, not on its own `turn_end`.** A request that calls a tool
  emits `turn_start`/`turn_end` twice, once per model turn (captured in
  `tests/fixtures/streams/pi/tool_turn.jsonl`). Usage is likewise per assistant message and rides
  on every `message_update` as a growing figure, so only the `message_end` of an assistant message
  carries something recordable; reading the update would multiply the turn's tokens by its delta
  count.
- **Process model.** `descriptor.process` names the most capable way a backend can be run, not the
  way it will be: `oneshot` (a process per turn) or `duplex` (one resident process per chat,
  serving many turns over open stdin, selected through `ai.agents.<id>.process` or a chat's `process:`
  frontmatter). The field is `process` and not `transport` because `Vibing.HookSpec.transport`
  already owns that word in the same descriptor. `duplex-transport.md` is the whole story;
  what matters here is that the hook protocol below is unchanged by it — `VIBING_PROCESS_ID` is
  still fixed at spawn, and `rpc/hook_scope.lua` still resolves the turn in-editor, which is
  precisely why a process outliving its turn needed no change to the wire format.

- **Tool vocabulary.** Backends name their tools differently (codex calls an edit `apply_patch`,
  copilot uses `bash`/`view`/`create`/`edit`/`web_search`, grok `search_replace`/
  `run_terminal_command`). Each adapter owns a `<backend>_tool_vocabulary.lua` and passes it to
  `set_active_opts` as a generic `_tool_vocabulary`; `rpc/handlers/permission.lua` just calls
  `normalize_payload`, `to_canonical` and `normalize_input` when the module offers them. The
  handler contains no backend name.

  The three are separate because backends disagree at three different levels, and the order
  matters — each step feeds the next:
  1. `normalize_payload` — the hook payload's own key names. Claude sends
     `tool_name`/`tool_input`; grok sends `toolName`/`toolInput`. Read straight through, the
     handler sees a nil tool name, so the two steps below get nothing to work on, every rule
     misses, and the turn stalls until the hook fails closed. This must run **first**.
  2. `to_canonical` — the tool's name (`apply_patch` → `Edit`).
  3. `normalize_input` — where the path lives inside the input. Granular `paths` rules read
     `input.file_path`; grok sends `path`/`target_file`/`filePath`.

  All three shapes were captured from the real CLIs, not read off their docs.

- **No MCP on every backend.** Grok registers no `chat_bufnr` and reaches no vibing-nvim MCP
  server, so `grok_command_builder` deliberately keeps `--rules` to the backend-agnostic
  conventions — which include asking a multiple-choice question, since that is a `vibing-question`
  block in the reply rather than a tool (`features/chat-ui.md` → AskUserQuestion Support). Codex
  reaches the server through `codex_plugin_config` (`plugin-and-commands.md` → "Codex") and
  registers `chat_bufnr` for the waiting approval route. Command Code depends on the transport:
  its duplex session gets the server in `session/new`, and its oneshot `-p` has no per-run
  route at all (`plugin-and-commands.md` → "Command Code").

- **Grok's hooks need a git repository.** `grok_settings_generator.lua` writes
  `<cwd>/.grok/hooks/` and marks the cwd trusted in `<$GROK_HOME|~/.grok>/trusted_folders.toml`,
  but grok discovers project hooks only inside a git repo (verified with `grok inspect`: the
  `project` entry appears under "Hooks" after `git init` and is absent before). Outside one the
  file is written and never read, which would silently allow every tool, so `ensure()` warns
  once per cwd instead. `$GROK_HOME` is grok's own documented override and is honoured — which is
  also the seam the specs use, since folder trust cascades to subdirectories and never expires.

- **Copilot injects its hook as a plugin.** Copilot has no per-run hook flag, and the two places
  it reads hooks from are both off limits: `~/.copilot/` is the user's own config and
  `.github/hooks/` is their repository. But `copilot --plugin-dir <dir>` loads a plugin for that
  run only, and a plugin may contribute hooks — so `copilot_settings_generator.lua` writes a
  throwaway plugin to `<cwd>/.vibing/copilot-plugin-<instance>/` and points `--plugin-dir` at it. The hooks
  are inlined in `plugin.json` (one file, no sibling `hooks.json`), which works only as a bare
  event map: the `{"version": 1, "hooks": …}` envelope a standalone hooks file requires is
  silently ignored when inlined — both forms were run against the CLI.
  That is what makes `dynamic_permissions` true for copilot. Unlike grok's, it does **not** need a
  git repository (checked by running copilot in a non-git cwd and reading its own log).

  Three things about copilot's hook contract were captured from copilot 1.0.78 rather than read
  off its docs, and each one silently disables the gate if got wrong:
  1. **Its schema is not Claude's.** The event is lowercase `preToolUse`, the command goes under
     `bash`, and the timeout is `timeoutSec`. A matcher in a camelCase event is compiled as a
     regex, so Claude's `*` is rejected — `~/.copilot/logs` reports "Invalid matcher regex … hook
     will be skipped" and every tool runs unchecked. The generated file omits the matcher.
  2. **It reads a flat decision.** `{"permissionDecision":…}` on stdout; the
     `{"hookSpecificOutput":{…}}` wrapper is ignored, and a nested deny let the tool run. Exit 2
     denies too, but the model is told only "hook exited with code 2" — stderr is dropped, where
     Claude uses it to carry the reason. So `pre-tool-use.sh` takes a `copilot` argument and
     unwraps the response instead of re-encoding it (a reason containing a quote survives).
  3. **A hook timeout fails _open_.** Every non-zero exit fails closed, but a hook that outlives
     `timeoutSec` is ignored and the tool proceeds. The generated `timeoutSec` therefore stays
     well above the ~120s that `pre-tool-use.sh` waits before denying.

  The payload differs too — `toolName` with `toolArgs` — which
  `copilot_tool_vocabulary.normalize_payload` handles, the same seam grok uses. **`toolArgs` has
  changed shape between releases**: 1.0.78 sent a JSON _string_, 1.0.80 sends an object. Both were
  read off the CLI, and `normalize_payload` takes either, because dropping the older form would
  silently disable the gate on a pinned install rather than fail loudly. Every name in that table
  except `powershell` and `rg` was read off a real payload; those two come from GitHub's hooks
  reference and are kept because a missing alias lets a deny rule fall open, while a never-sent one
  is inert.

  A subagent's own tool calls reach this hook as well, under their own names (`task` fires, then
  the `bash` the subagent runs) — so the gate covers delegated work, not just the top-level turn.

  **Why the backend name is in the shared script**, against the rule above: what varies is not
  only the JSON shape but the deny _signalling convention_ — Claude denies with exit 2 + stderr,
  copilot with exit 0 + stdout. That is shell semantics, so it lives in the shell. The
  alternatives are worse: a second script would duplicate the ~90 lines that are the security
  half of this one (comm dir, atomic `.req` rename, `nc` fail-closed, the 120s poll, the timeout
  deny), and a fail-closed protocol that exists twice is one that drifts into failing open;
  writing the decision in the backend's own format from `permission.lua` would move process
  control into Lua and force the handler — which deliberately knows no backend name — to pick an
  encoder, including on the fallback deny path where no `active_opts` resolve. Passing no
  argument selects Claude's convention, which is what the other three backends do.

  The gate is skipped in two cases, both by `copilot_cli.lua` rather than the generator:
  `bypassPermissions` (the mode asked for no gate) and `lightweight` (`core/types.lua` obliges
  every adapter to register no hooks for utility calls). And installing it is allowed to fail:
  the generator runs under `pcall`, and a failure warns and falls back to the static
  `--deny-tool` flags rather than taking the turn down.

- **Codex's hook needs a PascalCase key and an explicit trust bypass.** Codex has no per-run hook
  file, so `codex_settings_generator.lua` passes the hook as a `-c` override. Two things about
  that, both captured from codex 0.153.4, and both of which fail **silently**:
  1. **The key is `hooks.PreToolUse`, not `hooks.pre_tool_use`**, and the handler must sit inside a
     matcher group: `[{hooks=[{type="command",command=…,timeout=…}]}]`. A flat
     `[{command=…}]` parses as a group with no handlers. Anything codex does not recognise here is
     dropped without a warning, an error, or an entry in `hooks/list` — it is valid TOML, so
     nothing complains.

     vibing.nvim shipped the snake_case key with the flat shape, so **no PreToolUse hook fired on
     codex at all**. That took two things with it, neither of which looks like a hook problem from
     the outside: the permission gate (every tool ran ungated, `deny` rules included), and the
     git-snapshot diff baseline — which is taken in the hook, so `### Modified Files` fell back to
     tool-event paths, `.vibing/diffs/*.diff` stopped being written, and `gd` stopped opening
     the patch float because `patch_finder` had no `<!-- patch: … -->` to find.

     `hooks/list` on the app-server is the cheap oracle for this, and the one to reach for before
     believing a hook is registered — it resolves the same config the agent would and reports
     `warnings`/`errors`, without starting a turn or spending a token:

     ```sh
     { printf '%s\n' \
         '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"p","title":"p","version":"0.0.0"}}}' \
         '{"jsonrpc":"2.0","method":"initialized","params":{}}' \
         '{"jsonrpc":"2.0","id":3,"method":"hooks/list","params":{}}'; sleep 6; } \
       | codex app-server -c 'hooks.PreToolUse=[{hooks=[{type="command",command="/x",timeout=1}]}]'
     ```

     `hooks.PreToolUse` → one resolved hook; `hooks.pre_tool_use` → `hooks: []`, no warnings, no
     errors. Only `$CODEX_HOME/hooks.json` and plugins are read as hook _files_: a project-local
     `.codex/hooks.json`, `.codex/hooks/hooks.json` and `-c hooks.managed_dir` were all measured to
     resolve nothing, including with the project marked trusted.

  2. **`--dangerously-bypass-hook-trust` is not optional, it is part of registering the hook.**
     Codex 0.153 gates hooks on trust: a resolved hook is reported enabled but `untrusted` until
     the user reviews it in the TUI, which persists a
     `trusted_hash` into their real `config.toml`. A session layer cannot grant its own trust —
     `-c hooks.state.<key>.trusted_hash=<currentHash>` leaves `trustStatus` at `untrusted`
     (measured, with the hash `hooks/list` itself reported), which is the right call, since
     otherwise the flag would defeat the mechanism.

     With the key corrected and the flag absent, `codex exec` does not merely skip the hook — it
     **blocks** waiting for a review that has no terminal to happen in (measured: no output, no
     tool call, killed at 180s). So the generator returns the flag together with the `-c` pair
     rather than as a separate option: one without the other either does nothing (old key) or
     hangs the turn (new key). The honest cost is that for that one invocation it also un-gates the
     user's own `~/.codex/hooks.json` entries that they added and never reviewed; ones they did
     review are already trusted and unaffected.

  3. **The command has to name a script inside the turn's writable roots.** A hook pointing at the
     plugin installation outside the target working directory makes sandboxed `codex exec` block
     without reporting a spawn error. `codex_settings_generator.ensure()` therefore copies the
     shared `pre-tool-use.sh` to `<cwd>/.vibing/codex-pre-tool-use.sh`, marks the temporary copy
     executable, and atomically renames it into place before building argv. It refreshes the copy
     every turn so a plugin update cannot leave old permission logic behind. If any staging step
     fails, `codex_cli.lua` warns and omits the hook; registering a command that cannot execute is
     the hanging outcome.

     This registration also stays present in `bypassPermissions`. The permission handler honors
     that mode and allows every call, while the same PreToolUse round trip takes the git-snapshot
     baseline. Skipping the hook would bypass observation along with approval and recreate the
     missing patch/`gd` failure specifically for users of that mode. Claude's adapter likewise
     keeps its hook settings in bypass mode.

  The payload codex sends is Claude-compatible (`tool_name`/`tool_input`, deny by exit 2 +
  stderr), so `pre-tool-use.sh` needs no codex argument.

  **Codex converges on Claude's vocabulary only where it matters.** Read off
  `codex-rs/core/src/tools/hook_names.rs` at codex 0.154.0: `HookToolName::bash()` is what every
  shell-like handler reports (`unified_exec` included), `apply_patch()` serializes as
  `apply_patch` while accepting `Write`/`Edit` as matcher aliases, and `spawn_agent()` accepts
  `Agent`. Its remaining built-ins are `ToolName::plain` and arrive under their own names. That
  asymmetry is load-bearing for us in both directions: nothing that writes or executes was ever
  unmapped, so an incomplete table was never a deny-side hole — but `view_image` and `web_search`
  are unreachable by a `Read`/`WebSearch` rule without entries, which they now have.

  `view_image` declares one required `path` (`view_image_spec.rs`), so `normalize_input` lifts it
  to `file_path`. Without that, mapping it onto `Read` would read as covered by a `Read(...)` rule
  while never matching — and `Read` is in `ALWAYS_ALLOWED_TOOLS`, so a path-scoped deny is the only
  thing that can stop it.

  A file edit still arrives as `apply_patch` with **no path in `tool_input` at all** — the paths
  are inside the `command` string as an apply_patch envelope. Consequence, stated in
  `codex_tool_vocabulary.lua` and repeated here because it is a permission gap rather than a
  cosmetic one: granular `paths` rules never match a codex edit, and `request_diff.capture` backs
  nothing up for one. Filling `file_path` with the first path a multi-file patch names would read
  as working while letting a deny rule be evaded by patch ordering, so fixing it properly means
  teaching `matchers.lua` about a set of paths.

  **MCP server labels are the other spelling difference.** Codex normalizes `-` to `_` before
  composing an MCP tool name, so `chrome-devtools` reaches the hook as `mcp__chrome_devtools__*`
  where claude sends it verbatim. `matchers.lua` folds both sides onto the `_` spelling when both
  start with `mcp__`, so one allow entry covers every backend. The fold direction is the safe one:
  nothing in `mcp__a_b__x` says which underscore used to be a hyphen, which is why
  `codex_tool_vocabulary.lua` can only restore the one prefix it anchors on — and must keep doing
  so, because `can_use_tool.is_vibing_nvim_mcp_tool` matches the hyphenated spelling directly
  rather than going through `matchers.lua`.

- **OpenCode takes its gate, MCP servers, skills and instructions through `OPENCODE_CONFIG_CONTENT`.**
  `opencode_settings_generator.lua` writes a throwaway plugin under
  `<cwd>/.vibing/opencode-plugin-<instance>/` whose `ctx.tool.hook("execute.before")` spawns the
  shared hook script, and `opencode_config.lua` puts its directory, the plugin MCP servers, the
  plugin `skills/` directories and an instruction file path into the inline config. The oneshot
  `opencode run --standalone --format json` path carries the prompt in argv; duplex (`opencode acp`)
  sends `session/prompt` and passes the same MCP servers in `session/new`. OpenCode's own
  `session/request_permission` is answered by `opencode_native_approval.lua`: `allow_once` only when
  the bridge was installed for this turn, otherwise `reject_once` or ACP `cancelled`. Lightweight
  calls keep `OPENCODE_DISABLE_PROJECT_CONFIG=1`, `OPENCODE_DISABLE_CLAUDE_CODE=1` and deny-all
  permissions without writing an instruction file or loading plugin skills. Measured on
  `opencode v2.4.1`: the `instructions` and `skills` config arrays reach the model over both
  transports; ACP `session/new` persists an empty session, so OpenCode declares no completion probe.

- **Command Code's bridge is a generated mod, and the CLI runs in bypass underneath it.**
  Command Code reads Claude-shaped hooks from `.commandcode/settings.json` and
  `settings.local.json`, but it has **no `--settings` flag, no config-content environment and no
  plugin directory** — and both files it does read belong to the user. A plugin's **skills still
  travel**, through `--skill <plugin>/skills` (`commandcode_command_builder.skill_args`): the flag
  takes a skill directory or a directory of skills, is repeatable, and is accepted ahead of the
  `acp` subcommand (measured on 1.88.2 — the model reported the bundled skill names as available).
  The `mcpServers` half travels only on the duplex transport: `session/new` (and `session/load` /
  `session/resume`) take the client's server list and the CLI connects it — `connectEditorMcpServers`
  in 1.88.2's bundle — so `commandcode_mcp_config` builds the bundled `vibing-nvim` server (and each
  plugin's) into that request. The oneshot `-p` transport has no per-run MCP flag: the CLI's only
  other sources are `.mcp.json` / `~/.commandcode/mcp.json` / `~/.commandcode/projects/<slug>/mcp.json`,
  which are the user's own.
  The one per-run extension point is `--mod <path>`
  (`hooks/commandcode_settings_generator.lua`): a TypeScript file whose
  `cmd.hooks({beforeToolCall})` may block a tool, generated into
  `<cwd>/.vibing/commandcode-mod/` and spawned against the same `bin/hooks/pre-tool-use.sh` and the
  same `claude` dialect as every other backend. It loads in **both** transports — under `-p` and
  ahead of the `acp` subcommand (measured, 1.88.2) — which is what lets one bridge gate oneshot and
  duplex alike.

  Because a mod hook is in-process and its file is one Command Code will warn-and-continue past if
  it fails to load, the gate is only as strong as the CLI's own fallback. Measured on 1.88.2, that
  fallback is all-or-nothing: in `-p` mode file writes and shell commands are refused unless
  `--yolo` (`--dangerously-skip-permissions`) is passed, and **neither `--permission-mode` —
  including `yolo` and `accept-edits` — nor a `permissions.allow` entry in `.commandcode/settings.json`
  opens it.** So `permission_args` passes `--yolo` _whenever the hook is installed_ and the bridge is
  the real gate (Pi's shape, for the same reason: a CLI with no usable headless gate), while a turn
  whose hook could not be installed is left as the CLI would have it — writes refused — rather than
  opened with nothing behind it. `plan` maps to Command Code's own `--plan`.

  Two shapes are the CLI's own. Its **PreToolUse wire payload is already Claude's**
  (`tool_name` / `tool_input`, deny by exit 2 + stderr), read off a dumping hook in a throwaway
  project. Its **shell call splits across `command` and `args`** rather than arriving as one command
  line, so `commandcode_tool_vocabulary.normalize_input` rebuilds it — without that a
  `Bash(git push:*)` rule would see only `git`.

  **A resumed turn goes through `--session`, not `--resume`.** Measured on 1.88.2 (and readable in
  `dist/cli.mjs`): `--resume <id>` resolves through `hasCommandSession`, which is scoped to the
  project directory of the cwd, so a chat whose `working_dir` moved — a worktree removed and
  recreated under a new name, a chat switched to another worktree — failed with
  `No session "<id>" found to resume.` and the session was discarded. `--session <id>` resolves
  against `listAllSessionsV3` (every project) and loads a transcript that lives elsewhere with
  `loadExternalPrintSession`, so the conversation follows the chat into the new directory while the
  turn itself runs there. Verified end to end: a session created in one directory, then resumed from
  another with `--session <id>`, answered out of its prior turn; `--resume <id>` on the same pair
  produced exactly the error above. `--fork-session` accepts `--session` as well. An id that exists
  nowhere still fails with its own message, which `is_session_error` treats like any other session
  loss: `--session "<id>" is neither an existing .jsonl transcript nor a known session-id prefix.`
  The `acp` transport is **not** covered by this: `bindAgentSession` chdirs the CLI to the cwd the
  request names and a resident process is bound to one (`This cmd acp process serves <cwd>`), so a
  `session/load` across a `working_dir` change cannot find the session either. That path is opt-in.

- **`commandcode acp` needs its session options awaited, not raced.** Command Code handles
  `session/set_config_option` asynchronously: a `session/prompt` written in the same tick reaches the
  agent while the option call is still in flight, the prompt marks the session busy, and **both**
  calls then fail with `A prompt is already running for this session` (measured, 1.88.2). The
  protocol therefore chains model → mode → effort → prompt, each on the previous reply — and skips the
  model call entirely when `session/new`'s own `configOptions` already names it.

  Effort is a `configId = "effort"` option on the same route (measured on 1.88.2), with two
  CLI-side facts shaping the step. The offered set is **model-dependent** — a Claude model reports
  default/low/medium/high/xhigh/max, DeepSeek V4 Flash reports off/high/max and rejects `low`
  outright (`Unknown effort: low`) — so the value is checked against the set the session last
  reported and a mismatch is skipped with a warning, not sent to fail the turn on the CLI's error.
  And a **model switch resets the effort to `default` and swaps the set**, in the _model_ request's
  reply, which is why the effort step re-reads that reply instead of deciding once up front. What
  ACP cannot do is take an explicit effort back off: once one has been set, `default` disappears
  from the offered set and sending it is rejected too (`Unknown effort: default`), so a chat's
  `default` — "no override" — leaves the session's own value in force; clearing it costs the
  process restart only an argv change buys.

  ACP also carries **no native tool name** on a `tool_call` (only a prose `title` and a coarse
  `kind`), so the duplex renderer names a call by its kind; the permission path never sees that,
  because the mod bridge (above) forwards the CLI's real tool name.

- **In `acp`, the engine's own gate asks the client, and `--yolo` does not lift it.** Command Code
  runs its permission engine _before_ the mod bridge, and for a call it would gate it sends
  `session/request_permission` over ACP rather than deciding (measured 1.88.2: `commandcode --mod
<bridge> --yolo acp` still sends one for a shell command — the print-mode gate `--yolo` lifts is a
  different one). A client that answers with a JSON-RPC error, which is what the protocol did before
  `commandcode_native_approval.lua` existed, has the call marked `Permission denied by the user.`
  and the turn ends. So the request is answered with the single-use `allow_once` option the CLI
  offers, and the call then reaches `beforeToolCall` — which is still the authority, since a call
  vibing's own gate denies is blocked there (the engine layer is not where a chat's permissions
  live). `allow_always` is never selected: it would retire the engine gate for the rest of the chat.
  This is grok's shape (`grok_native_approval.lua`) with the ordering reversed — grok's hook runs
  first, Command Code's engine does.

## Asking a CLI Which Models It Has

`agents.lua`'s per-backend `models` lists were hand-written, so they went stale on every CLI
release — the pair that triggered this were two codex models that no longer existed alongside a
missing `gpt-6-sol`, and a grok model that was gone. Three of the CLIs can simply be asked, and
`infrastructure/adapter/models/` does, keeping the constants as the fallback.

**What each CLI costs to ask, measured.**

| Backend     | Command                     | Measured                                                                                                                                                                                                                                                                           |
| ----------- | --------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| codex       | `codex debug models`        | codex-cli 0.157.1: 9 entries, 515,228 bytes of JSON, **20ms**. Read from the binary's own catalogue — no network round trip, no API call, and it answers logged out. `vim.json.decode` on that payload is 1.12ms.                                                                  |
| grok        | `grok models`               | grok 1.0.34: **660ms**, exit 0, all of it on **stdout** with stderr empty. Answers while logged out: "You are not authenticated." is printed above the list rather than instead of it.                                                                                             |
| commandcode | `commandcode --list-models` | commandcode 1.88.2: **~4.3s**, exit 0, one id per line grouped under bare section headings. Slower than the others, and the reason the probe's own timeout is 10s; the parse reads every id shape the catalogue uses (`vendor/model`, `family-name`, and the `:free` tier suffix). |
| claude      | —                           | Nothing to ask. `--model` takes an alias (`opus` / `sonnet` / `fable` / `haiku`) that the CLI itself resolves to the latest model of that family, so the aliases are the whole answer and do not age.                                                                              |
| copilot     | —                           | No equivalent exists; the model list is reachable only from `/model` inside the TUI.                                                                                                                                                                                               |

None of these commands spends a token: no inference request is made, which is what makes asking on
the completion path acceptable at all.

**Two things that are easy to get wrong here.**

- **`grok models 2>&1 >/dev/null` reads the opposite way round.** That redirects stderr to the
  terminal and stdout to `/dev/null`, so the list appears to be on stderr. Redirect the two streams
  to separate files before concluding anything about which one a CLI answers on; the wrong reading
  makes discovery fail in complete silence, since an empty parse is indistinguishable from a CLI
  that has nothing to say.
- **codex resolves no short name.** `-m luna` is treated as an unknown model (`warning: Model
metadata for 'luna' not found`, then HTTP 400 `The 'luna' model is not supported`), so the
  candidates are full slugs — the opposite of claude's aliases, and the reason the two backends are
  handled differently rather than uniformly.

**A discovery module must not reuse its backend's request binary resolver.** `grok_command_builder`'s
`BINARY.resolve` raises when the CLI is absent and sniffs the binary for officialness with two
blocking `vim.fn.system` calls; paying that per keystroke is what the module's own comments warn
about. `BINARY.configured` + `BINARY.name` is the non-raising half, and is the one interpretation of
the omitted `ai.agents.grok.path` (PATH lookup).
