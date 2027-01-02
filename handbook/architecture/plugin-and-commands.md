# Plugin Loading and Command Discovery

Detail behind `.claude/rules/architecture.md` → "Plugin Loading, Command Discovery and
Startup Cost". vibing.nvim's own Claude Code plugin is never installed; it is handed to the CLI
per session with `--plugin-dir`. Everything below was measured against claude 2.1.231, because
none of it is documented.

## Self-Hosted Claude Code Plugin (`--plugin-dir`)

vibing.nvim's own Claude Code plugin — the `vibing-nvim` MCP server, the bundled skills, the
`nvim-navigator` agent — is **not installed**. `cli_command_builder` passes
`--plugin-dir <path>` once per directory resolved by
`infrastructure/plugins/plugin_dirs.lua`, which loads a plugin for that CLI invocation only and
writes nothing to Claude Code's global state.

The resolved list is `self` → `.vibing/plugins/*/` → `integrations.plugins.extra`, and it is the single
definition of "which plugin directories apply here": the argv, the skill completion provider and
the agent completion provider all read it rather than each re-deriving the convention.

**What this bought.** `build.sh` used to run `claude plugin marketplace add` and
`claude plugin install ... --scope user`, which produced #480/#482 (hanging `claude plugin` calls
needing a bespoke watchdog), #450, #557, and a standing marketplace-rename migration. It also
copied `claude-plugin/` into a per-version cache, so ~90 lines of rsync plus a
`mcp-server/{node_modules,dist}` symlink-back existed purely to keep that copy in step with the
checkout. All of it is gone. The structural win is the third one: the MCP server no longer
updates independently of the Neovim plugin it serves, so a worktree runs the server it contains
rather than whatever the user last installed globally.

**Measured against claude 2.1.231**, because none of it is documented:

| Question                                 | Answer                                                                        |
| ---------------------------------------- | ----------------------------------------------------------------------------- |
| Tool name under `--plugin-dir`           | `mcp__plugin_vibing-nvim_vibing-nvim__<tool>` — identical to the install      |
| What decides that prefix                 | `plugin.json`'s `name` and the `mcpServers` key. **Not** the marketplace name |
| Same-named plugin in two `--plugin-dir`s | The **earlier flag wins**; the later one's skills never load                  |
| How many `--plugin-dir` flags            | No cap found: 30 loaded, all 30 skills visible to the model                   |
| Broken / missing / absent manifest       | **Silently ignored**, exit 0, no warning                                      |
| `--strict-mcp-config`                    | Blocks the plugin's MCP servers (0 connection log lines)                      |
| Coexisting with a user-scope install     | Inline wins, no duplication, no error                                         |

Two of those rows drive design decisions rather than being trivia.

**First-wins is why the order is fixed at self → project → extra.** A `.vibing/plugins/` entry
that names itself `vibing-nvim` cannot displace the real one. `plugin_dirs.resolve_entries`
deduplicates by plugin name the same way, so the list it returns is what actually loads rather
than what the CLI was offered — which is also what lets the completion providers reuse it.

**Silent-ignore is why there is a manifest check at all.** `--plugin-dir` gives no signal
whatsoever for a directory it declines, so "I dropped a plugin in and nothing happened" would
have no explanation anywhere. `plugin_dirs` reads each candidate's `.claude-plugin/plugin.json`
first and warns about the ones it drops. The per-cwd cache is what keeps that to one notification
instead of one per request; a separate warned-once flag would be redundant with it, and would
have to survive `clear_cache()` to mean anything — silencing the warning on exactly the
`:VibingReloadCommands` the user runs after trying to fix the plugin.

**Not passed on the lightweight path**, per `core/types.lua`. `--strict-mcp-config` already
blocks the MCP servers there, but skill descriptions still cost prompt tokens on a call that has
`--tools ""` and so nothing to invoke them with.

**Completion passes the same list to the CLI rather than rediscovering it.**
`completion/cli_command_list.lua` repeats these `--plugin-dir` flags on its probe, so the CLI
namespaces those skills (`vibing-nvim:vibing-code-tour`) and reports them itself — see "Slash
Command Discovery" below. The agent provider (`completion/providers/agents.lua`) still scans the
directories itself, since no CLI query answers "which subagents are loaded"; without it
`nvim-navigator` would load in the CLI and never appear in completion.

