# Configuration Reference

Complete reference for every `require("vibing").setup()` option. Defaults shown below match
`lua/vibing/config.lua`.

This is a breaking configuration redesign. The public entry point remains a Lua `setup()` table.
Objects merge recursively; lists replace rather than append (including `{}`). Unknown keys,
removed keys, invalid types and unsupported agent options fail before replacing the current
configuration. Permission tool names and chat frontmatter stay unchanged. New chats omit the
unused `mode` metadata; existing valid `mode` values can still be read and inherited.

`ai.chat` selects the conversation agent/model/effort. `ai.helpers` selects title generation,
summaries and background chat search. Its omitted `agent` inherits the chat agent; its omitted
model uses the chosen agent's helper default (Claude: `haiku`; others: the CLI default).
Chat models default to `sonnet` on Claude and the CLI default on other agents. Explicit chat
models never become helper defaults. Chat search still has its restricted search tools;
title generation and summaries retain their tool-free execution.

`ui.usage.enabled` controls metrics display independently of `chat.context.warn_tokens` and
`chat.context.cache_ttl_sec`. Set either context threshold to `0` to turn off that warning.
Agent `env` applies to conversations and helpers. Frontmatter `env` applies only to conversations.
Protected harness environment variables cannot be overwritten.

## Table of Contents