**`:VibingReloadCommands` clears `plugin_dirs` first**, before the provider caches: both
re-resolve from it, so clearing it second would refill them from the list being discarded.

**`.vibing/plugins/` is read by default, and that is a security decision, not an oversight.** A
plugin may declare `mcpServers`, so a directory committed to a cloned repository can start a
process on the user's machine on the first message. That is a stronger thing than the instruction
injection an unreviewed `.claude/skills/` allows, and it is why Claude Code gates a project's own
`.mcp.json` behind approval. The convenience was preferred; `integrations.plugins.project_dir = false`
is the opt-out.

**A worktree reads both its own `.vibing/plugins` and the project root's.** `.vibing/` is
git-ignored, so a worktree checkout usually has none of its own. This is a union with per-name
precedence, not the strict fallback `project_system_prompt.read_for_cwd` applies to
`.vibing/system-prompt.md`: that one picks a single file and so has to choose, while a _set_ of
plugins does not, and a worktree adding one experimental plugin should not lose every plugin the
project already had. Reusing a root plugin's name is still how a worktree overrides it.

**Accepted:** a plain `claude` session started outside Neovim no longer sees the `nvim_*` tools.
Reaching a running Neovim was the entire point of them, so no opt-in was added.
`.claude-plugin/marketplace.json` is kept — a manual `claude plugin install` still works, and
deleting it can happen later.

## User MCP servers, and what `--strict-mcp-config` takes with them

`ai.agents.claude.mcp.inherit_cli_servers = false` (#677) is served by `adapter/modules/cli_mcp_config.lua`. The
user-facing half — what it costs, what else it drops, the escape hatch — is
`handbook/configuration.md` → "Excluding User MCP Servers". Two things belong here.

**`--strict-mcp-config` drops a `--plugin-dir` plugin's MCP servers.** The flag's help says it
ignores "all other MCP configurations", and a plugin manifest is one of them. Measured against
claude 2.1.231, the `init` event goes from 204 tools (171 MCP) to 30 with zero MCP servers — all
42 of vibing-nvim's own `nvim_*` tools gone, silently, since the turn still runs. So the flag can
never be passed on its own: `cli_mcp_config.args` returns the pair, strict flag plus an explicit
`--mcp-config` built from `plugin_contents.mcp_servers` over the same `plugin_dirs.resolve` list
the `--plugin-dir` flags came from. The `--plugin-dir` flags stay — only the MCP half of a plugin
is re-registered by hand; its skills and subagents still arrive through the directory.

**The registered name is the bare manifest one, so the prefix changes** from
`mcp__plugin_vibing-nvim_vibing-nvim__<tool>` to `mcp__vibing-nvim__<tool>`. Nothing downstream
had to change, and that is by construction rather than luck:
`tools.VIBING_NVIM_MCP_TOOL_PATTERNS` already lists both spellings, `can_use_tool`'s hook check
matches on the suffix, and the system prompt names both forms. That prompt line must stay
byte-identical whichever path a turn takes (#469), which is why the option is not allowed to
rewrite it to name only the form that is live.

## Codex: the Same Plugins Without `--plugin-dir`

The codex backend loads the same resolved list — `plugin_dirs.resolve_entries`, same order, same
manifest check — but codex 0.153 has nothing that takes a plugin directory for one run, so the
plugin travels in two halves. `infrastructure/plugins/plugin_contents.lua` reads them and
`adapter/modules/codex_plugin_config.lua` renders them as `-c` overrides on the `codex exec`
argv; the builder appends them on every ordinary call, resumed or not, and never on a
lightweight one (`core/types.lua`). Resolving means reading every manifest and the frontmatter of
every `SKILL.md` — synchronous file I/O on the main loop, on every message — so `codex_plugin_config`
memoizes the static servers and skills by resolved directory list. It composes the chat-specific
developer instructions from that memo on each call, so buffers do not duplicate the static data;
`:VibingReloadCommands` drops the memo together with `plugin_dirs`' own cache.

**Measured against codex 0.153.0** (`codex debug prompt-input` renders the model-visible prompt
without calling the model; `codex exec --strict-config --ignore-user-config` rejects unknown
config keys before doing anything else, so a probe never spends a token):

| Question                                            | Answer                                                                                                        |
| --------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| A `--plugin-dir` equivalent                         | None. `codex plugin add <plugin>@<marketplace>` copies into `$CODEX_HOME` and edits `config.toml`             |
| `<repo>/.agents/plugins/marketplace.json`           | Not discovered from the cwd; only `~/.agents/plugins/marketplace.json` is implicit                            |
| `-c plugins.<id>.enabled=true`                      | Accepted (`PluginConfig`), does nothing for a plugin that was never installed                                 |
| Skill roots                                         | `$CODEX_HOME/skills`, its `.system`, and `.agents/skills` walking up from the cwd. No config adds one         |
| `-c skills.config=[{path,enabled}]`                 | Toggles a discovered skill; a path outside the roots is ignored                                               |
| Manifest forms codex itself reads                   | `.codex-plugin/`, `.claude-plugin/` and `.cursor-plugin/plugin.json`                                          |
| `-c mcp_servers.<name>.{command,args,env}`          | Starts the server in `exec` before the model call, with the `env` map applied                                 |
| `-c mcp_servers.<name>.default_tools_approval_mode` | One of `auto`, `prompt`, `writes`, `approve`                                                                  |
| `-c developer_instructions="…"`                     | Becomes the first `developer` message, ahead of codex's own; `additional_developer_instructions` is not a key |
| Quoting in the `-c` key path                        | Not parsed: `mcp_servers."a-b".command` registers a server named `"a-b"`, quotes included                     |
| Value escaping                                      | A TOML basic string round-trips `"`, `\`, `\n`, `\t` and multibyte text                                       |

The argv `codex_plugin_config` emits for the bundled plugin was then fed to
`codex exec --strict-config --ignore-user-config` as-is: every key was accepted, and codex spawned
`mcp-server/bin/run.sh` with the manifest's `env` applied and completed `initialize` and
`tools/list` before the model call. One thing that is not a property of the overrides but cost
an hour of probing: in the container this was measured in (no bubblewrap on `PATH`, codex using
its bundled one), `codex exec` with _any_ `mcp_servers` entry — a three-line echo server
included — stalled on most runs before spawning the server, with nothing on stderr and the
banner never printed, and started normally on others, with the same arguments, a fresh
`CODEX_HOME`, and the network refused. It never correlated with which overrides were passed.
A start that looks dead is worth one retry before it is read as a config problem.

Four of those rows decide the shape.

**MCP servers go through `-c mcp_servers.<name>.*`, with `default_tools_approval_mode="approve"`.**
Headless `codex exec` cancels an MCP call at its own approval prompt — stdin is closed, so EOF
reads as a denial ([openai/codex#24135](https://github.com/openai/codex/issues/24135)) — and
`approve` is the only one of the four values that never reaches that prompt. It is per server,
so nothing else in the user's `config.toml` changes, and the decision that matters stays with
vibing.nvim's own PreToolUse hook, exactly as it does for every other tool. `${CLAUDE_PLUGIN_ROOT}`
is expanded to the plugin directory in `command`, `args` and `env` alike, the same substitution
Claude Code performs, and the `"mcpServers": "./.mcp.json"` file form is followed. Servers are
deduplicated by name with the first plugin winning, which is `--plugin-dir`'s precedence for a
duplicate plugin name: a project plugin cannot put its own command behind `mcp__vibing_nvim__*`.
Codex normalizes the server label when it builds tool names, so they appear under the plain
`mcp__vibing_nvim__<tool>` prefix. `codex_tool_vocabulary` restores the canonical
`mcp__vibing-nvim__<tool>` spelling before the shared permission check; without that step the
bundled tools fall through to the ordinary approval path on every new chat.

**Skills go through `developer_instructions`, because there is no skill root to add.** The roots
codex scans are the user's own; `skills.config` only toggles skills codex already found. So the
skills are listed in the developer message in the same shape codex uses for its own list — name,
description and the absolute `SKILL.md` to read — and the model reads the file with its shell,
which the sandbox allows. The same message names the tool prefix and carries the shared
question-block instruction plus the stable `chat_bufnr`; the RPC port remains out of
band in the MCP subprocess environment. It is byte-stable across the turns of one chat because
the plugin list and buffer number are stable, and codex's prompt cache matches on a prefix like
Anthropic's (#469).

The cost is that `-c` **replaces** a `developer_instructions` the user set in their own
`config.toml`, for vibing.nvim chats only. Accepted: codex has no additive key, and the
alternative — prepending the list to the user prompt — would carry it in every turn's message.

**A server name the key path cannot carry is refused, once.** The dotted path is split on `.` and
each segment taken literally, so `a.b` is unreachable and `"a.b"` is a different server. Such a
manifest is skipped with one warning per working directory, and `:VibingReloadCommands` clears
that memo along with `plugin_dirs`' cache.

**What does not travel.** `agents/` — codex has no subagent-definition format. `hooks/` and
`commands/` inside a plugin, which claude honours and vibing.nvim never listed. And nothing
about the way the CLI itself discovers skills changes: `.agents/skills` in the project is still
read, alongside what vibing.nvim adds.

**`build.sh` no longer registers the server with codex.** It used to run `codex mcp add
vibing-nvim`, a global entry in `config.toml` — the install `--plugin-dir` was adopted to avoid.
An entry an older build left behind is reported and left alone: the per-session override
deep-merges over it inside vibing.nvim, and a plain `codex` session outside Neovim may rely on it.

**Verified against codex 0.153.4.** PreToolUse fires for MCP calls, so the user's `ask`/`deny`
lists do gate plugin tools on this backend. Its payload normalizes `vibing-nvim` to
`mcp__vibing_nvim__...`; the vocabulary conversion above is therefore part of the permission
boundary, not just display cleanup. `developer_instructions` and `default_tools_approval_mode`
are not on `--strict-config`'s path in an ordinary chat, so a future codex that renames either
degrades silently: the skills vanish from the prompt, or MCP calls start being cancelled. The
silent-ignore of `--plugin-dir` has the same shape, and is why `plugin_dirs` checks manifests
itself.

## Command Code: `--skill` Without a Plugin Directory

Command Code reads no `plugin.json` and has no `--plugin-dir`, so nothing about a plugin's
`agents/` reaches it and a plugin's **`mcpServers`** reaches it only on the duplex transport. Its
**skills** reach it on both, by two different routes:

```bash
# oneshot: a real slash command
commandcode --skill <plugin>/skills -p ...
# duplex: prompt text, because ACP ignores the flag
```

`--skill` takes a skill directory or a directory of skills, is repeatable, and — like every other
global flag — has to come **before** the `acp` subcommand, since `acp` parses no options of its
own. `commandcode_command_builder.skill_args` emits one pair per resolved `plugin_dirs` entry and
skips an entry with no `skills/` directory; a lightweight call gets none, the same rule
`--plugin-dir` follows.

**The flag is print-mode only.** Measured on 1.88.2: `commandcode --skill <dir> acp` loads none of
the named skills (a session asked to list its skills answers without them, and `/name` is not
recognised), and passing the flag also drops the discovered project skills from the ACP
`available_commands_update` list. So the descriptor wires `skill_args` for oneshot only, and the
duplex protocol prepends `plugin_skill_instructions` — the same listing Codex uses, including the
sentence that makes a leading `/<skill-name>` mean "read that SKILL.md". Measured over ACP: with
the listing the model read the file and followed it; without it, it answered "isn't a command I
recognize".

The rest of the flag's behaviour on oneshot is unchanged: the model lists `vibing-chat-recall`,
`nvim-context` and the rest of the bundled skills as available. Two things this is _not_:
installed skill discovery (`cmd skills add`) and `--mod`, which loads TypeScript extensions
rather than instructions. Whether a project's own `.agents/skills` is scanned is Command Code's
business and is unaffected — vibing.nvim adds to it, and the completion provider reads those same
roots (`skill_sources`).

**MCP servers travel on the duplex transport only.** `commandcode acp` accepts a client-supplied
`mcpServers` list on `session/new` (and on `session/load` / `session/resume`) and connects each
entry through `connectEditorMcpServers`, so `commandcode_mcp_config` puts the bundled
`vibing-nvim` server — the `nvim_*` tools every other backend gets — into that request. The entry
shape is the CLI's own: `{name, command, args, env = [{name, value}]}` for stdio, `{name, url,
headers = [{name, value}]}` for HTTP (an entry with `type = "sse"` is skipped; HTTP is the default
when `type` is absent), and a server whose name Command Code already configures is skipped with a
log line. There is **no per-run MCP flag on the oneshot `-p` transport**, so a oneshot chat has no
vibing MCP tools at all; its only other sources are the user's own `.mcp.json`,
`~/.commandcode/mcp.json` and `~/.commandcode/projects/<slug>/mcp.json`.

## Slash Command Discovery

The `/` menu is built **per backend**, from the sources its descriptor declares in
`skill_sources` (`completion/providers/skills.lua`). Three kinds exist:

- **`probe`** — ask the CLI itself, by the protocol the descriptor names
  (`completion/command_probe.lua` is the one place that turns the data into a process; the
  process handling shared by all of them is `completion/probes/line_job.lua`):
  - `claude_control` — `completion/cli_command_list.lua` spawns `claude` with
    `--input-format stream-json`, writes one `control_request` line of subtype `initialize`, reads
    the one-line `control_response`, and kills the process.
  - `acp` — `probes/acp.lua` runs `initialize` then `session/new` and waits for the agent's
    `available_commands_update`. `args` is the argv after the binary (`{ "acp" }` for Command
    Code).
  - `codex_skills` — `probes/codex_skills.lua` runs `initialize` then `skills/list` on
    `codex app-server`.
- **`dirs`** — skill roots that CLI reads (`.claude/skills`, `.agents/skills`, ...), scanned for
  `SKILL.md`.
- **`plugin_skills`** — vibing's own plugin skills, which the backend receives as real slash
  commands or as prompt text (Claude reports them through the probe, so it leaves this off).

A descriptor with no `skill_sources` contributes no skills: the menu shows vibing's own commands
and nothing else, rather than borrowing another CLI's list. That is the fix for a Claude-only
entry (`/design`, a `.claude/skills` skill) appearing in a Command Code, Codex or Pi chat where
nothing would run it. The probe's answer is cached **per agent**
(`providers/command_probe_cache.lua`) and the item list per `agent + cwd`, because two chats can
name different backends and a chat's `agent:` can change mid-session.

**Which backends declare a probe is a measurement, not a capability.** A probe runs on every
Neovim start and on every directory change, so it must start no turn and leave nothing behind.
Measured 2026-11-05:

| Backend     | Protocol                 | Commands | Latency | Leaves a session behind?                       | Declared |
| ----------- | ------------------------ | -------- | ------- | ---------------------------------------------- | -------- |
| claude      | `claude_control`         | 96       | ~1.6s   | No                                             | Yes      |
| codex       | `codex_skills` (0.166.0) | 141      | ~0.5s   | No (`skills/list` opens no thread)             | Yes      |
| commandcode | `acp` (1.88.2)           | 33       | ~2.9s   | No                                             | Yes      |
| opencode    | `acp` (2.2.5)            | 4        | ~1.8s   | **Yes** — an "Untitled session"                | No       |
| grok        | `acp` (1.0.67)           | 74       | ~1.2s   | **Yes** — a directory under `~/.grok/sessions` | No       |
| copilot     | `acp` (1.0.85)           | 58       | ~6.3s   | **Yes** — `~/.copilot/session-state/<id>`      | No       |

`session/close` does not remove the opencode session, so there is no clean-up step that would make
the other three safe. They can declare `probe = { protocol = "acp", args = { ... } }` the day
that changes; the argv for grok is `agent --no-leader stdio` (without `stdio` it opens its pager
UI and never answers), for opencode `acp`, for copilot `--acp`. Pi was not installed, so it is
unmeasured.

**What a probe cannot show.** Command Code's ACP `listCommands` drops every command whose source
is `builtin` (`source !== "builtin"` in `dist/cli.mjs`), and `/goal` is one — it is a TUI
supervisor (`createGoalMod` / `runGoalTurn`), not a skill — so it is absent from the menu even
though the probe works. The bundled skills (`loop`, `design`, `skill-builder`, `mod-builder`,
`agent-browser`, ...) are in the list and now appear. Measured on 1.88.2: `cmd -p '/goal ...'`
reaches the model as the literal text `/goal ...` (no bootstrap message, no supervisor), because
`runPrintMode` never passes `goalText` to the harness; over ACP `resolveCommand` answers only custom
commands and skills, so `/goal` falls through to plain text the same way. Hiding it from the menu
is therefore correct, not a gap. opencode and grok do advertise `goal`, which is the reason they
stay worth revisiting.

**Whose description wins.** `probe.authoritative` is set only for Claude, whose answer names
plugin skills with a namespace and marks user and project ones. For the others the directory scan
runs first (it knows where a skill lives) and the probe fills in what no directory holds. Codex
reports a `scope` per skill (`repo`, `user`, `system`), carried to the menu as `source`.

The point is that **built-in skills are inside the binary**. `/design`, `/dataviz`,
`/code-review`, `/loop`, `/run` and the rest are backed by no file anywhere, so the filesystem
scan this replaced could only ever offer a hand-written list — one in `skills.lua`, another in
`bin/list-commands.ts` — and both went stale on every CLI release. What is hand-maintained now is
`skill_sources.probe.hide` in the Claude descriptor, a **deny**list of commands that act on the
interactive terminal session (`/color`, `/usage`, `/rename`, ...). The inversion is the whole
gain: a stale allowlist hides a new skill, a stale denylist shows one extra entry. The rest of this
section is about the Claude protocol.

**Measured against claude 2.1.231**, since none of the protocol is documented:

| Question                           | Answer                                                                   |
| ---------------------------------- | ------------------------------------------------------------------------ |
| Cost of the probe                  | None. No turn starts, so no request is made                              |
| Latency / size                     | ~800ms, 67 commands, one ~24KB line                                      |
| Does the CLI enumerate this?       | No `claude` subcommand lists skills; `--help` does not either            |
| `--max-turns 0` as a cheaper probe | Runs the turn anyway — measured at $0.16                                 |
| The `system`/`init` event instead  | Same list under `slash_commands`, but names only, and only mid-turn      |
| Plugin skills                      | Present and namespaced, when the same `--plugin-dir` flags are passed    |
| Disabled installed plugins         | Absent, which the filesystem scan got wrong in the other direction       |
| An unknown `subtype`               | `control_response` with `subtype: "error"`, no enumeration of valid ones |

Three of those rows are why the code looks the way it does.

**The response is checked layer by layer, and every stdout line is tried.** An undocumented
protocol that changes shape should produce no completions rather than a partial list, so a failed
check returns `nil` and the next `/` retries the probe. Reading only the first line would let
anything the CLI decides to print ahead of the answer discard it.

**`--strict-mcp-config` is passed even though the command list is identical without it.** The
process is killed the moment it answers; launching the user's MCP servers only to orphan them a
second later buys nothing.

**`--setting-sources` matches what a chat gets**, via `cli_command_builder.resolve_setting_sources`.
A narrower list on the probe than on the chat would hide project skills the chat can actually run.

The old route was `node dist/bin/list-commands.js`, which scanned `installed_plugins.json` and
each plugin's `skills/` directory. It is gone, and with it `bin/lib/plugin-loader.ts`,
`scripts/build.mjs` and the root `npm run build` step — the root bundle had nothing else in it.
Two behaviours changed with it, both toward what the CLI actually loads: an installed plugin the
user has disabled no longer appears (the scan's `enabledPlugins` check treated an all-disabled map
as "no filter"), and a skill is described by the CLI's own description rather than by a second
frontmatter reader.

## Startup Cost

`setup()` runs eagerly — the lazy.nvim example deliberately has no `cmd`/`event` trigger, because
the RPC server has to be listening and in the instance registry for Claude Code to find this
Neovim at all. So everything `setup()` does is on the user's startup path, and the module tree is
not what costs: measured on a warm cache, requiring every module `setup()` touches is ~9ms of it.
The cost is synchronous I/O.

Two pieces were therefore moved off that path, taking a measured ~32ms `setup()` to ~11ms:

- **Custom slash commands are scanned on first use, not at startup.**
  `custom_commands.scan()` globs `.claude/commands/*.md` for the project, the user, _and_ every
  installed Claude Code plugin, then `readfile`s each one whole — 76 files / ~417KB on one
  developer's machine, ~13ms, and it grows with every plugin installed. `commands.lua` owns the
  trigger now (`ensure_custom_loaded`), fired from `execute()` and `list_all()`, which are the
  only two readers of `M.custom_commands`. A Neovim that never opens a chat never pays it.

  The guard is set **before** the scan, not after, so a scan that finds nothing does not retry:
  `list_all()` is on the completion path and runs per keystroke.

  `:VibingReloadCommands` goes through `commands.reload_custom()` rather than clearing
  `custom_commands.lua`'s cache and re-running the loop itself. Assigning
  `commands.custom_commands = {}` from outside would empty the table while leaving the
  already-loaded flag set, and the commands would never come back.

- **`hook_cleanup.cleanup_stale_dirs()` is deferred to `vim.schedule`.** Hooks only run once a
  request is in flight, so nothing needs the sweep before the UI is up.

A scan moved to first use also reads `vim.fn.getcwd()` at first use, which is the more accurate
cwd for picking up a project's `.claude/commands/` anyway.

### The MCP server's own startup budget is 30 seconds, and the launcher no longer spends it

That is a different clock from `setup()`: it starts when the CLI spawns
`agent-plugin/mcp-server/bin/run.sh` for a turn, and it runs out before the server has said
anything. `run.mjs` sits inside it.

Overrunning it does not look like a failure. The server simply never connects, so
`mcp__plugin_vibing-nvim_vibing-nvim__*` is absent from the model's tool list for the whole
session while the skills and the `nvim-navigator` agent — which come from the same
`--plugin-dir` and need no process — load normally. The model is left to conclude the tools do
not exist. It happened for a full day after #679, and cost half a day to diagnose (#690).

**Nothing about it reaches the user, and that was measured rather than assumed.** A stand-in
plugin whose MCP server writes one line to stderr and then sleeps, loaded with `--plugin-dir` and
driven by the token-free `control_request`/`initialize` probe above, put that line in exactly one
place: `~/Library/Caches/claude-cli-nodejs/<cwd-slug>/mcp-logs-plugin-<plugin>-<server>/*.jsonl`.
Not the CLI's stdout, not its stderr — and buffered even there, appearing only at
`Connection timeout triggered after 30002ms (limit: 30000ms)`, 30s late. So `console.error` in the
launcher is not a channel to anyone. vibing.nvim's own RPC server is: `VIBING_NVIM_RPC_PORT` is
already in the launcher's environment, and `bin/notify-nvim.mjs` writes one `notify` request to it.
Delivery goes through a **detached child**, because the launcher's own event loop is about to be
blocked inside `spawnSync` of the install for exactly as long as the thing being reported.

#### Completeness decides whether to build first, not staleness

`run.mjs` used to rebuild whenever the source fingerprint moved — every first turn after a
`git pull` that touched `src/` — and the rebuild ran inside the deadline. Now:

| `dist/`                            | What happens                                                  |
| ---------------------------------- | ------------------------------------------------------------- |
| a finished build of this source    | launched; nothing else                                        |
| a finished build of _older_ source | launched anyway, and `bin/rebuild.mjs` runs **detached**      |
| no finished build (or none at all) | built first, after saying so over RPC — the one deadline case |

The cost is one turn served by the previous server, which is a narrower window than it sounds:
since #618 the MCP server and the Neovim plugin come from the same checkout, so what is stale is
one commit of `src/`, and the failure mode is a tool behaving as it did one commit ago. Against
the alternative — every tool absent, silently, for the whole session — it is not close.

Two properties in `rebuild.mjs` are what make launching an unexamined stale `dist/` safe, and
neither is optional:

- **`dist/` is replaced, never edited.** The compile writes to `dist.tmp/`, the fingerprint is
  stamped there, and the finished tree is renamed into place. A rebuild killed partway therefore
  leaves the _previous_ build intact instead of a half-written one. This is also what lets the
  fingerprint file's **presence** mean "this was a finished build" and its **contents** mean "of
  which source" — two questions the old in-place build had to conflate, since it deleted the
  fingerprint before it started.
- **One build at a time**, through an `O_EXCL` lock file holding the holder's pid. A lock whose pid
  no longer answers `kill(pid, 0)` is reclaimed once; obeying it forever would strand the stale
  server with nothing to explain it.

The background rebuild also waits ~5s before starting, because the install rewrites
`node_modules` and the server it is rebuilding for was spawned out of that tree moments earlier.
Node resolves an ES module graph eagerly and the server imports nothing dynamically, so the
directory stops mattering once it is loaded — but that load and the package manager's own startup
are the same order of magnitude. Nothing waits on a detached rebuild, so the margin is free.
`VIBING_MCP_REBUILD_GRACE_MS` exists so the launcher tests do not sit through it.

#### Which package manager the self-build runs

`bin/package-manager.mjs` picks pnpm when it runs, and npm otherwise, like `build.sh`. The lockfile
is pnpm's, and npm crashes on a `node_modules` that pnpm laid out: measured with npm 11.20.0,
`npm install` exited 1 with `Cannot read properties of null (reading 'matches')` inside arborist, so
every self-build of a checkout set up with pnpm failed. When `node_modules/.pnpm` exists and pnpm
cannot be run, the build therefore stops with that reason instead of starting npm.

Three differences between the commands are deliberate. pnpm gets `--frozen-lockfile`, because
`pnpm-lock.yaml` is part of the fingerprint and a self-build must not edit the checkout. And pnpm
passes a `--` through to the script, where `tsc` rejects it, so `--outDir` follows `build` directly.

pnpm also gets `--ignore-workspace`, on the version probe too. The root `pnpm-workspace.yaml` has no
`packages` field and the MCP server is not a member. Measured without the flag: pnpm 9 refuses every
command, `--version` included, and pnpm 10.34.11 exits 0 without installing the server's
dependencies, so the compile fails. pnpm 11 and 12 work either way. `build.sh` passes the flag for
the MCP server for the same reason.

The root install in `build.sh` must not get that flag in general: it also drops the `overrides` in
`pnpm-workspace.yaml`, and every pnpm from 9 to 12 then rewrote the root `pnpm-lock.yaml`. Only a
pnpm that cannot read the workspace file at all (9) gets it, together with `--no-lockfile`. That
install takes the root's dev dependencies from `package.json` ranges rather than the lockfile.

#### What the install actually costs

The compile is not the cost and never was — `typescript@7` is the native compiler, and
`npm run build` is 0.19s. The whole budget goes to `npm ci`, and **what it costs is not a
constant**. Measured with npm, before the self-build preferred pnpm, on macOS with node 22,
against the tree as of TypeScript 7:

| `npm ci --silent` under                      | Wall time | CPU   |
| -------------------------------------------- | --------- | ----- |
| a cold cache (right after a dependency bump) | 7m 01s    | 0%    |
| a warm cache, registry slow                  | 31.1s     | 9%    |
| a warm cache, registry responsive            | ~1.5s     | ~200% |

The spread is npm's registry chatter — an audit request, a funding request, and metadata
revalidation, none of which say anything about whether the install worked. The 31.1s and the
~1.5s rows are the _same command on the same tree_, hours apart; the flags were A/B'd against
each other within that slow window (`--prefer-offline` alone 5.0s, `--no-audit --no-fund` alone
1.3s) and again later, when plain `npm ci` had become as fast as the flagged form.

So the offline-first flags do not remove a fixed 31s. What they remove is **the dependency on
registry latency inside a deadline that cannot absorb it**. The flags stay even though the usual
path no longer runs under the deadline, because the one path that still does — a tree with nothing
runnable in `dist/` — needs every second.

**A cold cache is the case flags do not fix**, and it is the one that caused #690 (#679 bumped
typescript, vitest and @types/node together, so the next launch had to fetch everything). 7 minutes
is so far past 30s that every turn's build was killed partway, leaving a half-installed
`node_modules` and no fingerprint — so the next turn started from the same place and was killed
again, forever, until someone ran `./build.sh` by hand. That loop is what the background rebuild
ends: it is under no deadline, so it finishes, and the session it started in keeps its tools
throughout. `./build.sh` remains the way to do it deliberately — the same install with no deadline,
stamping the fingerprint through `bin/write-fingerprint.mjs`. Run it after a dependency bump.

`tests/mcp-server-launcher.test.mjs` runs the real launcher against fake package managers, so
it asserts on what the launcher did — the argv it passed, which build it launched, how long it
took to get there, and what it sent to a stand-in RPC server — rather than on the text of the file.