- [Defaults at a Glance](#defaults-at-a-glance)
- [Chat Agent](#chat-agent)
- [Agent Options](#agent-options)
- [AI and Automation](#ai-and-automation)
- [Chat](#chat)
- [UI](#ui)
- [Keymaps](#keymaps)
- [Diff](#diff)
- [Permissions](#permissions)
- [Granular Permission Rules](#granular-permission-rules)
- [MCP](#mcp)
- [Node.js Executable](#nodejs-executable)
- [Language](#language)
- [Project System Prompt](#project-system-prompt)
- [Debugger (nvim-dap)](#debugger-nvim-dap)
- [Sidebar Marks (pile.nvim)](#sidebar-marks-pilenvim)
- [Daily Summary](#daily-summary)

## Defaults at a Glance

```lua
require("vibing").setup({
  ai = {
    agents = {
      claude = {
        env = {},
        extensions = {
          background_wait_sec = 3600,
          git_instructions = false,
        },
        mcp = {
          inherit_cli_servers = true,
        },
        process = "oneshot",
        settings = {
          sources = { "user", "project", "local" },
        },
      },
      codex = {
        env = {},
        extensions = {
          allow_tracked_profile = false,
          approval_policy = "",
          auto_approve = false,
          auto_approve_ask = {},
          profile_file = ".vibing/codex-permissions.toml",
          provider_notice = true,
        },
        mcp = {},
        process = "oneshot",
        settings = {},
      },
      copilot = {
        env = {},
        extensions = {},
        mcp = {},
        process = "oneshot",
        settings = {},
      },
      grok = {
        env = {},
        extensions = {},
        mcp = {},
        process = "oneshot",
        settings = {},
      },
    },
    chat = {
      agent = "claude",
      effort = "default",
    },
    helpers = {
      effort = "low",
    },
    profiles = {},
  },
  automation = {
    limits = {
      continue_prompt = "Continue from where you left off.",
      fallback_delay_sec = 300,
      grace_sec = 10,
      queue = {
        enabled = true,
        max_retries = 3,
      },
      resume = {
        enabled = false,
        max_retries = 1,
      },
    },
    orchestration = {
      max_concurrent = 0,
      max_concurrent_subagents = 0,
      worker_defaults = {},
      notifications = {
        enabled = false,
        max_round_trips = 8,
        max_wakes = 50,
      },
    },
    projects = {
      max_parallel = 3, -- Tasks one :VibingProject runs at the same time
    },
  },
  chat = {
    context = {
      auto_include = true,
      cache_ttl_sec = 3300,
      compaction = {
        enabled = false,
        threshold_tokens = 200000,
      },
      warn_tokens = 150000,
    },
    daily_summary = {
      file_finder_strategy = "auto",
      search_dirs = {},
    },
    frontmatter = {
      cycle = {},
    },
    handoff_state = {
      enabled = false,
    },
    storage = {
      location = "project",
      path = "/Users/t002451/.local/share/nvim/vibing/chats",
    },
  },
  integrations = {
    dap = {
      auto_analyze_on_breakpoint = false,
      auto_analyze_on_error = true,
      enabled = false,
    },
    nvim = {
      enabled = true,
      port = 9876,
    },
    pile = {
      enabled = true,
    },
    plugins = {
      extra = {},
      project_dir = ".vibing/plugins",
      self = true,
    },
  },
  keymaps = {
    add_context = "<C-a>",
    cancel = "<C-c>",
    cycle_enum_next = "]v",
    cycle_enum_prev = "[v",
    open_diff = "gd",
    open_file = "gf",
    open_url = "gx",
    send = "<CR>",
  },
  permissions = {
    allow = { "Read", "Edit", "Write", "Glob", "Grep", "Skill", "StructuredOutput" },
    approval_wait_sec = 900,
    ask = {},
    default_deny_rules = true,
    delegated_approval = false,
    deny = { "Bash" },
    mode = "acceptEdits",
    rules = {},
    trust_background_jobs = false,
  },
  ui = {
    diff = {
      fill_char = "╱",
      highlights = true,
      layout = "split",
    },
    fold = {
      enabled = true,
    },
    gradient = {
      colors = { "#cc3300", "#fffe00" },
      enabled = true,
      interval_ms = 100,
      waiting_color = "#3fa9f5",
    },
    subagents = {
      show_output = false,
      show_prefix = false,
    },
    tools = {
      markers = {
        Task = "▶",
        default = "⏺",
      },
      results = "compact",
    },
    usage = {
      enabled = true,
    },
    window = {
      border = "rounded",
      position = "current",
      width = 0.4,
    },
    wrap = "on",
  },
})
```

## Chat Agent

```lua
ai = { chat = { agent = "claude" } }, -- Global backend adapter
-- "claude":  Claude CLI      (claude -p --output-format stream-json)
-- "codex":   Codex CLI       (codex exec --json)
-- "copilot": Copilot CLI     (copilot -p --output-format json)
-- "grok":    Grok Build CLI  (grok --single=... --output-format streaming-json)
-- Overridable per-chat via the "agent" frontmatter field
```

Backends are not feature-equivalent. `AskUserQuestion`'s choice-list UI is available on Claude and
Codex 0.153 or later. Every
backend honours `permissions.mode`, the `ask` list and the Tool Approval UI, but each one reaches
them differently: `copilot` through a generated plugin loaded per run with `--plugin-dir` (written
to `.vibing/copilot-plugin-<instance>/`; your own `~/.copilot/` is never modified), and `grok` only inside a
git repository — see [Agent Options](#agent-options).

## Agent Options

Options that belong to one backend live under `ai.agents.<id>`. The fields, their defaults and
their validation are declared next to the backend itself (`config_fields` in
`lua/vibing/core/constants/agents.lua`), so adding a backend adds its options here without a
change to `config.lua`. Copilot declares none.

```lua
ai = {
  agents = {
    claude = {
      process = "duplex",
      extensions = {
        background_wait_sec = 3600,
      },
    },
    codex = {
      process = "oneshot",
      chat_model = "gpt-6-sol",
      helper_model = "gpt-6-luna",
      extensions = {
        approval_policy = "",
        auto_approve = false,
        auto_approve_ask = {},
        profile_file = ".vibing/codex-permissions.toml",
        allow_tracked_profile = false,
        provider_notice = true,
      },
    },
  },
},
```

All agents accept `path`, `process`, `chat_model`, `helper_model`, `env`, `settings`, `mcp` and
`extensions`.
Omit `path` to locate the executable on PATH. An explicit missing path fails; it never falls
back to another executable. Grok additionally verifies the official xAI Grok Build CLI.
`process = "duplex"` is supported by Claude, Codex, Grok and Pi; other agents reject it.
Only Claude supports `settings.sources` and `mcp.inherit_cli_servers`; explicitly configuring
these on another agent is an error. Native flags belong in `extensions`.

`chat_model` and `helper_model` set the defaults a chat or utility call starts with on that
backend. They matter when a chat selects a backend other than `ai.chat.agent` — the frontmatter
`agent:` field or `/agent` — because `ai.chat.model` deliberately does not follow the chat across
backends. Unset, the backend's own default applies: Claude's are `sonnet` / `haiku`, and the
others leave the choice to the CLI. Changing a chat's `agent:` — by hand or with `]v` —
rewrites its `model:` to the new backend's default; a `model:` you edit afterwards is kept
until the agent changes again. `ai.chat.model` / `ai.helpers.model` still apply to the
configured agent. A chat written for another backend (`nvim_chat_create`'s `agent` without
`model`) gets that backend's default as its `model:`.

Old option locations are rejected with a migration hint. See
[the migration map](configuration-redesign.md#旧設定からの対応表).

**Permission rules need a git repository.** Grok discovers the PreToolUse hook vibing.nvim installs
(`<cwd>/.grok/hooks/`) only inside a git repo. Outside one the hook is written and never read, so
`permissions.rules`, the `ask` list and the Tool Approval UI silently do nothing — vibing.nvim
warns once per working directory when it detects this. This applies to **both** transports: the
resident one honours the same file, verified against grok 1.0.50.

### Pi: the one backend with no gate of its own

Every other backend has its own approval mechanism and vibing.nvim's rules are an extra layer over
it. Pi has none — its own documentation says it "does not ask for approval before every tool call",
and print/JSON/RPC modes cannot show even its trust prompt. So on Pi the vibing.nvim layer is the
only one, and it is delivered differently: Pi exposes no external-process hook, only in-process
TypeScript handlers, so the gate is an extension (`pi-extension/`) that `./build.sh` compiles and
`cli_command_builder` loads with `--extension`.

The extension does not decide anything itself. It spawns the same `bin/hooks/pre-tool-use.sh` every
other backend uses and reads its exit code under the `claude` dialect, so there is one
implementation of what a permission decision means. Verified against Pi 0.87.1: a `deny` reaches
the model as the tool result verbatim, an `allow` runs the tool, and an unreachable RPC server
blocks every call.

**A missing bundle degrades rather than running ungated.** `cli_adapter` warns and carries on when
a transport fails to install, which is the right trade where the CLI still has its own gate. Here
it would mean `bash` with the user's `permissions.deny` silently inert, so
`pi_command_builder.permission_args` restricts the run to `--tools read,grep,find,ls` and says so
once. `bypassPermissions` is exempt — there the user has said "do not gate me", so no configured
rule is being skipped; what the warning mentions instead is the lost git-snapshot baseline.

**`plan` is expressed by taking the tools away**, for the same reason: Pi has no plan mode, and a
mode whose label promises no changes has to actually prevent them. The plan allowlist is
`read,grep,find,ls,web_fetch,web_search` — wider than the degraded one above, deliberately. Plan is
"change nothing", not "look nothing up", and a plan written without being able to open the linked
issue is the worse failure. The degraded list stays narrow because there nothing is checking the
calls at all, and `read` plus an outbound URL is an exfiltration channel that `read` alone is not.

**Model selection belongs to Pi, and `ai.agents.pi.extensions.provider` is what makes it predictable.** Pi
resolves `--model` as a _fuzzy pattern_ over every model it knows, and it knows a large built-in
cloud catalogue on top of your `~/.pi/agent/models.json`. Measured on Pi 0.87.1, with both local
models in models.json:

| `provider`  | `model:`                 | What Pi does                                                                          |
| ----------- | ------------------------ | ------------------------------------------------------------------------------------- |
| unset       | `qwen`                   | resolves to a **cloudflare-ai-gateway** model; the turn fails with "No API key found" |
| unset       | an id matching nothing   | hard error, `Model "..." not found`                                                   |
| `mlx-local` | `qwen`                   | the local `mlx-community/Qwen3.6-27B-4bit`                                            |
| `mlx-local` | an id not in models.json | warns, then **passes the id through verbatim** as a custom model id                   |

So naming the provider is not about pinning an id that also exists upstream — it is what stops a
short `model:` selecting a cloud model you are not logged into. The last row is the useful one: with
the provider pinned, any id your endpoint can serve works from `model:` alone, with no models.json
edit. That is what makes `mlx_lm.server` practical, since it loads the model named in each request
and swaps when the name changes (one resident at a time), so one server serves every model and
needs no `--model` at startup.

A typo is therefore visible in two places: the warning Pi prints, and the model reported in the chat
footer, which the decoder emits from the stream for exactly that reason.

**The config directory is `ai.agents.pi.extensions.agent_dir`, and the minimum Pi is 1.2.0.** Pi
resolves its directory from `--agent-dir <dir>`, else the `PI_CODING_AGENT_DIR` environment
variable, else `~/.pi/agent`. vibing.nvim never passes the flag — the minimum version does not
implement it — and instead delivers a non-empty setting as `PI_CODING_AGENT_DIR` to the child, on
every request, including lightweight/helper calls, so that `auth.json` and `models.json` are the
same files for the chat and for title generation. The value is absolute: `~` is expanded and a
relative setting is resolved against Neovim's current directory, because Pi would resolve its own
relative value against the chat's cwd. The directory holds `settings.json`, `models.json`,
`auth.json` and sessions, so pointing vibing.nvim at a different directory separates its login and
session history from the terminal `pi` you run yourself; child processes inherit the variable. A
non-empty setting whose directory does not exist warns once and still starts Pi. The `/skill:` menu
reads `<resolved directory>/skills`.

The RPC protocol vibing.nvim speaks needs **Pi 1.2.0 or newer**. A measured older version fails the
request with the found version, the minimum and the upgrade address (`https://pi.dev`); a version
that cannot be measured is allowed. A rejected version is dropped from the per-binary cache, so the
next request measures again and an in-place upgrade takes effect without restarting Neovim. The same
1.2.0 gate decides whether `--no-mcp` is available.

**Resident RPC by default.** Pi chats run `pi --mode rpc` and reuse one process for
successive prompts. `get_state` supplies the session id; `prompt` responses acknowledge a run,
and `agent_settled` completes it after tools and retries. `abort` cancels an active run while
keeping the session usable. Model, provider and other argv changes replace the process and resume
the same session. Lightweight and subagent calls use JSON oneshot mode.

**MCP is supported by Pi 1.2.0.** This backend does not automatically translate Claude plugin
manifests into Pi MCP configuration. Configure servers through Pi's own `mcp.json`; its tool calls
pass through the permission extension. No MCP bridge package is required by this backend.
Plan mode and a missing permission bridge pass `--no-mcp`, because Pi's `--tools` allowlist
otherwise keeps MCP tools enabled. Lightweight calls also disable MCP.
No approval wait floor has been measured for Pi, so approvals keep the kill-and-retry route.

### Pi: web tools, todo and subagents come from pi-vibing-tools

Pi's built-in set is `bash`, `read`, `write`, `edit`, `ls`, `grep`, `find` and nothing else — there
is no web tool, no todo list and no subagent of any kind. Those four now live in a separate Pi
package, [`pi-vibing-tools`](https://github.com/shabaraba/pi-vibing-tools), which vibing.nvim no
longer bundles:

```sh
pi install git:github.com/shabaraba/pi-vibing-tools@v0.1.0
```

or a pinned entry in Pi's `settings.json` `packages` array. The package registers `web_fetch`,
`web_search`, `todo_write` and `task`, spelled and shaped like claude's so your existing
`WebFetch(...)`, `WebSearch(...)`, `TodoWrite` and `Task` rules apply unchanged. Neither web tool is
in `DEFAULT_ALLOWED_TOOLS`, because both are external communication. The package is loaded like any
other user extension, so its tools pass through the same `tool_call` gate.

This is a **breaking change** for Pi users: without the package a Pi chat has no web tools, no todo
list and no subagent. `grep`, `find` and `ls` are still built in; they are enabled through Pi's own
`defaultTools` setting (see below), not by vibing.nvim.

The retired `ai.agents.pi.extensions.subagents` key is accepted and ignored for one release, with a
warning naming the package. The old `ai.agents.pi.extensions.web_search` key behaves the same way:
the provider now travels as the `PI_VIBING_WEB_SEARCH` environment variable (for example
`ai.agents.pi.env = { PI_VIBING_WEB_SEARCH = "brave" }`), which the package reads.

**`web_search` needs a real search API**, because claude's and codex's are **server-side** — the
search happens inside the inference API and the CLI only asks for it. An OpenAI-compatible local
endpoint has no such facility. There is no keyless option worth shipping either: measured on
2026-09-24, DuckDuckGo's HTML endpoints answer `202` with an anomaly page to a non-browser client
and Mojeek answers `403`, so a scraper would be a feature that is already broken. So set one of
these credentials:

| Credential             | `PI_VIBING_WEB_SEARCH` | Notes                                    |
| ---------------------- | ---------------------- | ---------------------------------------- |
| `BRAVE_SEARCH_API_KEY` | `"brave"`              | Free tier; a plain web index             |
| `TAVILY_API_KEY`       | `"tavily"`             | Free tier; summarisation-oriented        |
| `SEARXNG_URL`          | `"searxng"`            | Self-hosted; needs `format=json` enabled |

`PI_VIBING_WEB_SEARCH` defaults to `auto`, which uses whichever credential is present in that
order; set it only to choose the provider or to turn the tool off.

With no credential the tool is **not registered at all** rather than registered and always failing: an
absent tool is a fact the model can plan around, while one that errors on every call gets retried.
`allowed_domains` / `blocked_domains` are applied in the package rather than passed through,
because only one of the three providers takes them and a rule has to mean the same thing whichever
is configured. The credential stays in your environment; only the provider name travels to the
package.

### Pi: the rest of the tool surface

Pi starts with `read`, `bash`, `edit` and `write` active; `grep`, `find` and `ls` are built in but
inactive (measured on Pi 0.87.1 and 1.9.0). Which of them start active is now Pi's own `defaultTools`
setting, not vibing.nvim's. What vibing.nvim still contributes to a Pi run:

| Tool / feature    | How it works                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| ----------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| vibing-nvim MCP   | Registered per session with `pi.registerMcpServer` (Pi 1.2.0+); `~/.pi/agent/mcp.json` is never written. Off with `ai.agents.pi.mcp.enabled = false`. Tools are declared `direct` (`ai.agents.pi.extensions.mcp_exposure`): Pi's own default, `codemode`, declares none, and on 1.9.0 the model first tried to script `tools.nvim_list_windows` and failed (measured). `direct` called it on the first try but added about 10k tokens of context per request; `deferred` and `codemode` are the cheaper options, unmeasured. |
| Skills            | Each resolved plugin's `skills/` plus `ai.agents.pi.extensions.skills` (a list of directories) via `--skill`.                                                                                                                                                                                                                                                                                                                                                                                                                |
| Extension dialogs | `select` / `confirm` / `input` / `editor` requests are answered with `vim.ui`; dismissing answers `cancelled`.                                                                                                                                                                                                                                                                                                                                                                                                               |
| System prompt     | `--append-system-prompt`: worktree rule, background-job policy, question protocol, `nvim_*` guidance only when the MCP server is registered.                                                                                                                                                                                                                                                                                                                                                                                 |

**Provider, model, compaction, `defaultTools` and skills are Pi's.** A minimal
`~/.pi/agent/settings.json`:

```json
{
  "defaultTools": ["read", "bash", "edit", "write", "grep", "find", "ls"],
  "compaction": { "enabled": true }
}
```

`models.json` supplies each model's `contextWindow`, which is what Pi's compaction triggers against
(`contextWindow - reserveTokens`). vibing.nvim's `chat.context.compaction` is not applied to Pi; see
[Automatic compaction](#automatic-compaction).

`--no-mcp` is sent only to a Pi that has an MCP client (1.2.0+, the same minimum that admits any
request at all), so the version is measured once per binary with `pi --version` (`pi_version.lua`);
an unmeasurable version is treated as current.

Not measured: whether Pi hands a stdio MCP server the whole environment (the extension passes the
`VIBING_*` binding variables explicitly), and whether `nvim_*` calls reach the editor end to end.

### Pi: the gate's contract with other extensions

The bridge is vibing.nvim's extension, but Pi loads the user's own extensions beside it and they
share one `tool_call` pipeline. The contract has four parts:

- **The tool names vibing.nvim's rules apply to are** `bash`, `powershell`, `read`, `edit`,
  `write`, `grep`, `find`, `ls`, `web_fetch`, `web_search`, `todo_write` and `task`
  (`pi_tool_vocabulary.lua`). The last four are not Pi built-ins: they arrive with the optional
  `pi-vibing-tools` package, and the vocabulary keeps mapping them so the user's rules still judge
  them when it is installed. `powershell` is judged as `Bash`; `find` and `ls` as `Glob`. A tool
  registered under any other name matches no built-in rule and asks.
- **An approved call's input is frozen.** CLI-provided extensions load before the user's
  (`--extension` first, then the enabled set), so vibing.nvim's `tool_call` handler runs first and
  deep-freezes `event.input` once it lets a call through. A later handler that mutates it throws,
  and Pi blocks a call whose `tool_call` handler throws. Freezing breaks no ordinary call: Pi
  validates tool arguments into a fresh clone before `tool_call`, and none of its built-in tools
  write to that object afterwards.
- **An input that does not name what it acts on is asked about, not allowed.** A user's extension
  can replace a built-in tool by registering the same name, with any input shape. A
  `bash`/`powershell` call with no string `command`, or a `read`/`edit`/`write` call with no path,
  resolves to `ask` ahead of `permissions.allow`, an always-allowed `Read` and the `auto` /
  `acceptEdits` modes. `permissions.deny` entries still refuse it, and a session grant releases it —
  including the one the answer to this ask writes. `bypassPermissions` remains the deliberate
  exception, as everywhere else.
- **Environment published to extensions and to child processes.** `pi_command_builder.apply_env`
  sets `VIBING_PI_HOOK_SCRIPT` and `VIBING_PI_HOOK_TIMEOUT_SEC` for the gate itself, and
  `VIBING_PI_BRIDGE` (the absolute path of this extension's bundle, the same path passed to
  `--extension`) plus `VIBING_PI_BIN` (the resolved `pi` executable) for anything that starts
  another Pi. `pi-vibing-tools`'s `task` tool is the consumer: it starts its subagent with
  `--extension "$VIBING_PI_BRIDGE"` and sets `VIBING_PI_SUBAGENT=1`, and the bridge skips its own
  MCP registration in that child because the parent already registered the servers.

**A child `pi` started without `--extension "$VIBING_PI_BRIDGE"` runs outside the gate.** Nothing
then checks its tool calls, so its `bash` and writing tools run with `permissions.deny` and the
bundled destructive-command rules inert. An extension that spawns Pi must pass the flag and the
variable on.

### Grok's resident transport

`ai.agents.grok.process = "duplex"` runs `grok agent stdio`, which speaks Agent Client Protocol
JSON-RPC instead of printing a stream and exiting. It is not only a performance setting — it is the
only grok transport that reaches vibing.nvim's own MCP tools, and therefore the only one where the
`nvim_*` tools, the choice-list prompt (`nvim_ask_user_question`), Code Tour and the orchestration
tools work at all. `grok --single` rejects `--plugin-dir`, and the servers travel in the protocol's
`session/new`.

Three things differ from the other backends' duplex, all measured rather than assumed:

- **A turn ends on the reply to its own `session/prompt`**, not on a notification. The correlation
  is the JSON-RPC request id, so grok cannot suffer the "whose turn just ended?" ambiguity that
  claude's resident transport needs a guard for.
- **Cancelling retires the process.** After a `session/cancel` grok answers the in-flight prompt in
  about 2ms, but a prompt sent 16ms later got no reply for 65 seconds, while one sent 8 seconds
  later completed normally. Rather than sleeping for a length nothing measured, vibing.nvim spends
  one respawn on the next message — which is what cancelling cost before this transport existed. A
  turn grok cancelled for its _own_ reasons (a rejected approval) keeps its process, because that
  case is measurably reusable.
- **`--permission-mode` is not passed**, because `grok agent` does not accept it. The gate there is
  the project hook plus grok's own `session/request_permission`, which vibing.nvim answers with the
  single-use option — the hook has already decided by then, and when it denies, grok never asks.

## AI and Automation

```lua
ai = {
  chat = {
    model = "sonnet",
    effort = "default",
  },
  helpers = {
    model = "haiku",
    effort = "low",
  },
  agents = {
    claude = {
      settings = {
        sources = { "user", "project", "local" },
      },
      mcp = {
        inherit_cli_servers = true,
      },
      extensions = {
        git_instructions = false,
      },
      env = {},
    },
  },
},
ui = {
  subagents = {
    show_output = false,
    show_prefix = false,
  },
  usage = {
    enabled = true,
  },
},
automation = {
  stall = { timeout_sec = 600 }, -- Resident CLI inactivity; 0 disables recovery.
  limits = {
    resume = {
      enabled = false,
      max_retries = 1,
    },
    continue_prompt = "Continue from where you left off.",
    fallback_delay_sec = 300,
    grace_sec = 10,
  },
  orchestration = {
    notifications = { -- Tell a chat when a chat it messaged finishes responding
      enabled = false, -- Opt-in: the notification arrives as a new turn, so it spends
      -- tokens with nobody watching. This governs the WATCHDOG only —
      -- the volunteered "that chat stopped, go and read it" for a chat
      -- that stopped normally. A chat that stopped on a question, a
      -- tool-approval prompt, or an error is reported to whoever
      -- messaged it whatever this is set to: those three kill the turn,
      -- so the chat cannot report for itself, and it will not run again
      -- until someone acts on it
      max_round_trips = 8, -- Notifications delivered between one pair of chats without a
      -- manual <CR>. A→B→A→B is legitimate (B asks, A answers), so the
      -- chain is bounded by count rather than refused as a cycle. The
      -- pair is undirected, so a worker's question and the answer to it
      -- spend two of these, while an orchestrator waking on a worker's
      -- completion spends one
      max_wakes = 50, -- Whole-tree budget: notifications delivered without a manual <CR>,
      -- counted across the editor. A last resort for shapes that spread
      -- over many pairs and so stay under the limit above — an unbounded
      -- fan reaches it, and so does a long enough cycle (a 3-chat one is
      -- caught by max_round_trips first, at these defaults)
    },
    max_concurrent = 0,
    max_concurrent_subagents = 0,
  },
},
permissions = {
  delegated_approval = false,
},
chat = {
  context = {
    warn_tokens = 150000,
    compaction = {
      enabled = false,
      threshold_tokens = 200000,
      focus = nil,
    },
  },
},
integrations = {
  plugins = { -- Claude Code plugins loaded for the session with --plugin-dir
    -- (claude) or as -c overrides (codex). See "Plugin Directories".
    self = true, -- vibing.nvim's own agent-plugin/ — the nvim_* MCP tools and
    -- every bundled skill. Turning this off removes all of them;
    -- it is a debugging escape hatch, not a normal setting.
    project_dir = ".vibing/plugins",
    -- Directories under this (relative to the project) are each
    -- loaded as a plugin. false disables the whole convention.
    extra = {}, -- Additional paths: absolute, ~-relative, or relative to the
    -- request's working directory.
  },
},
```

### Plugin Directories

vibing.nvim does not install anything into Claude Code's global state. Its own `agent-plugin/`
— the `vibing-nvim` MCP server, the bundled skills, the `nvim-navigator` subagent — is handed to
the CLI per request with `--plugin-dir`, which loads a plugin for that session only. So the MCP
server is always the one belonging to the checkout that spawned it, worktrees included, and there
is no install, update or uninstall step to keep in sync.

The same flag carries your own project plugins. A directory under `.vibing/plugins/` that
contains a `.claude-plugin/plugin.json` is loaded for chats in that project:

```text
.vibing/plugins/
├── _template/                      # inactive skeleton, written on the first chat
└── my-tooling/
    ├── .claude-plugin/plugin.json  # { "name": "my-tooling", ... }
    ├── skills/
    │   └── deploy/SKILL.md         # offered as `my-tooling:deploy` in the `/` picker
    └── agents/
        └── reviewer.md             # offered as a subagent
```

`:VibingCreatePlugin my-tooling` writes that skeleton and opens its example skill. Without an
argument it prompts for the name. Names are lowercase letters, digits, `-` and `_`, because a
skill is namespaced as `<plugin>:<skill>` and the directory is passed to a shell-invoked CLI.

The directory is created on the first chat in a project, holding `_template/` alone. That is a
complete plugin, kept inactive because **a directory whose name starts with `_` is skipped**: an
example skill that loaded by default would spend prompt tokens in every request of every project
and sit in the `/` picker. Copy it to a plain name, or use the command, to turn it on.

The same rule parks a plugin you are not using: rename `my-tooling` to `_my-tooling` and it stops
loading without being deleted. Parked directories are skipped silently — unlike a broken manifest,
they are inactive on purpose.

Claude Code also honours `commands/` and `hooks/` inside a plugin. They work; they just do not
appear in vibing.nvim's `/` completion, which lists skills and subagents.

Run `:VibingReloadCommands` after adding, removing or fixing one — resolution is cached per
working directory, and that command is what drops the cache. `:VibingCreatePlugin` drops it for
you.

**Order matters, and it is `self` → `project_dir` → `extra`.** When two directories declare the
same plugin name the CLI keeps the first and ignores the rest, so a project plugin cannot shadow
vibing.nvim's own by taking its name.

**Worktrees read both locations.** `.vibing/` is git-ignored, so a worktree checkout usually has
no `.vibing/plugins` of its own. A chat whose `working_dir` is a worktree gets the worktree's
plugins _and_ the root's, with the worktree winning where both declare the same plugin name —
so a worktree can add or override a plugin without losing the rest.

**A broken plugin is reported.** `--plugin-dir` ignores a directory with no manifest, an
unparseable manifest or a nonexistent path in complete silence, which makes "I put it there and
nothing happened" impossible to diagnose. vibing.nvim checks first and warns once per working
directory instead.

**Lightweight calls get none of this.** Title generation, `/summarize` and the daily summary run
with no tools and no project config; loading plugins there would only spend prompt tokens on
skill descriptions nothing can invoke.

**Codex gets the same plugins, minus subagents.** The Codex CLI has no `--plugin-dir`; its plugins
are installed globally with `codex plugin add`, which is what this convention exists to avoid. So
for a codex chat vibing.nvim reads each resolved plugin itself and passes the two halves that
codex can take per run: every `mcpServers` entry becomes a `-c mcp_servers.<name>.*` override
(pre-approved at codex's own gate, because headless `codex exec` cancels an MCP call it would
have prompted for; vibing.nvim's permission hook still decides), and every `skills/<name>/SKILL.md`
is listed for the model in `-c developer_instructions` with its path, in the same shape codex
uses for its own skills. Codex normalizes a hyphenated server label to underscores when it builds
tool names, so the bundled server's tools reach the model — and its own PreToolUse hook — as
`mcp__vibing_nvim__<tool>`; `codex_tool_vocabulary` restores the canonical `mcp__vibing-nvim__<tool>`
spelling before the shared permission check runs. Codex's own `.agents/skills` discovery is
unaffected. `agents/` has no codex equivalent and is not passed.
A server whose name contains `.` or a space cannot be expressed on the codex command line and is
skipped with a warning. One more cost: a `developer_instructions` you set in codex's own
`config.toml` is replaced for vibing.nvim chats, since codex offers no additive form.

> **Trust.** A plugin may declare `mcpServers`, so `.vibing/plugins/` in a repository you cloned
> can start a process on your machine on the first message you send. This is a stronger thing
> than the instructions an unreviewed `.claude/skills/` can inject, and it is the reason Claude
> Code gates a project's own `.mcp.json` behind approval. vibing.nvim reads the directory by
> default anyway, on convenience grounds — set `project_dir = false` for repositories you do not
> trust.

### Excluding User MCP Servers

`ai.agents.claude.mcp.inherit_cli_servers = false` keeps an ordinary turn down to the MCP servers vibing.nvim
brought itself:

```lua
ai = {
  agents = {
    claude = {
      mcp = {
        inherit_cli_servers = false,
      },
    },
  },
},
```

The reason it is not the default, and the reason it is one switch rather than a per-server list,
is `--setting-sources user,project,local`: that flag is what makes your own `.claude/commands/`,
skills and subagents work inside a chat, and every MCP server in `~/.claude.json` rides along with
them. The CLI's only counter-switch is `--strict-mcp-config`, which is **all-or-nothing** — it
drops the servers a `--plugin-dir` plugin declares too. So the option is a pair: the strict flag
plus an explicit `--mcp-config` re-registering what each loaded plugin declares.

What that costs and saves, measured against claude 2.1.231 in an environment with 23 registered
servers (9 local stdio, 14 `claude.ai` connectors), one identical one-line prompt per run:

| run                                             | tools | of which MCP | prompt tokens |
| ----------------------------------------------- | ----: | -----------: | ------------: |
| default                                         |   204 |          171 |        46,277 |
| `--strict-mcp-config` alone (drops vibing-nvim) |    30 |            0 |        42,323 |
| `inherit_cli_servers = false`                   |    72 |           42 |        43,293 |

**~3k prompt tokens a turn, about 6%.** Small, because Tool Search (on by default from Claude
4.5) defers the schemas: what survives in the prompt is a bare name per tool, roughly 23 tokens.
The startup cost does not move either — the servers connect in the background, `duration_ms` was
~2s in all three runs.

With Tool Search off (`ENABLE_TOOL_SEARCH=0`) the same two runs are 241,510 and 73,344 prompt
tokens: **168k tokens, 70%.** That is the case this option is really for.

Three consequences worth knowing before switching it on:

- **Project `.mcp.json` and local-scope servers go too**, not just the user-scope ones —
  `--strict-mcp-config` does not distinguish. An external server you want to keep can be declared
  in `.vibing/plugins/<name>/.claude-plugin/plugin.json` under `mcpServers`, which is re-registered
  along with vibing.nvim's own.
- **The tool prefix changes** from `mcp__plugin_vibing-nvim_vibing-nvim__<tool>` to the plain
  `mcp__vibing-nvim__<tool>`. Both are already permitted and both are named in the system prompt,
  so nothing has to be reconfigured — but a hand-written permission rule naming only the plugin
  form stops matching.
- **Claude only.** Codex has no per-run switch narrower than `--ignore-user-config`, which also
  drops `model_provider` (lightweight calls copy that provider back; see below); copilot and grok
  have none at all for ordinary turns. Lightweight calls on every backend already load no MCP
  servers (`handbook/architecture/lightweight-calls.md`).

### Codex Provider Notice

Only applies to the Codex backend. Codex's lightweight calls (chat title generation, `/summarize`,
daily summary) run with `--ignore-user-config`, which is what keeps them out of your MCP servers.
That flag also drops `model_provider`. The call copies your top-level provider, its
`[model_providers.<id>]` definition, and your configured `model` (unless a helper model is
already being passed) back onto the command, so a custom or local provider stays in effect.

The copy reads `$CODEX_HOME/config.toml` directly and takes the provider whole or not at all. It
copies nothing when the file is unreadable, when the provider id or one of its keys cannot be
written as a `-c` key, when one of its values spans several lines, when the provider carries
`experimental_bearer_token` (a secret on the command line is readable through `ps`; use
`env_key`), or when the file sets a legacy `profile`. Those calls would otherwise go to the default
OpenAI endpoint while ordinary chat still uses yours. That is unexpected billing for some and an
unexplained 401 for anyone on a local provider.

With this on, that fallback is the first lightweight Codex call of a Neovim session that did not
carry `model_provider=`. It runs `codex doctor --json` in the background to ask Codex which
provider is actually configured, and warns once if it is not `openai`. Nothing waits for the
probe, and if Codex cannot answer, nothing is said — a warning that cannot be trusted is worse
than none, because its silence reads as "you are fine".

**Why this one defaults to on** while `ui.subagents.show_output` and `automation.limits.resume` default to off: those
two spend tokens unattended, so the safe default is silence. This one spends none and exists to
stop a change happening behind your back — off by default, it would fail at exactly the job it has.

Turn it off if you would rather Neovim never spawn the extra process. `codex doctor` has no flag to
run a single check, so the probe also makes one reachability request to the active provider's
endpoint. That is also why an unreachable local provider gets its warning late: the probe waits out
its 10-second timeout first.

### Token Usage

When `ui.usage.enabled` is true, every Claude and Codex turn ends with a section naming what
it cost, alongside
`### Modified Files`. Claude exposes the request-level split:

```markdown
### Tokens

context 205k · 12 requests · read 2.4M · new 12k
```

The reason it reports those four numbers rather than a total is that the cost of a turn is
**requests × context size**, and neither factor is visible otherwise. Each tool call is another
API request, and every request re-reads the whole conversation — so a turn with twelve tool calls
in a 205k chat reads 2.4M tokens whether the reply was one line or fifty. `context` is the largest
prompt the turn sent, which is the conversation's current size; a subagent's requests are counted
separately and deliberately left out of it, because a subagent runs in its own much smaller
context (measured at 83k against a main chain's 208k) and so says nothing about how big this chat
has grown.

Codex exposes a different aggregate, so its section uses the counters the CLI can establish:

```markdown
### Tokens

input 80k (cached 75k) · output 3k (reasoning 2k)
```

On a resumed Codex thread, `turn.completed.usage` is cumulative for the session. The heading keeps
those exact cumulative counters in an HTML comment, and vibing.nvim subtracts the preceding Codex
footer before rendering the visible line. With the default always-on display this is the current
turn. If no baseline exists — most notably the first reply after upgrading in an existing thread —
the line is labelled `session input ...` and says that per-turn deltas begin with the next reply.

Codex's JSONL does not expose the latest request's prompt size or the current context-window fill,
so its section cannot honestly show Claude's `context`, request count, prefix-rewrite diagnosis, or
`chat.context.warn_tokens` warning. The input/cached/output/reasoning totals remain exact. Backends that expose
neither usage shape leave the section absent rather than printing zeros.

For Claude, **`chat.context.warn_tokens` is where a chat is worth splitting**, and the default comes from
measurement rather than taste. Over 30 days of session logs, the rate at which a request fails to
reuse the cached prefix — and then re-writes a byte-identical prefix at cache-creation price,
12.5× the read price — tracks context size directly:

| Context   | Requests | Rewrite rate | Cache created per request |
| --------- | -------- | ------------ | ------------------------- |
| under 30k | 1,158    | 0%           | 6,070                     |
| 30–80k    | 6,553    | 1.1%         | 6,146                     |
| 80–150k   | 7,218    | 4.8%         | 6,952                     |
| over 150k | 10,230   | 6.9%         | 20,334                    |

Past 150k both factors turn against you at once, which is what the threshold marks. At or above
it the section gains a warning under the metrics:

```markdown
### Tokens

context 205k · 12 requests · read 2.4M · new 12k

> ⚠️ **Context is 205k.** Every tool call re-reads all of it, and above 150k a request grows
> likelier to re-pay for a prefix it had already cached. Consider `/compact`,
> `:VibingChatHandoff` to continue in a new chat from a summary, or handing the
> exploring to a subagent.
```

It is written into the buffer, not raised with `vim.notify`, and it repeats on every turn that
stays above the threshold. A notification is gone by the time the next turn is read, which leaves
the one moment the cost is actually being looked at — the section right above it — saying nothing.
Repetition is what makes it a gauge rather than an announcement; keeping it to three lines is what
keeps it from being noise.

**A CLI's default auto-compaction does not remove the need for this.** Claude's does run under
`claude -p` — verified in this project's own logs — but it fires near the model's context ceiling,
measured at ~930k. It is a mechanism for not overflowing, not for controlling cost: every request
on the way up to 930k was already billed at the size it had reached. In one such session, the 452
requests made above 300k accounted for 84% of its cost while being 62% of its requests. Running the
same work at 80k would have cost 42% less on cache reads alone. The configured Codex path below
exists for the same reason: it brings Codex's native trigger forward to the chosen threshold.

**Manual `/compact` does**, and it is what the warning names. It reaches the CLI because an
unrecognised slash command falls through from the chat as prompt text; measured against claude
2.1.231 in headless `-p` mode, the turn emits a `compact_boundary`, produces no reply text, and
the session carries on afterwards under the same id.

It is not free, though, and the number is worth knowing before reaching for it: compaction
replaces the conversation with a summary, so the whole prefix changes and the next request is a
cold start. Measured on a small session, the turn after `/compact` wrote 79,783 tokens of new
cache. That pays for itself on a chat carrying hundreds of thousands of tokens of history and does
not on one that has barely grown — which is another way of saying the same thing the table above
says.

**`:VibingChatHandoff` is the other exit, and the cheaper one once the cache is cold.** It
summarizes the chat and opens a new one whose first message carries the summary, so the next
request costs the floor plus a few thousand tokens, and every request after that reads the same.
`/compact` wins while the cache is warm (it reads the conversation at cache-read price and rewrites
only floor + summary), but after the 1-hour TTL a `/compact` has to re-read the whole conversation
at creation price before it can summarize anything — on a 200k chat that is roughly 280k written
against roughly 115k for a handoff. The summary is put in the message rather than left for the
model to `Read`, because a tool call is one more request over the whole context and the file
would then stay in every later one. See `handbook/architecture/chat-lineage.md` → "Handoff Chat".

`/summarize` is **not** the tool for this, despite the name. It opens a summary in a floating
window and never touches the session, so the turn after it re-reads exactly as much as the turn
before.

**A re-write is not always the conversation's fault.** The prefix starts with the system prompt,
so anything the CLI computes _at process start_ and puts there is re-computed on every turn —
vibing.nvim restarts the CLI per turn, where an interactive session or Claude Code on the web keeps
one process for the whole conversation. If that value changes, the miss is total: floor plus the
entire history, at creation price. The known case is the CLI's git status block (branch,
`git status --short`, recent commits), which is why `ai.agents.claude.extensions.git_instructions` defaults to `false`
(#681).

Measured on a 128k-token session, comparing the turn right after a one-line edit to `README.md`:

| `git_instructions` | `new`   | `read`  |
| ------------------ | ------- | ------- |
| `true`             | 128,456 | 144,076 |
| `false`            | 9       | 272,424 |

The turn processes the same ~272k of input either way; what moves is the **price tier** it is
processed at. Priced in base-input-token equivalents (creation 1.25×, read 0.10×) that turn costs
174,978 against 27,254 — the block-on turn pays 6.4× as much for the same conversation. Note that
the CLI's fixed system prefix (the 144,076 read in both rows) stays cached: the block sits between
it and the conversation, so what misses is everything the chat has accumulated. That is what makes
the loss proportional to `context`.

The saving applies only to a turn that changed the tree, and one `git status` the model runs
because the block is gone costs one extra request over the whole context at read price — 27k
equivalents here, so it would take about five such calls per turn to give the saving back.

The same shape can come from anything else startup-computed; the invariant to apply when touching
this path is in `handbook/architecture/cli-integration.md` → "What the System Prompt May Not
Contain".

#### When a turn re-paid for its prefix

The table further up is about the odds of a rewrite. When one actually happens, the section says so
and names what caused it:

```markdown
### Tokens <!-- context=205431 -->

context 205k · 3 requests · read 410k · new 198k

> ↻ **Prefix rewritten (198k).** Likely cause: 1h12m since the last turn (the prompt cache TTL
> is 1h).
```

The fact was already in the numbers — `new` sitting close to `context` — but only for a reader who
knew to compare them. A turn counts as a rewrite when its **first** request writes at least half
its prompt. The first request is the one that either found the conversation's prefix or did not;
the turn's summed `new` cannot answer it, because every later request writes its own increment and
a turn with enough tool calls therefore out-writes its own context while hitting the cache every
time. The half is not configurable, unlike `chat.context.warn_tokens`: it is a claim about what happened rather
than a taste about how noisy to be, and an ordinary turn appending to a warm prefix writes a few
percent.

Five causes are checked, in this order, and every one that applies is listed:

| Cause                                                                      | How it is established                            |
| -------------------------------------------------------------------------- | ------------------------------------------------ |
| The 1-hour cache TTL expired                                               | Previous turn's end to this turn's first request |
| The model or the effort changed                                            | Compared against the previous turn's values      |
| `CLAUDE.md`, `.claude/rules/*.md` or `.vibing/system-prompt.md` was edited | File mtimes, project and `~/.claude` alike       |
| The previous turn compacted the conversation                               | Its `compact_boundary` stream event              |
| Claude Code was updated                                                    | The `claude_code_version` in the `init` event    |

The third one is the one worth knowing about, because it behaves differently here than in the
terminal. `claude -p` starts a fresh process every turn, so an edit to `CLAUDE.md` or a rules file
takes effect on the **very next turn** — interactive mode holds the copy it started with until
`/clear` or `/compact`. In a repository where those files are edited often, that is a rewrite the
reader has no reason to suspect.

The second row is two checks rather than one, so a turn that changed both the model and the effort
lists them on separate lines. The rows are the kinds of cause, not a bound on how many lines a
single turn can produce.

A turn where none of the five applies says `No likely cause found` rather than picking one, and the
first turn of a session is never flagged: it writes its whole prefix by definition, because that is
the cache being filled rather than missed.

Comparing against the previous turn needs three facts that die with the CLI process — the model it
resolved, its version, and whether it compacted — so they are kept in `.vibing/turn-state.json`,
one record per chat, swept of anything older than 30 days. Deleting that file costs one turn of
`No likely cause found` and nothing else.

#### Warning before a send that rewrites an expired cache

`cache_ttl_sec` is the time half of the same story: it catches that cold-cache case _before_ the
send rather than after. On a 205k chat, resuming after lunch costs more in one send than starting
two new chats would, and vibing.nvim already has both facts on hand, so `<CR>` asks once:

```text
This chat's prompt cache has likely expired: the last turn ended 1h23m ago,
so sending now rewrites ~205k tokens.

1. Send anyway
2. Continue in a new chat (moves this message there)
3. Cancel
```

Both conditions have to hold. Either one alone would make the prompt routine noise: a large chat
answered promptly still has its cache, and a small chat left overnight rewrites almost nothing.
The default is 3300 seconds (55 minutes) rather than a full hour because the TTL is not reported
anywhere in the response and can only be inferred from the clock, so the check leans towards
catching a send that lands just inside it. Set `cache_ttl_sec = 0` to turn the prompt off; a
`chat.context.warn_tokens = 0` turns it off too, since that already means "show the metrics, skip the
advice".

The elapsed time is measured from the **`## Assistant` header of the last completed turn**, which
is stamped when the turn ends for exactly this reason — the last API request of a turn is when the
cache was last written, and a long turn's start time can be twenty minutes earlier. The context
figure comes from the marker on that turn's own `### Tokens` heading
(`### Tokens <!-- context=205431 -->`), which carries the exact number the rounded metrics line
below it cannot: `149,600` displays as `150k`, and reading _that_ back would fire the prompt on a
chat sitting just under the threshold. Neither is borrowed from an older turn — a backend that
reports no usage simply produces no prompt — and the context figure is read only from inside that
turn's `### Tokens` section, since a reply is free to contain a sentence starting `context 8 …`.

Both survive a Neovim restart because the chat file is now saved **after** the turn's footer is
written. The existing auto-save runs when the session id is recorded, which is earlier in the same
turn, so on its own it left the file one turn behind — and the most recent turn, the one this
check is about, never on disk at all.

"Continue in a new chat" writes a new chat that inherits this one's model, effort, permissions and
`working_dir`, moves the unsent message into its first `## User` section, and leaves the source
chat where it was. It deliberately does **not** summarize first: generating a summary is itself a
request that reads the whole conversation at the price this prompt exists to avoid. When the
context is worth carrying, `:VibingChatHandoff` is the command that does it, and the warning above
already names it.

The prompt appears only for a `<CR>` a person typed. A scheduled request firing, an auto-resume,
a message delivered from another chat, and an orchestrator's delegated approval all reach the same
send path, and none of them can answer a picker — so the gate lives in the chat buffer's keymap
rather than in `send_message()`. Slash commands and replies to a pending tool-approval prompt are
excluded for the same reason `automation.limits.queue` excludes them: neither has any reason to be
delayed. Anything that fails inside the check sends the message rather than blocking it.

One more thing the numbers depend on: **a chat has a floor it can never go below**, made of the
system prompt, the tool schemas, and whatever `CLAUDE.md` and `.claude/rules/` the project loads.
The first turn of a session reports it, since that is the one turn whose context _is_ the floor:

```markdown
context 112k · 2 requests · read 112k · new 112k
floor ~112k (322 tools, 23 MCP servers)
```

The two counts come from the CLI's `init` event, which is the only thing that states them. In this
repository the floor is about 110k — so `chat.context.warn_tokens = 150000` leaves only ~40k of conversation
before the warning appears. In a project with a small `CLAUDE.md` the same threshold is a long way
up. If the warning fires constantly, that is what to raise it against.

`chat.context.warn_tokens = 0` is the middle setting: the metrics stay, the warning never appears. Use it if
the numbers are what you wanted and the nudge is not. `ui.usage.enabled = false` hides the metrics;
context warnings remain independently controlled.

### Automatic compaction

`chat.context.compaction` uses one setting for the two backends vibing.nvim drives compaction on:

```lua
chat = {
  context = {
    compaction = {
      enabled = true,
      threshold_tokens = 200000,
      focus = "the open tasks and the files changed so far",
    },
  },
},
```

On **Claude**, the compaction is inserted before the next send, not right after the turn that
crossed the threshold. The turn following a compaction re-writes the whole prefix, so crossing
200k and then moving to a fresh chat would have paid ~80k for nothing. Waiting until the chat is
actually asked to continue is what ties the spend to the intent to keep going. What you see is two
turns: `/compact`, then the message, whose `### Tokens` reports the smaller context.

"The next send" is either of two things: your own `<CR>`, or a delivery from another chat — a
`## Request`, `## Report` or `## Notice` turn. The second matters for an orchestrator, which is
woken almost only by its workers' reports and would otherwise never be compacted while the user
is not typing into it. A delivery's compaction goes out as a plain `## User` turn of `/compact`;
the delivery itself stays in that chat's message queue and arrives, under its own header, on the
turn after. `nvim_chat_send_message` reports this as `queued`, the same way it reports a busy
target. Scheduled requests and auto-resumes never compact, since nobody is there to want the
conversation to continue.

The cooldown is one per chat and shared by both paths — at most every other send compacts,
whether the sends are yours or deliveries — so a compaction that fails to shrink the chat cannot
cost every subsequent turn twice.

On **Codex**, every ordinary `codex exec` invocation, both new and resumed, gets
`-c model_auto_compact_token_limit=<threshold_tokens>`. Codex tracks its own context and compacts inside the
normal turn when that threshold is reached. There is no preliminary prompt turn, and the trigger
still works even though Codex's JSONL stream does not expose the current context figure needed for
`chat.context.warn_tokens`. Lightweight utility calls such as title generation and `/summarize` do not inherit
the chat threshold.

On **Pi**, vibing.nvim no longer reads `chat.context.compaction` and does not trigger compaction.
Use Pi's own `compaction` settings in `~/.pi/agent/settings.json` or
`<project>/.pi/settings.json`; Pi fires when the context exceeds the active model's declared
`contextWindow` minus `reserveTokens` (16384 by default), and `keepRecentTokens` (20000) decides
what survives. The model's `contextWindow` comes from `models.json`, so a model without one has no
meaningful trigger.

`enabled = false` means vibing.nvim supplies no override. It does not disable any CLI's own
default near-limit compaction. `at <= 0` likewise disables vibing.nvim's trigger/override.

For Claude, `threshold_tokens` sits above `chat.context.warn_tokens` deliberately. The warning is where you get to choose
between `/compact`, `:VibingChatHandoff` and handing the exploring to a subagent; a threshold that
fired at the same place would take that choice away at the moment it is being offered. Codex does
not currently produce that warning because its stream does not report current context fill.

`focus` is Claude-only and is worth setting there. What the summary keeps decides how well every
later turn goes, and the CLI's own default summary is general. There is no default here because a
wrong one would shape every summary without ever announcing itself. Codex uses `enabled` and `threshold_tokens`;
vibing.nvim does not translate `focus` into a Codex compaction prompt.

Claude compares against the same figure the cache prompt above uses: the marker on the **last
completed turn's** `### Tokens` heading, read through the same helper. It is deliberately not a
fresh scan for the last heading anywhere in the buffer — the rounded fallback matches any line
beginning `context <number>`, which a reply is free to write. Codex performs this comparison
internally against its live context instead.

The Claude insertion has three additional limits, each of which refuses to spend tokens you did not
ask it to:

- **Manual sends only.** A scheduled request, an auto-resume, and a message delivered from
  another chat all send without you present; none of them triggers a compaction. This matches how
  the rest of the unattended paths are bounded.
- **At most every other manual send.** If a compaction fails to shrink the conversation, the next
  send goes out on its own rather than compacting again — otherwise every send from then on would
  cost two turns.
- **Not while a usage limit is on record for this chat's backend.** A limit would reject the
  compaction turn, and a rejected turn writes its own message back into the unsent section —
  over the message being parked there.

A send whose message is a slash command or an answer to a pending approval prompt is left alone.
That judgement is not re-derived here: all three interceptions on the `<CR>` path — the
limit-aware reschedule, the expired-cache prompt, and this — ask `can_defer_send`.

On Claude, the expired-cache prompt comes first on the `<CR>` path and compaction second. If you
call the send off at that prompt, nothing has been rewritten yet. It also means a cold cache is
reported at its real size — the figure that makes "continue in a new chat" the cheaper answer —
before a compaction can shrink it.

`:VibingCompact [focus]` is the manual version: one `/compact` turn, now, with an optional focus.
It refuses while an unsent message is waiting — the automatic path parks your message because you
asked to send _that message_, whereas this command was typed on its own and should mean exactly
one turn. The command remains Claude-only; Codex exposes automatic compaction here, not a matching
manual slash command.

### Claude CLI Environment Variables

Several of Claude Code's cost knobs have no flag and no settings key — the environment is the only
way in ([env vars](https://code.claude.com/docs/en/env-vars.md),
[costs](https://code.claude.com/docs/en/costs.md#reduce-token-usage)). `vim.env.X = ...` in your
`init.lua` reaches the CLI child, because the spawn inherits `vim.fn.environ()`, but it also
reaches every `claude` you start from a terminal in that Neovim, and it cannot differ per chat.
`ai.agents.claude.env` is the scoped version:

```lua
ai = {
  agents = {
    claude = {
      env = {
        CLAUDE_AUTOCOMPACT_PCT_OVERRIDE = "20",
        BASH_MAX_OUTPUT_LENGTH = "10000",
      },
    },
  },
},
```

| Variable                          | Effect                                                                                    |
| --------------------------------- | ----------------------------------------------------------------------------------------- |
| `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` | Percentage of the context window at which the CLI auto-compacts. See below                |
| `BASH_MAX_OUTPUT_LENGTH`          | Cap on a `Bash` result, in characters (default 30,000)                                    |
| `CLAUDE_CODE_SUBAGENT_MODEL`      | Model a `Task`/`Agent` call runs on, e.g. `haiku` for exploration                         |
| `CLAUDE_CODE_PROMPT_CACHE_TTL`    | Prompt cache TTL                                                                          |
| `MAX_THINKING_TOKENS`             | Thinking budget on older models. Ignored by adaptive-thinking ones — use `ai.chat.effort` |

**`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` is a percentage, so what it means depends on the model.** On a
1M-context model (`[1m]`) the default fires at roughly 930k tokens (#669), which is far past the
point where a turn is expensive; `20` brings that to ~200k. On a 200k model the same `20` fires at
40k, which is almost certainly too eager. Pick the number from the window your `ai.chat.model`
actually has, and re-check it when you change models. vibing.nvim's own
[`chat.context.compaction`](#automatic-compaction) is the backend-independent alternative:
it is an absolute token count rather than a percentage, and it compacts between turns instead of
mid-turn.

**`BASH_MAX_OUTPUT_LENGTH` is usually the larger win.** A tool result is re-sent with every later
request in the conversation, so one 30k-character test run is paid for on every turn after it, not
once.

Three rules apply to whatever you put here:

- **A chat's `env:` frontmatter wins**, so one chat can lower `BASH_MAX_OUTPUT_LENGTH` without
  touching the rest. It is a list of `KEY=VALUE` lines — `doc/vibing-chat-file.txt` → "CHAT FILE FORMAT".
- **`CLAUDECODE` and `VIBING_*` are refused with a warning.** They carry the RPC port, the handle
  ID and the nested-invocation escape that the permission hook, the approval UI and the per-request
  diff baseline all ride on.
- **Lightweight utility calls get none of it** (title generation, `/summarize`, the daily summary).
  They run with no tools and no resumed session, so none of these variables has anything to act on.

A variable already present in Neovim's own environment is overwritten by `ai.agents.claude.env` — declaring it
here is the more specific statement. `CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS` is worth naming
because it also has an option of its own: `ai.agents.claude.env` is merged first and `ai.agents.claude.extensions.git_instructions`
only fills a gap, so writing the variable here wins over that option.

Claude backend only. Codex, Copilot and Grok inherit Neovim's environment as before and read none
of these names.

### Subagent Output

By default the Claude CLI forwards nothing a subagent says — a `Task`/`Agent` call shows up in
the chat as its header and its final result, with everything in between invisible. Set
`ui.subagents.show_output = true` to pass `--forward-subagent-text`, and the subagent's text is
rendered under the tool header, indented behind a `│` rail:

```text
▶ Agent(code-explorer)
  │ Checked every adapter: only claude_cli.lua reads the flag.
  ⎿ (tool result)
```

The text is buffered per `tool_use_id` and flushed when that tool's result arrives, rather than
streamed as it comes in. Two reasons: the CLI delivers subagent output as complete `assistant`
messages (never as `stream_event` deltas, so there is nothing to stream), and with several
subagents running in parallel, printing on arrival would interleave their voices. Buffering keeps
each subagent's reasoning attached to the call it belongs to.

Only the subagent's assistant text is shown. Its prompt echo, thinking blocks, and its own nested
tool results stay hidden — those belong to the subagent's transcript, not the parent's. Turn on
`show_prefix` when several subagents run at once and you want each line labelled with its type.

Lightweight utility calls (title generation, summaries) never get the flag; they have no tools to
delegate with.

### Auto-Resume on Usage Limit

When a turn is rejected because the plan's usage limit is exhausted, vibing.nvim can park the
chat, wait for the reset, and send a single continuation message so the conversation carries on
by itself.

```lua
require("vibing").setup({
  automation = {
    limits = {
      resume = {
        enabled = true,
        max_retries = 1,
      },
      continue_prompt = "Continue from where you left off.",
    },
  },
})
```

**How the limit is detected.** Three independent signals feed one decision
(`lua/vibing/core/utils/rate_limit.lua`):

| Signal                                 | Carries reset time | Role                                     |
| -------------------------------------- | ------------------ | ---------------------------------------- |
| `rate_limit_event` on the CLI's stdout | Yes (`resetsAt`)   | Primary — supplies when to wake up       |
| `StopFailure` hook (`rate_limit`)      | No                 | Confirms the turn actually died          |
| Error text of the failed run           | No                 | Fallback if either payload shape changes |

The reset timestamp is the only thing that makes scheduling possible, and it arrives solely on the
stream event. If it is missing, `fallback_delay_sec` is used instead — bounded in practice by
`max_retries`.

**Persistence.** A five-hour limit resets hours away and a weekly limit days away, so pending
resumes are written to `<project root>/.vibing/pending-resume.json` and re-armed at startup. A
resume still requires Neovim to be running when the timer fires; nothing happens while the editor
is closed, but a chat parked before a restart is picked up after it.

Each chat's entry is stored under the project that owns its **chat file**, not Neovim's current
directory, so a `:cd` or a worktree-backed chat cannot lose a pending resume. Startup recovery and
`:VibingPendingResumes` are still scoped to the project Neovim was opened in — resumes for a
different project are picked up when you open Neovim there.

**Safeguards.** Auto-resume never overwrites an unsent message you left in the chat, stops after
`max_retries` limit hits in a row, and refuses reset timestamps more than 8 days out (a sign the
payload was misread). Several parked chats all resume at once, which is intentional — a reset
hands back a full quota, and concurrent chats are normal usage. Inspect and control pending
resumes with `:VibingPendingResumes` and `:VibingCancelResume`.

### Scheduled Requests

Any chat message can be parked to send later as a **scheduled request** — unlike auto-resume's
fixed continuation prompt, it usually resends the chat's own message, unedited, at the chosen time
(the exception is a turn the limit interrupted mid-flight; see below). This is not limited to
usage-limit recovery: `:VibingSchedule 18:30` works with no limit ever having been hit. Two of the
three ways a scheduled request gets created, described below, are specifically about usage limits.

```lua
require("vibing").setup({
  automation = {
    limits = {
      queue = {
        enabled = true, -- Opt-out, not opt-in: a request during an active limit would
        -- fail anyway, so scheduling it instead is the safer default
        max_retries = 3, -- Re-schedules allowed if a scheduled send is rejected again
      },
    },
  },
})
```

Scheduled requests come from three places: `:VibingSchedule [when]` (see below), which needs no
recorded limit at all when `when` is given — only the no-argument form reads
`.vibing/limit-state.json`; a `<CR>` sent while that file shows the project's limit is still
active, unless the message is a slash command or a reply to a pending approval prompt (those
always send immediately); and a turn the limit actually rejected, whose message is written back
into a fresh unsent `## User` section instead of being discarded. `:VibingSchedule` always works;
the other two are governed by `automation.limits.queue.enabled`.

**A rejected turn that got somewhere parks a continuation, not its own message.** The first two
routes park a message that never ran, so the message is what should be sent. The third does not:
a limit can land part-way through a turn, after the model has already answered, edited files, or
run tools. Both that work and the request that asked for it are in the resumed session's
transcript, so re-sending the same text hands the model the same request a second time and invites
it to redo what it already did. When the rejected turn produced any output, vibing.nvim therefore
parks `automation.limits.continue_prompt` (default `"Continue from where you left off."`) instead — the
same sentence auto-resume uses, since it means the same thing. A turn the limit rejected at the
door, with nothing streamed and no file touched, still parks its own message unchanged. The
sentence lands in the unsent `## User` section like any other scheduled body, so it is visible and
editable while parked; the original request stays in the transcript above it. Note that
`automation.limits.continue_prompt` is read for its value alone — this works whether or not
`automation.limits.resume.enabled` is set.

**Where the body lives.** The scheduled message is never copied into the pending-resume store — it
stays in the chat buffer's unsent `## User` section, visible and editable while parked. Deleting
it before the timer fires empties the section, so the scheduled send finds nothing there and is
dropped. `:VibingSchedule` and the limit-aware `<CR>` interception both save the chat file before
arming the timer, but react differently to a save failure: `:VibingSchedule` simply refuses to
schedule, leaving the message unsent in the buffer, while the `<CR>` interception fails open and
sends the message immediately instead of parking it. Either way, an armed schedule whose body
cannot survive a restart is avoided. The rejected-turn path writes the text back into the buffer
the same way but does not force a save itself — it relies on the buffer being saved for some other
reason before a restart. Because the body is the section rather than a copy of it, a schedule does
not outlive a turn that consumes that section: sending manually with `<CR>` while a request is
parked drops the entry whether the turn succeeds or fails, so the timer can never fire on whatever
text happens to occupy the section later. Only a usage-limit rejection re-parks it.

**`when` formats.** `:VibingSchedule` accepts relative offsets (`90s`, `30m`, `2h`, `1h30m`), a
bare clock time (`18:30` — the next occurrence of that time; already past today rolls to
tomorrow, computed by date rather than by adding 24 hours so it holds across a DST transition), or
an absolute timestamp (`2026-08-14T07:05` or `2026-08-14 07:05`). A zero-length offset (e.g. `0m`)
or an out-of-range clock time is rejected, but an absolute timestamp already in the past is
**not** — it is clamped to fire about 3 seconds later, the same floor auto-resume uses for a
reset time missed while Neovim was closed. With no argument, `:VibingSchedule` uses the project's
recorded usage-limit reset time from `.vibing/limit-state.json`, if any, and errors if there is
none.

**`.vibing/limit-state.json`.** One record per project holding the last observed reset time, so a
chat that never hit the limit itself can still schedule instead of send while another chat's
rejection is still in force. It is written only when the rejection carried a reset timestamp, and
cleared on any successful response, so a limit that lifts early is forgotten as soon as one
request gets through.

The record also names the backend that hit the limit, and only chats on that backend are parked
by it. A usage limit belongs to one provider's plan, so a claude limit leaves a codex chat in the
same project free to send — and a codex response getting through does not clear the claude record.
Which backend a chat is on is its frontmatter `agent`, falling back to `ai.chat.agent` in `setup()`.
`:VibingCancelResume` clears it only when it is the current chat's backend; `:VibingCancelResume
all` has no chat in hand and clears whatever is recorded.

**Re-scheduling.** `max_retries` bounds how many times a scheduled request may be rescheduled
after being rejected again. Because the check is applied to the already-incremented retry count,
the default of `3` permits only **2** re-schedules. The next rejection falls through to
`automation.limits.resume`'s own handling instead.

That fallback re-checks the same stored `retry_count`, now `2`, against
`automation.limits.resume.max_retries`. With both settings at their defaults that budget is already
spent, so the request is simply dropped rather than falling back to the fixed continuation prompt.
The prompt only fires if `automation.limits.resume.max_retries` has been raised above what the
scheduled retries already consumed.

**`:VibingCancelResume`** cancels either an auto-resume or a scheduled request, and also clears the
project's recorded usage limit for this chat's backend — so "send now" (cancel, then `<CR>`)
actually sends instead of being re-parked by the stale record, without unparking chats on a
different backend. If the limit is genuinely still in force, the next rejected response re-records
it.

## Chat

```lua
ui = {
  window = {
    position = "current", -- "current": open in current window
    -- "right" / "left": vertical split
    -- "top" / "bottom": horizontal split
    -- "back": background buffer only (no window)
    -- "float": floating window

    width = 0.4, -- Applied to right/left splits and floating windows.
    -- Below 1 it is a screen-width ratio; 1 or above is an
    -- absolute column count (e.g. width = 80). Note the
    -- boundary: width = 1 means one column, not 100%.

    -- height is not in the defaults on purpose: the fallback differs per position
    -- (0.4 for top/bottom splits, 0.8 for floats), and a value here would apply to
    -- both. Set it to override either.
    --   height = 0.5,     -- Same rule as width: ratio below 1, absolute rows at 1
    -- or above. Applies to top/bottom splits and floats.

    border = "rounded", -- Border for position = "float" only (any nvim_open_win
    -- border style). Split windows have no border.
  },
},
chat = {
  storage = {
    location = "project",
    path = vim.fn.stdpath("data") .. "/vibing/chats",
  },
},
```

Chat files are created as Markdown (`chat-<timestamp>-....md`) inside the save location.

## UI

```lua
ui = {
  wrap = "on",
  tools = {
    results = "compact",
    markers = {
      Task = "▶", -- Marker for the Task tool
      default = "⏺", -- Default marker for all other tools

      -- Per-tool string markers (optional):
      -- Read = "📄",
      -- Edit = "✏️",
      -- Bash = "💻",
    },
  },
  gradient = {
    enabled = true,
    colors = { "#cc3300", "#fffe00" },
    interval_ms = 100,
    waiting_color = "#3fa9f5",
  },
  fold = {
    enabled = true, -- Chat windows open with rendered tool calls and reasoning folded,
    -- so what is on screen is the answer. `zo` opens one, `zR` opens all.
  },
},
```

### Folding

A chat window is put on `foldmethod=expr` with a `foldexpr` of vibing.nvim's own, and which nodes
collapse is `queries/vibing/folds.scm` — `tool_block` and `thinking_block`. To fold only one of
them, or to add your own, override that query the ordinary Neovim way:

```query
; ~/.config/nvim/after/queries/vibing/folds.scm
(tool_block) @fold
```

A call whose argument runs to many lines — a `Bash` call carrying a whole script — folds whole.
Where it ends is the grammar's answer, not the fold module's: `handbook/features/chat-ui.md` →
"Where a Rendered Tool Call Ends".

Consecutive blocks collapse as one fold rather than one each. The renderer puts a blank line between
tool calls, so a turn that ran ten of them in a row produced ten folds, each one line long and each
carrying its own fold text — noisier than the calls themselves. A run is one thing the reader is
skipping past, so it collapses as one, and reasoning merges with the tool call it led to for the same
reason. Prose between two blocks is what keeps them apart.

Whether a fold is drawn closed at all is `foldminlines`, counted in _screen_ lines. With `ui.wrap`
on, a single long tool call wraps and therefore closes; a short one does not.

**Folds are derived when a turn ends, not while it streams.** A turn's tool calls arrive one 50 ms
chunk at a time and the run a chunk lands in is not finished until the turn is, so a fold drawn per
chunk is a fold that is about to change again. The `VibingResponseDone` autocmd derives the chat
once and asks every window showing it to re-read the result — explicitly, because Neovim does not
reliably re-evaluate `foldexpr` for lines it did not itself change, and merging means a finished run
moves the _extent_ of a fold whose opening row never changed (observed mid-turn on a live chat, rows
133..140 at level 0 against a tree that said 1; repaired by nothing more than `setlocal
foldmethod=expr`). `vim.treesitter`'s own fold module carries the same refresh for the same reason.

**A turn that ends in insert mode is deferred, and what releases it is rarely the chat's own
`InsertLeave`.** Neovim drops a fold update made in insert mode, and `nvim_get_mode` reports the
_global_ mode — so the ordinary case is a turn finishing while the user has gone off to type in a
code buffer. The buffer is marked instead, and the next `InsertLeave` anywhere pays what every
marked buffer is owed. Keying the release on the buffer insert mode was left in is the shape this
had first, and it left such a chat unfolded until the user happened to type in the chat itself.

Between those points the regions last derived are served as they are. The one edit that must not be
served from them is one reaching into what is already folded — you rewriting an older message, which
moves every region below it — so the buffer is watched and that case re-derives on the next
`foldexpr`. A streaming turn only ever appends _below_ the last region, which is what makes it free.

#### What folding costs

Measured against three real chat files from this repository, with the buffer's Tree-sitter parse
already warm as it is in a drawn window:

| Chat length | Per chunk flush | Per turn end |
| ----------- | --------------- | ------------ |
| 4838 lines  | 0.0005 ms       | 9 ms         |
| 9042 lines  | 0.0004 ms       | 17 ms        |
| 21471 lines | 0.0007 ms       | 40 ms        |

A flush costs a binary search over the regions and nothing else. The turn-end figure is a
whole-buffer query pass plus the `foldexpr` Neovim then evaluates for every line, and it is paid
once, on a buffer that has stopped moving.

Deriving per flush instead — the first shape this took — cost 13.4 ms on the 21471-line chat, 20
times a second, a quarter of the main loop and growing with the conversation. Deriving incrementally
from a splice point brought that to 2.8 ms, and deriving at the end of a turn removes it.

**A window that is already configured is left alone**, and that matters because the sweep is per
line. `apply_fold_config` runs from `WinEnter`, so it reaches every window in the editor and returns
to the same chat windows over and over; writing `foldlevel` again forces a full sweep — 19.9 ms and
one `foldexpr` call per line on a 16805-line chat — and it also closes every fold the reader had
opened with `zo`. Finding vibing.nvim's own `foldexpr` already on the window is conclusive, because
Neovim keeps these per window+buffer pair.

The `foldexpr` re-resolves its `require` on each of those per-line evaluations, which is 5.5 ms of
that 20 ms sweep and could be avoided by binding the function into `_G` once. It is deliberately
not: `foldexpr` is window-local, so `:mksession` saves it, and a restored session whose
vibing.nvim has not loaded yet — the normal case under lazy.nvim's `cmd =` — would evaluate a name
bound to nothing and raise `E5108` once per line, where this form loads the module instead. What it
buys is one sweep per turn; what it would cost is a chat that only misbehaves after a restore.

The `foldexpr` is vibing.nvim's rather than `vim.treesitter.foldexpr()` because that one applies
every injected language's own `folds.scm` as well. A chat injects Markdown, and Markdown injects
YAML into the frontmatter, so the stock expression also folded the frontmatter keys, the `##`
sections and the prose paragraphs. This one asks the outer tree only, so nothing folds that
`queries/vibing/folds.scm` did not name.

Two things turn folding off on their own, whatever `enabled` says. It is skipped when the bundled
Tree-sitter parser was not built (no C compiler at install time), because the Markdown fallback has
none of those nodes and there would be nothing to fold. And it is only ever written to a window
showing a chat: Neovim keeps window-local options per window+buffer pair, so your other buffers in
that window keep their own fold settings.

Every `ui.tools.markers` entry is a plain string. Markers are resolved from the tool name alone, so
they cannot vary with a tool's arguments (there is no way to give `Bash` one marker for `npm` and
another for `git`). The legacy `Bash = { default = "💻" }` table form is still accepted — it is
flattened to the `default` string with a warning — but should be replaced with `Bash = "💻"`.

## Keymaps

Chat-buffer key bindings (all eight are configurable; `q` to close the window is fixed):

```lua
keymaps = {
  send = "<CR>", -- Send message
  cancel = "<C-c>", -- Cancel current request
  add_context = "<C-a>", -- Add file to context
  open_diff = "gd", -- Open diff viewer on file paths
  open_file = "gf", -- Open file on file paths
  open_url = "gx", -- Open URL in browser, or image/video path in the default app
  cycle_enum_next = "]v", -- Next value for the frontmatter field under the cursor
  cycle_enum_prev = "[v", -- Previous value for that field
},
```

`]v` / `[v` walk the candidate list completion would offer for `agent`, `model`, `effort`,
`process` and `permission_mode`, wrapping at both ends. The candidates have one definition — the
cycler asks the completion source, so a new backend or effort level is reachable from both without
a second edit. Outside a frontmatter enum line the keys do nothing; `mode` is one of the fields the
completion source recognises but `providers/frontmatter.lua` defines no values for it, so neither
completion nor the cycler offers anything there.

`chat.frontmatter.cycle` narrows that list per field, in the order given; values completion does
not offer are ignored, and an empty list takes the field out of the cycle. Only the two keys are
affected, not completion:

```lua
chat = {
  frontmatter = {
    cycle = {
      agent = { "claude", "codex" }, -- `]v` alternates between these two
    },
  },
},
```

## Handoff State

`chat.handoff_state.enabled` (default `false`) keeps the working state in the chat file's
frontmatter as `handoff_state`, a list of per-purpose bundles — separate from the
`## summary` section in the body — so a chat can be resumed on a fresh AI session without
re-reading the whole history. Each bundle carries the same parts for one purpose:
its purpose and completion criteria, decisions with their reasons and the rejected alternatives,
standing constraints and approval scope, what is done and verified, and what is unfinished or
uncertain and next. Evidence (files, chat passages, issue/PR numbers) rides on the line of the
claim it supports rather than in a list of its own, so a purpose, its progress and its proof can
be read in one place; a first bundle whose purpose is `全体に共通` holds the constraints and
decisions that apply to every purpose. Read it, correct it, delete it (keeping the list
indentation); the next update takes whatever is there as its base. Chats written by an older
version (a flat map of six fields with the progress marker nested inside) are still read, and the
next update rewrites them in the bundle form.

```lua
chat = {
  handoff_state = {
    enabled = true,
  },
},
```

**Cost.** Enabling it spends one extra lightweight helper call (no tools, the same channel as
`:VibingSummarize`) after every successfully completed turn, so it is off by default for the same
reason `automation.limits.resume` is. The call is not a re-summarisation: it receives the previous
state plus only the exchanges since then, bounded by the same per-message and total budgets as
summary generation, and when the model returns the state unchanged the field is left untouched
and only the progress marker moves. The call goes through the same helper channel as
`:VibingSummarize`, so each backend's own lightweight-call limits apply (see
`handbook/architecture/lightweight-calls.md`); a failed call changes nothing.

**What is stored where.** The state lives in the frontmatter field `handoff_state`, a list of
per-purpose bundles: each bundle is a map with a `purpose` string and `decisions`, `constraints`,
`done` and `remaining` lists (evidence is written on the claim's own line), and the sibling keys
`handoff_state_count` / `handoff_state_hash` beside the list are the bookkeeping (how many
exchanges are folded in, and a cumulative fingerprint of all folded exchanges), all written
through the normal frontmatter parser in a single write. The hash is what makes the count
trustworthy — if any folded exchange was edited by hand and the fingerprint no longer matches,
every exchange counts as unreflected again rather than some being silently skipped. Do not edit
the two marker fields by hand; deleting them is safe (it only makes the next update resend more).

**Failure and races.** A failed, cancelled or rate-limited turn never triggers an update, and a
failed update call leaves both the field and the marker untouched, so the last good state stands
and the same exchanges are sent again on the next successful turn. Unreflected exchanges that
exceed one update's budget fold in oldest-first batches, and the marker advances only over
exchanges that were actually sent. Editing the field while an update is running discards that
update's result and keeps the edit. Turns that finish while an
update is in flight are coalesced into one follow-up update, and a write is deferred while the
next turn is already sending, so the update never lands mid-stream. Nothing here discards a
session on its own: switching sessions stays a manual `/recall` or `/new-session`, and no turn is
ever blocked waiting for an update.

**Resuming.** With a `handoff_state` field present, `/recall` forgets the session and then
embeds the state plus any exchanges not yet folded into it as the new session's first message,
instead of asking it to re-read the whole buffer. Unreflected exchanges are included, never
dropped silently (budget omissions are flagged in the prompt), and if the payload would be too
large, or there is no field, `/recall` keeps its original full-re-read behaviour. The field is
not `## summary`: the summary is a human-readable record regenerated from the whole
conversation, the handoff state is the machine-carried working state updated incrementally, and
the body section and the frontmatter field coexist without either one's update touching the other.
An earlier `/recall` rewrite embedded an existing summary plus the head and tail of the history
instead; it was reverted because that silent truncation dropped exactly the decisions and
constraints the state exists to preserve, which is why the fallback here is the full re-read
rather than a shortened payload.

## Diff

Each turn that runs a tool capable of touching a file takes a snapshot of the working tree as a
git tree object, and compares it against a second snapshot once the response completes. A turn
that only reads takes no snapshot, and the two fallback cases below use a lighter mechanism. The
resulting diff is stored under `.vibing/diffs/` and summarised in the chat as a one-line
`### Modified Files` section (`3 files changed: a.lua, b.lua, c.lua`); `gd` anywhere in that
section opens the patch viewer, whose own file list is where you pick between them. Under it, a
plain `Diff: <path>` line names the `.diff` file the turn saved. Saved `Patch:` lines pointing
to `.vibing/diffs/*.diff` and older hidden `<!-- patch: ... -->` comments remain readable.
`patch_finder.lua` accepts both labels and extensions, including paths containing spaces.

Because the comparison is between two states of the whole tree, it does not matter which tool
made the change — **a `sed -i`, a `mv`, or a formatter run through Bash shows up the same way an
`Edit` does**. Untracked files matched by `.gitignore` are excluded (that is what keeps the cost
down) — a file that is already tracked still shows its changes even if it matches an ignore
pattern, because `.gitignore` only governs what gets added. An ignored file that a write tool
reported anyway is still counted in `### Modified Files`, just without a patch section.
vibing.nvim's own `.vibing/` directory is the exception: it is excluded from both the snapshot and
the tool-event completion, whether or not you have git-ignored it — the chat files live there and
would otherwise report themselves as your changes.

Your index and working tree are never touched: the snapshot is built with `git add -A` against a
temporary index (`GIT_INDEX_FILE`), so it takes no `.git/index.lock` and cannot collide with git
commands you run yourself. Nothing is committed to any branch — the snapshot commits are held by
a short-lived `refs/worktree/vibing/<request>` ref that is deleted as soon as the turn's patch is
written.

Two cases fall back to a lighter mechanism that only backs up the files a write tool named
(so Bash-driven changes are missed there): a `working_dir` that is not inside a git repository,
and a turn whose write window overlapped another chat's in the same worktree — the tree is shared,
so a snapshot could not tell whose change was whose. **Both** overlapping turns fall back, not just
one, so a Bash-driven change made while two chats were working in the same worktree is missed by
both of their diffs. It is still on disk; `git status` shows it.

That overlap check only sees chats **inside one Neovim**. Two Neovim instances open on the same
worktree cannot see each other's turns, so each takes the snapshot path and may report the other's
changes as its own — all of them, not only the Bash-driven ones, because a tree comparison carries
every change made in that window whatever produced it. Note the asymmetry with the ref cleanup,
which does check for other live instances: deleting a ref another process is relying on is an
action, while this is a misreading, and a turn has no cross-process identity to compare in the
first place. This is accepted rather than solved; run concurrent chats in separate worktrees,
which is what `working_dir` and the `vibing-worktree-*` skills are for.

There is a third route, for failure rather than routing: if the snapshot itself cannot be read —
a worktree removed mid-turn, a permission or disk error — the turn falls back to the same lighter
mechanism, so a Bash-driven change may be missing from that turn's diff even in a git worktree.
When the fallback has nothing either, vibing.nvim says so rather than showing an empty result.

```lua
ui = {
  diff = {
    layout = "split",
    highlights = true,
    fill_char = "╱",
  },
},
```

### How `gd` renders a patch

`gd` opens the built-in float. Three panes: the turn's files on the
left, then that file's pre-turn text and the real file side by side in Neovim's own diff mode.
Both sides are syntax highlighted (the left pane borrows the right one's `filetype`, since a
scratch buffer has no name to infer it from), `]c` / `[c` move between changes, and `do` / `dp`
are a per-hunk revert. `r` reverts the selected file, `R` the whole patch, `<CR>` / `o` in the
file list opens the real file in a normal window and closes the float.

`s` switches to a **unified** view: the Before pane is closed and one buffer takes both panes'
width, with the file list unchanged beside it. Nothing is in diff mode there, so `]c`, `do` and the
folds do not apply — the Files pane's help list reflects that, and its `s` line names what pressing
it will switch _to_ rather than what you are looking at now. The choice is a view preference, so it
is remembered for the rest of the Neovim session rather than reset on each open; `diff.layout`
picks the starting side. An entry the float cannot show side by side falls back to the same unified
text without changing the layout, which is why the Before pane then explains itself instead of
disappearing.

The unified buffer holds **the source with its `+` / `-` column removed**, not the patch text. A
line carrying a leading `+` is no longer valid in its own language, so nothing would highlight it;
stripping the column lets the real file's `filetype` be set and the code read as code. The markers
move to a `'statuscolumn'` that also carries each line's number in the file it belongs to —
deletions numbered from before the turn, everything else from after. Added and removed lines then
get the same background tint as the side-by-side panes, and the changed characters inside them the
stronger one. Nothing here touches `.vibing/diffs/*.diff`; `r` and `R` still hand the file on
disk to `git apply --reverse`, and the `Diff:` line in the chat still points at a real patch.

Side by side gets its per-character spans from `'diffopt'`'s `inline:char`, which needs two windows
and so cannot run here. `char_diff.lua` produces the same thing by handing `vim.diff()` a string
with one character per line. It only runs where a run of deleted lines is followed by an equally
long run of added ones: pairing runs of different lengths off the top matches unrelated lines
against each other and paints confident, wrong spans, so those lines keep the line tint alone.

The right pane holds the **real file buffer**, not a copy — that is what makes `do` and editing
work. Two consequences are deliberate. The viewer's keys (`q`, `<Esc>`, `<Tab>`) are attached to
that buffer while the float is open and removed when it closes, so `q` is not left shadowed — `s`
is on that list too, the one single-letter key deliberately taken there, because switching views
is something you want while reading the diff and not only from the file list; and
`diff` is window-local, so closing the float leaves the file with no trace of having been viewed.
An entry with no real file to show — a file the turn deleted, a binary diff, or a pre-`base:`
header patch — falls back to the unified diff text in the right pane.

Three panes need width. Below roughly 120 columns the two diff panes get cramped; toggle to
unified (`s`) for a narrow screen. The file list adapts by showing the basename only —
the full path moves to the right pane's title, truncated from the left so the filename survives.

#### What the float does to diff options

Neovim's built-in diff is legible or not almost entirely because of `'diffopt'`, so the float sets
its own while it is open: `algorithm:histogram` and `linematch:60` for hunks that line up the way
you would align them by hand, `indent-heuristic`, and `inline:char` so the changed span inside a
line is highlighted rather than the whole line. Keys the list does not name — `iwhite`, `context`,
anything else you set — are carried through unchanged, and each key is applied separately so an
older Neovim that rejects one still gets the rest.

`diff.highlights` (default `true`) then colours the two panes itself, because the colourscheme's
own diff groups usually cannot do this job. Most set a **foreground** on `DiffAdd` / `DiffChange`,
which flattens every changed line to one colour and throws the syntax highlighting away — the
opposite of what a diff viewer wants. vibing defines background-only groups blended from the
colourscheme's own `Normal` background and its `Added` / `Removed` accents (line at 16%, changed
characters at 40%), so the result still belongs to your theme. Both views use the same groups, and
setting it to `false` returns each to its colourscheme: side by side to the theme's diff groups,
unified to plain `filetype=diff` patch text.

Vim's diff mode has no colour for "a deleted line": a line present in only one of the two buffers
is `DiffAdd` in **both** windows, and `DiffDelete` is only ever the filler. `winhighlight` is
window-local, which is what makes the VSCode look reachable — the Before pane points `DiffAdd`,
`DiffChange` and `DiffText` at the red set and the After pane at the green set, so the same diff
group reads as "removed" on the left and "added" on the right. `DiffTextAdd` (Neovim 0.11, the
inline span that exists on only one side) must be remapped alongside `DiffText`, or that one span
keeps the colourscheme's colour and stands out wrongly. Because it all travels through
`winhighlight`, your colourscheme is never written to and closing the float leaves nothing behind.

`'diffopt'` is a **global** option, so this is a real mutation of your session: the original string
is saved when the first pane enters diff mode and written back when the float closes. Nothing else
here is global. `diff.fill_char` goes on `'fillchars'`, which is window-local, so it reaches only
the two panes; the default `-` fills a deleted region with a wall of dashes, and `╱` reads as
absence instead. Folding over unchanged code is not configured at all — setting `'diff'` gives a
window `foldmethod=diff` on its own, and `'diffopt'`'s own `context` (6 by default) decides how
much context survives around each change.

The Before pane's text is recovered by reverse-applying the patch to a throwaway copy of the file
(`core/utils/patch_text.lua`); the working tree and your index are never touched. Three cases
cannot produce one, and the float shows the unified view instead of a side-by-side that would have
nothing on its left: a binary diff, a file edited since the turn (the reverse apply no longer
matches its context — this is a real answer, not a bug, since the displayed base would otherwise
be wrong), and the pre-`base:` header patches the removed mote integration wrote.

> **The `mini.diff` inline viewer has been removed**, along with `diff.viewer` and
> `:VibingDiffClear`. `gd` always opens the float, which shows the whole turn at once and controls
> its own window options; the inline view was at the mercy of mini.diff's `view.style` (with
> `style = "number"` and a sign column already taken by gitsigns, a large change was hard to read),
> and mini.diff is no longer a dependency, optional or otherwise. A leftover `diff.viewer` in
> `setup()` warns once and is ignored.

## Permissions

```lua
permissions = {
  mode = "acceptEdits", -- Permission mode
  -- "default": ask for confirmation each time
  -- "acceptEdits": auto-approve Edit/Write (recommended)
  -- "plan": forwarded to the CLI as --permission-mode plan
  --         (read-only planning enforced by the CLI itself)
  -- "auto": approve everything not matched by the deny
  --         list / deny rules
  -- "dontAsk": deny instead of prompting
  -- "bypassPermissions": auto-approve all (use with caution)

  allow = { -- Tools to allow (empty = allow all except denied)
    "Read",
    "Edit",
    "Write",
    "Glob",
    "Grep",
    "Skill",
    "StructuredOutput",
    -- Add "Task" (or "Agent" — same launcher, newer CLI name) to let a chat
    -- spawn subagents. Left out by default: a subagent runs a whole nested
    -- session with these same permissions, unattended.
  },

  deny = { "Bash" }, -- Tools to deny (takes precedence over allow)

  ask = {}, -- Tools requiring confirmation before each use

  rules = {}, -- Granular rules — see next section
},
```

The Codex sandbox profile options that used to sit here are `ai.agents.codex.extensions.*` — see
[Agent Options](#agent-options).

Valid tool names: `Read`, `Edit`, `Write`, `Bash`, `Glob`, `Grep`, `WebSearch`, `WebFetch`,
`Skill`, `StructuredOutput`. Bash command patterns (`Bash(git:*)`) and MCP tool names
(`mcp__server__tool`) are also accepted in the lists.

Two built-in behaviors to be aware of:

- `Read`, `Skill`, and `StructuredOutput` are **always allowed** regardless of the allow list
  (they can still be blocked via `deny`).
- `Skill` is automatically appended to `allow` unless you put it in `deny` or `ask`.
- `nvim_job_start`, and `nvim_execute` when the Ex command runs a shell, are judged as `Bash`.
  The default `deny = { "Bash" }` denies them. Allow a command with the same `Bash(prefix:*)`
  pattern you would use for the Bash tool. Because nothing checks an MCP tool after vibing.nvim,
  a prefix rule does not cover an Ex line containing a shell operator or a Vim expansion (`;`,
  `|`, `&`, `` ` ``, `$`, `<`, `>`, `%`, `#`, `!`); that line asks unless all of `Bash` is
  allowed. A job's `env` is judged as `NAME=value` in front of the argv, so `Bash(npm:*)` does
  not cover a job that sets `PATH`. Ordinary Ex commands such as `:write` and `:edit` are
  unchanged. The recognized forms, and the ones that are not (`:source`, `:luafile`, plugin user
  commands, code built at runtime), are listed in
  `lua/vibing/infrastructure/permissions/shell_command.lua`. It is not a sandbox.

### Project-local Codex permission profiles

Codex normally discovers project configuration only at `.codex/config.toml`; it cannot be pointed
at an arbitrary config file. vibing.nvim bridges that gap for permissions: when
`ai.agents.codex.extensions.profile_file` exists, it reads the file and passes its effective values as
per-run `-c` overrides to both a new `codex exec` session and every `resume`. The default path is
`.vibing/codex-permissions.toml`, relative to the request working directory. vibing.nvim creates
that file when it initializes the project's `.vibing/` directory, and also backfills it when the
directory already exists but the file does not. Existing files, including empty ones, are never
overwritten. A worktree without its own copy falls back to the project root where Neovim started
only when both paths belong to the same Git repository. That shares one ignored policy across the
project's worktrees without leaking it into an unrelated project.

The file uses Codex's normal permission-profile table form. Values must be single-line TOML
scalars; this covers the current permission schema while keeping the loader permission-only. The
generated default allows normal workspace edits and Git metadata writes:

```toml
default_permissions = "vibing-project"

[permissions.vibing-project]
description = "Workspace editing with Git metadata access"
extends = ":workspace"

[permissions.vibing-project.filesystem.":workspace_roots"]
".git" = "write"

[permissions.vibing-project.network]
enabled = true
```

Network access is enabled in the generated default. To customize the complete initial profile,
set `ai.agents.codex.extensions.profile_content` to a TOML string. It is consulted only when the file is
created; existing profiles are never overwritten:

```lua
require("vibing").setup({
  ai = {
    agents = {
      codex = {
        extensions = {
          profile_content = [[
default_permissions = ":read-only"
]],
        },
      },
    },
  },
})
```

The loader accepts only `default_permissions`, `[permissions.*]`, and
`features.network_proxy`. It rejects `:danger-full-access`; select `bypassPermissions` explicitly
when full access is genuinely intended. Deleting the generated file causes it to be recreated on
the next project initialization; leave it empty to preserve the previous Codex behavior
(`workspace-write` for a new ordinary session), or set `ai.agents.codex.extensions.profile_file = false` to disable
loading it. `plan` and lightweight utility calls stay read-only, while explicit
`bypassPermissions` still wins over the project profile.

In a linked Git worktree, `.git` is a file that points outside the checkout. When the selected
profile grants `.git = "write"`, vibing.nvim resolves Git's common metadata directory and adds the
same write rule there. This lets `git add`, `commit`, branch and worktree operations behave the same
in a main checkout and a linked worktree without granting write access to the main working tree.

Permission files are read locally and converted into deterministically sorted command arguments;
their path and source text are not inserted into the model prompt. Keeping the effective profile
unchanged therefore keeps the permission portion of the prompt-cache prefix unchanged. Editing
the effective profile can change that prefix, as it should. The file is read before each ordinary
turn, so edits take effect without restarting Neovim.

Two boundaries remain separate:

- Do not keep `sandbox_mode` or `sandbox_workspace_write` in any loaded Codex config, because
  Codex gives those legacy settings precedence over permission profiles.
- The profile controls Codex's OS sandbox. vibing.nvim's tool permissions still apply, so `Bash`
  must also be allowed in the chat before Codex can run Git commands.

This file can grant local filesystem and network access. `.vibing/` is normally git-ignored, and
locally generated, untracked profiles load automatically. A repository can nevertheless force-add
an ignored file, so Git-tracked profiles fail closed by default. After reviewing one, set
`ai.agents.codex.extensions.allow_tracked_profile = true` to trust it explicitly.

## Granular Permission Rules

Fine-grained control based on tool inputs:

```lua
permissions = {
  mode = "default",
  rules = {
    -- Allow reading specific paths
    { tools = { "Read" }, paths = { "src/**", "tests/**" }, action = "allow" },

    -- Deny writes to sensitive files, with a custom message
    {
      tools = { "Write", "Edit" },
      paths = { ".env", "*.secret" },
      action = "deny",
      message = "Cannot modify sensitive files",
    },

    -- Allow specific Bash commands (exact base-command match)
    { tools = { "Bash" }, commands = { "npm", "yarn" }, action = "allow" },

    -- Deny dangerous Bash command patterns (Lua patterns — escape "-" as "%-")
    { tools = { "Bash" }, patterns = { "^rm %-rf", "^sudo" }, action = "deny" },

    -- Restrict web fetches to specific domains
    { tools = { "WebFetch" }, domains = { "github.com", "*.npmjs.com" }, action = "allow" },
  },
},
```

Field reference:

| Field      | Applies to                                              | Matching                                                                                                         |
| ---------- | ------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `tools`    | any                                                     | Exact tool-name match                                                                                            |
| `paths`    | tools whose input has a file path (Read/Write/Edit/...) | Glob: `*` (single dir), `**` (recursive); paths are normalized to absolute, symlink-resolved form first          |
| `commands` | `Bash` only                                             | Exact match against the base command (first word)                                                                |
| `patterns` | `Bash` only                                             | **Lua patterns**, not regex — escape `-` as `%-` (e.g. `"^rm %-rf"`). Patterns longer than 500 chars are ignored |
| `domains`  | `WebFetch` only                                         | Domain match with `*.` wildcard support                                                                          |
| `action`   | —                                                       | `"allow"` or `"deny"`                                                                                            |
| `message`  | —                                                       | Shown when a `deny` rule blocks a call                                                                           |

Evaluation notes:

- `deny` rules run **before** the permission mode, the tool-level lists, and any session-level
  grant, so a denied call stays denied under `mode = "auto"`, for always-allowed tools, and after
  an "allow for this session" approval. `mode = "bypassPermissions"` is the one deliberate way
  past them.
- `allow` rules are evaluated **after** the tool-level `allow`/`ask` lists.
- A rule whose condition doesn't apply to the tool's input (e.g. `paths` on a `Bash` call)
  is skipped.

## Default Deny Rules

vibing.nvim ships deny rules for a small set of destructive Bash commands, enabled by default:

```lua
permissions = {
  default_deny_rules = true, -- set to false to ship nothing and rely on your own rules
},
```

| Blocked                              | Examples                                                      |
| ------------------------------------ | ------------------------------------------------------------- |
| Recursive deletion of `/` or `$HOME` | `rm -rf /`, `rm -rf /*`, `rm -rf ~`, `rm -rf $HOME`           |
| Privilege escalation                 | `sudo ...`, `doas ...`                                        |
| Raw device writes                    | `dd ... of=/dev/sda`, `mkfs.ext4 /dev/sda1`                   |
| World-writable trees                 | `chmod -R 777 .`, `chmod 777 -R .`                            |
| Force-pushing main/master            | `git push --force origin main` (`--force-with-lease` is fine) |

They match after shell separators **and after newlines**, so both `cd /tmp && sudo rm -rf /` and a
`sudo` on the second line of a multi-line script are caught — the Bash tool hands a whole script
over as one command. The full list lives in
`lua/vibing/core/constants/destructive_commands.lua`.

Known gaps — these are a safety net, not a sandbox:

- Split short flags (`rm -r -f /`) and obfuscation (`$(echo rm) -rf /`) are not matched. Combined
  short flags (`-rf`), GNU longform (`--recursive`) and quoted targets (`rm -rf "$HOME"`) are.
- Flag order does not matter. GNU `getopt_long` permutes options, so `rm / -rf` and
  `chmod 777 -R .` run exactly as their flag-first spellings do and are matched the same way.
- `dd` is judged by its write target only: `dd ... of=/dev/...` is blocked, an ordinary
  file-to-file copy such as `dd if=backup.img of=backup2.img` is not.
- Matching never reaches across a newline to assemble a hit from two different lines, but it
  cannot tell a real command from the same text quoted inside an `echo` on its own line.
- Matching is case-sensitive; every command covered here is a lowercase Unix command name.
- A bare `git push --force` is allowed, because a pattern cannot know which branch it lands on.
  Naming the branch is caught in either flag order (`--force origin main` and `origin main
--force`), and a branch that merely starts with main/master (`main-v2`) is not.
- `permissions.deny`/`allow` cannot switch off an individual bundled rule; use
  `default_deny_rules = false` and re-add the ones you want to `rules`.

The point is that the boundary is drawn in the environment rather than in an approval prompt:
prompts are approved reflexively most of the time, so they are a last line of defence, not the
primary one.

## Starting Background Jobs Without a Prompt

```lua
permissions = {
  trust_background_jobs = true, -- default false
}
```

`nvim_job_start` is judged as `Bash`, so with `Bash` outside the allow list every job asks. With
this on, a job skips the `Bash` allow-list and ask-list check and is allowed.

- The `Bash` deny list, the deny rules (including the bundled destructive-command rules) and the
  detach check (`&`, `nohup`, `setsid`, `disown`) still run first and still refuse.
- `nvim_execute` of a shell Ex command (`:!ls`) is not covered; it keeps following the `Bash` rules.
- It does not widen an exclusive tool set a background agent was given.
- A job can run any program, so this is a grant of arbitrary command execution limited only by the
  deny rules above. Leave it off unless prompts for jobs are the thing in your way.

## How Long an Approval Prompt Stays Open

```lua
permissions = {
  approval_wait_sec = 900, -- 15 minutes; values below 30 are raised to 30
},
```

One number, and **the same one for every backend**. Three deadlines are derived from it
(`lua/vibing/infrastructure/hooks/wait_budget.lua`) and must stay in this order:

| Derived                      | Default | What gives up there                                          |
| ---------------------------- | ------- | ------------------------------------------------------------ |
| `approval_wait_sec`          | 900s    | vibing.nvim writes a deny and the turn falls back to a retry |
| `pre-tool-use.sh`'s own wait | 930s    | the script exits 2 — fail closed — if Neovim never answered  |
| each backend's `timeout`     | 990s    | **never reached; the CLI fails _open_ here**                 |

The last row is why the ordering matters rather than being tidiness. Measured against claude
2.1.236 and copilot 1.0.85: a PreToolUse hook that outlives the CLI's _own_ configured timeout is
ignored and **the tool runs with no verdict at all**. Everything above exists so that the CLI is
never the one to give up. `handbook/architecture/approval-without-kill.md` has the measurements.

Raising this is not free: a wait that crosses the 55/60-minute prompt-cache TTL re-pays the whole
prefix on resume, and a resident process (`ai.agents.claude.process = "duplex"`) holds ~200MB of RSS
for the duration. 15 minutes covers "the user stepped away and is coming back"; longer absences are
what the fallback is for.

The script's deadline reaches it in the CLI child's environment, alongside the RPC port. A
**resident duplex process is handed its environment once, at spawn**, so changing this setting
takes effect on the next process rather than the next turn — reopen the chat, or let the five
minute idle timer reclaim it. Oneshot chats (the default) pick it up on the next message.

### Codex's own approval requests

Codex has a second approval channel of its own, separate from vibing.nvim's PreToolUse gate. The
hook decides _may this tool run at all_; Codex's own request asks _may this call leave Codex's
sandbox_ — which is the only way to run something the sandbox blocks (Chrome via Mach IPC,
`xcrun simctl`, and anything else that needs a service outside the workspace).

```lua
ai = {
  agents = {
    codex = {
      extensions = {
        approval_policy = "on-request",
      },
    },
  },
},
```

`"on-request"` lets Codex ask when it wants to escalate, `"on-failure"` only after the sandbox
refuses, `"never"` not at all. `"untrusted"` is not accepted: Codex 0.160 removed it and now
refuses to start when it is set.

With `""` (the default) what happens depends on the transport, and the difference is not tidiness.
A **one-shot** call passes no override, so your own `config.toml` decides — byte-for-byte the argv
before this option existed. A **duplex** chat sends `"never"`: a request this transport cannot put
in front of a human is declined (no chat to ask, or a configured wait longer than the backend was
measured to tolerate), so leaving the policy at Codex's own default would turn a sandboxed action
into a silent denial instead of something vibing.nvim's hook and permission rules get to decide.

Two things it deliberately does **not** do:

- **It does not override `permission_mode`.** A chat in `bypassPermissions` still asks nothing and
  one in `plan` still writes nothing; those are explicit statements about that chat.
- **Answering one of these grants nothing in `permissions.allow` / `permissions.deny`.** The human
  said yes to Codex's sandbox, not to vibing.nvim's permission list, and the answer is routed so
  that it cannot reach the session lists at all.

The prompt is the ordinary `⚠️  Tool approval required` block, with the options Codex itself
offered (`accept`, `cancel`, the exec-policy amendment it proposes when it has one) plus `decline`,
which refuses that one call and leaves the turn running. When Codex omits the offered list
(as in 0.162.0), the prompt provides `accept`, `decline` and `cancel`. The request is held open while you decide,
for the same `permissions.approval_wait_sec` as every other prompt — measured as safe to 960s
against codex-cli 0.160.1 by `tests/perf/codex_approval_answer_after_delay.sh`. Raise
`approval_wait_sec` past that and the waiting turns **off** for this channel rather than waiting
past the evidence.

Both prompts can appear for one command, in sequence: the hook asks first, and only if it allows
does Codex get as far as asking about its sandbox. A hook denial means Codex never asks at all.

#### Answering them without a human

```lua
ai = {
  agents = {
    codex = {
      extensions = {
        auto_approve = true,
      },
    },
  },
},
```

`auto_approve` replies `accept` to these requests instead of drawing a prompt. What makes that a
defensible default to _choose_ — it is still `false` out of the box — is the sequence just above:
by the time one of these arrives, vibing.nvim's own gate has already allowed the call. So the flag
removes the **second** ask about something `permissions` passed, not the only one.
`permissions.ask` and `permissions.deny` keep prompting and keep refusing, one layer up, which is
where a rule like `Bash(rm:*)` lives.

It is off by default because the two questions are genuinely different: a user may want `Bash`
allowed inside the sandbox and gated on the way **out** of it — a worktree chat reaching into the
main checkout is the usual shape. Turning this on says that distinction is not one you want to be
asked about.

Three things it deliberately does not do:

- **It prefers plain `accept` over every other `accept…`.** The variants outlive the call —
  `accept_with_execpolicy_amendment` writes a command pattern into Codex's own policy and
  `accept_for_session` grants the rest of the thread. A human picking one of those has read what it
  would remember; a flag has not, so it takes the narrowest option that lets the call run.
- **A request offering no `accept…` at all still reaches you.** It is not turned into a `decline`;
  turning the flag on must not _lose_ an approval you could have granted by hand.
- **It grants nothing in `permissions.allow`**, exactly as answering one by hand grants nothing.

Because it needs no chat to draw in, it also answers requests the human path would have had to
decline for want of somewhere to ask — a wait budget longer than the backend was measured to
tolerate, or a turn whose chat has gone away.

##### Keeping some of them

`auto_approve_ask` is the exception list, written in the same grammar as `permissions.ask` and
evaluated by the same `matchers.matches_permission`:

```lua
ai = {
  agents = {
    codex = {
      extensions = {
        auto_approve = true,
        auto_approve_ask = { "Bash(git push)", "Bash(rm:*)" },
      },
    },
  },
},
```

It is a **separate list from `permissions.ask`** because the two answer different questions.
`permissions.ask` decides whether the tool may run at all, and has already said yes by the time
this one is consulted; this one decides whether running it _outside Codex's sandbox_ is worth a
look. A command can be fine inside the workspace and worth a glance on the way out of it — which
is the entire reason there is a second gate to configure.

Every entry can only ever send a request **to** a human; there is no entry that approves one. So a
rule that fails to match costs exactly what `auto_approve` already cost, and the failure direction
of a mistake in this list is one extra prompt. For a file change, **every** path in the patch is
tested rather than the first — matching only the first is evadable by patch ordering — and each
path is tested under both `Edit` and `Write`, since the request does not say which one Codex would
have called it.

**`Tool(x:*)` compares only the command's first word.** So `Bash(git push:*)` matches nothing,
ever; the form that works is `Bash(git push)`, which matches that prefix. This is a property of
`matchers.lua` shared with `permissions.allow` / `ask` / `deny`, where widening it would start
_allowing_ calls an existing rule does not allow today — so it is not changed here. A rule in this
list that cannot fire is warned about once instead of failing silently.

The policy travels as a `-c` override fixed at process spawn, so on `process = "duplex"` changing
it reaches the next process rather than the next turn — the argv is the reuse key, so a changed
value starts a fresh one by itself.

## MCP

Enables the RPC server that the bundled `vibing-nvim` MCP server connects to (see the README's
Installation section for how the MCP server itself is installed via the Claude Code plugin):

```lua
integrations = {
  nvim = {
    enabled = true,
    port = 9876,
  },
},
```

## Node.js Executable

Node is only needed to build the MCP server at install time; nothing vibing.nvim does at runtime
spawns it. `VIBING_NODE_EXECUTABLE` picks the binary `build.sh` uses:

```bash
VIBING_NODE_EXECUTABLE=/usr/local/bin/bun ./build.sh
```

Or in your lazy.nvim spec:

```lua
{
  "shabaraba/vibing.nvim",
  build = "VIBING_NODE_EXECUTABLE=/usr/local/bin/bun ./build.sh",
},
```

## Language

Configure AI response language:

```lua
-- All responses in Japanese
require("vibing").setup({ chat = { language = "ja" } })

-- Alternative: chat responses can use a different language from helper responses
require("vibing").setup({
  chat = { language = { default = "en", chat = "ja" } },
})
```

## Project System Prompt

`.vibing/system-prompt.md` holds instructions that apply to every chat in this project. The file
is created empty the first time a chat is saved into the project, and its contents are appended to
the system prompt of every request.

```markdown
Prefer `pnpm` over `npm` in this repository.
Generated files live under `src/generated/` — never edit them by hand.
```

Notes:

- Edits take effect from the **next message**; there is no reload command.
- The system prompt is part of the prompt cache's forward prefix, so editing the file invalidates
  the cached prefix once. Leaving it untouched keeps the cache intact across turns.
- An empty or whitespace-only file is treated as "not set" and adds nothing to the request.
- Content over 8 KiB is truncated (with a warning) to keep it from dominating every request.
- Utility calls (title generation, summarize, daily summary) do not receive it.
- The file is read from the project root Neovim was started in, and is not committed
  (`.vibing/` is git-ignored) — it is per-checkout, not shared with collaborators.
- A chat with a `working_dir` (a worktree under `.vibing/worktrees/<branch>/`) uses that
  directory's `.vibing/system-prompt.md` when it exists and has content, and otherwise falls back
  to the project root's file — so a worktree can override the project prompt without having to
  copy it.

## Debugger (nvim-dap)

```lua
integrations = {
  dap = {
    enabled = false, -- Subscribe to nvim-dap's stopped event.
    -- Everything below is inert until this is true; the MCP
    -- nvim_dap_* tools work regardless, on demand.
    auto_analyze_on_error = true, -- Analyze automatically when the program stops on an
    -- exception — something is already wrong there
    auto_analyze_on_breakpoint = false, -- ...but not on an ordinary breakpoint, which you placed
    -- on purpose and may hit in a loop
  },
},
```

`:VibingDebugAnalyze` and `:VibingDebugHelp` work without `enabled`; the flag only controls whether
stopping fires a request by itself. Requires [nvim-dap](https://github.com/mfussenegger/nvim-dap);
without it, both commands and all `nvim_dap_*` tools say so rather than failing.

What gets sent is only the request — never a dump of the stack and variables. The agent pulls
whatever depth it needs through the tools, so a large object graph never lands in the prompt
uninvited. See `.claude/rules/features.md` → "Debugger Analysis".

## Sidebar Marks (pile.nvim)

With [pile.nvim](https://github.com/shabaraba/pile.nvim) installed, every open chat buffer is marked
in its sidebar, so a chat is told apart from an ordinary file. The mark follows the chat's status:

| Status             | Default | Highlight         |
| ------------------ | ------- | ----------------- |
| `idle`             | `○`     | `Comment`         |
| `responding`       | `⟳`     | `DiagnosticInfo`  |
| `waiting_approval` | `◐`     | `DiagnosticWarn`  |
| `asked_question`   | `◆`     | `DiagnosticHint`  |
| `error`            | `✖`     | `DiagnosticError` |

The glyphs avoid pile's own `●` (unsaved) and the git status letters, and each is one cell wide. The
mark is set when the chat opens and updated as its status changes. A buffer that is not a chat has
no mark. Matching is by feature: a missing `pile`, or one without the three mark functions
(`register_mark_provider`, `unregister_mark_provider`, `refresh`), is ignored silently.

```lua
integrations = {
  pile = {
    enabled = true, -- set false to turn off every pile feature below
    marks = {       -- optional; keys: idle, responding, waiting_approval, asked_question, error
      -- a table overrides the default; each of its fields falls back to the default
      responding = { text = "⟳", hl = "DiagnosticInfo" },
      -- false hides the mark for that status
      idle = false,
    },
    worktree_groups = true, -- set false to leave worktree chats out of pile groups
  },
},
```

### Adding sidebar buffers to the chat context

The same integration registers a pile sidebar action, `vibing.add-context`, that adds the buffer
under the cursor, the visually selected buffers, or — on a header line — the whole group to the chat
context, like `:VibingContext`. Buffers with no readable file (scratch buffers, the chat buffer
itself) are skipped and named in a warning. A `pile` without `register_action` /
`unregister_action` is ignored silently.

```lua
integrations = {
  pile = {
    context = {
      keys = "gC", -- one key; false maps nothing
    },
  },
},
```

`integrations.pile.enabled = false` also turns this off. The key can instead be changed from pile's
side with its `actions` option, under the name `vibing.add-context`. A key the sidebar already uses
(`dd`, `p`, `<CR>` ...) keeps its built-in meaning, so choose another.

### Opening a turn's files as a group

`:VibingPileModifiedFiles` is the only entry point: no keymap, no automatic tab. The file list comes
from the `Diff:` patch of the turn under the cursor (else the chat's last turn, which the
notification states), not from the `### Modified Files` line, which names only the first three
files. The group is `vibing: <chat file stem>`, created with `focus = false`. A second run finds it
by name and adds, removes and reorders (add first, so the group never empties) rather than creating
a tab. It needs `create_group`,
`find_group`, `add_to_group`, `remove_from_group`, `set_group_order` and `get_groups`; otherwise the
command notifies and does nothing. `integrations.pile.enabled = false` stops it too, with a notification.
The name is checked against an in-process registry of which chat file owns which name: a second
chat with the same stem gets `[<parent dir>]`, then `[<sha256 prefix>]`. The registry is not
persisted, so after a restart the first chat to run claims the plain name.

### Worktree groups

A chat whose `working_dir` is a worktree under `.vibing/worktrees/<branch>/` is put in a pile group
(a tab) named `<branch>`. The group is created on the first such chat and reused by the next ones,
so two chats on one worktree make one group. Files a turn of that chat changed inside the worktree
are added to the same group (deleted files are skipped).

The group is created with `focus = false`, so the current tab, buffer and layout stay as they are.
A chat is put in its group when it opens and when a turn ends, which is how a chat that enters a
worktree mid-conversation (`working_dir` written at the end of the turn) joins. Matching is by
feature: a missing `pile`, or one without `create_group`, `find_group` and `add_to_group`, is
ignored silently. When a `pile` that has them answers a call with an error (for example a refused
`create_group`), a warning with pile's message is shown once per message.

A chat is never taken out of a group: one whose `working_dir` moves to another
worktree joins the new group and stays in the old one, and nothing is removed when the chat or the
worktree goes away.

## Daily Summary

Settings for `:VibingDailySummary` / `:VibingDailySummaryAll`:

```lua
chat = {
  daily_summary = {
    save_dir = nil, -- nil: auto-detect from the chat save directory
    --      (".../chat/" becomes ".../daily/", otherwise "daily/" is appended)
    -- string: custom path (relative, absolute, or vim.fn.expand("~/..."))

    search_dirs = {}, -- Directories for :VibingDailySummaryAll
    -- {} (default): search the standard locations (project .vibing/chat,
    --     user data dir, chat.storage.path)
    -- { "~/workspaces" }: search ONLY the listed directories.
    --     Each entry is scanned for `.vibing` directories (max depth 5,
    --     skipping node_modules/.git/build/dist) and chat files are
    --     collected from their chat/ subdirectories.

    file_finder_strategy = "auto", -- File search backend
    -- "auto": pick the best available tool
    -- "fd" | "find" | "locate" | "ripgrep": force one
  },
},
```

**Usage:**

```vim
:VibingDailySummary [YYYY-MM-DD]     " Current project's chats only (default: today)
:VibingDailySummaryAll [YYYY-MM-DD]  " search_dirs if configured, otherwise default locations
```

Summary files are saved as `YYYY-MM-DD.md` with YAML frontmatter (date, source files, total
messages).

## Chat Profiles and Worker Defaults

`ai.profiles` defines named chat profiles as a list. The built-ins are `default` (all tools),
`focused` (Bash, Read, Edit, Write, Glob, Grep) and `reviewer` (Read, Glob, Grep, Bash).
Entries named after built-ins override individual fields. `ToolSearch` is always included;
MCP tools are unaffected. Select a profile with frontmatter `profile:`, `/profile`, or
`nvim_chat_create`'s `profile` argument.

```lua
ai = {
  profiles = {
    {
      name = "implementer",
      description = "Implements a specified change",
      agent = "claude", model = "sonnet", effort = "medium",
      tools = { "Bash", "Read", "Edit", "Write", "Glob", "Grep" },
      setting_sources = { "user", "local" },
      context_files = { ".vibing/implementer.md" },
    },
  },
},
automation = {
  orchestration = { worker_defaults = { model = "sonnet", profile = "focused" } },
},
```

Every profile requires `name`; other fields are optional. `tools`, `setting_sources` and
`context_files` apply to Claude. Dropping `project` excludes project rules, skills and settings;
provide the required instructions in the brief or context files. Tools and setting sources
change on the next message; context files remain in Claude's first-message prompt snapshot.
Worker creation resolves each choice as explicit argument, then profile, then worker defaults,
then ordinary chat defaults. The default profile list and worker defaults are empty.
