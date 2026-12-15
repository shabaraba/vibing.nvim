--- Argv for the Pi coding agent, for the parts the declarative request spec cannot state.
--- @module vibing.infrastructure.adapter.modules.pi_command_builder

local Notify = require("vibing.core.utils.notify")
local PiAgentDir = require("vibing.infrastructure.adapter.modules.pi_agent_dir")
local PiMcpServers = require("vibing.infrastructure.adapter.modules.pi_mcp_servers")
local PiVersion = require("vibing.infrastructure.adapter.modules.pi_version")
local RequestBuilder = require("vibing.infrastructure.adapter.modules.request_builder")

local M = {}

--- The read-only subset of Pi's built-in tools, by Pi's own names (`pi --help`).
---
--- `--tools` is an allowlist over built-in, extension and custom tools alike, so naming these is
--- how a Pi run is made unable to change anything.
--- @type string
local READ_ONLY_TOOLS = "read,grep,find,ls"

--- The same, plus the two web tools `pi-extension/src/index.ts` registers.
---
--- `plan` is "do not change anything", not "do not look anything up" — claude's plan mode allows
--- `WebFetch` and `WebSearch` for the same reason, and a plan written without being able to read
--- the linked issue is the worse failure. The list above deliberately does **not** grow to match:
--- that one is for a turn whose permission gate failed to load, where `read` plus an outbound URL
--- is an exfiltration channel with nothing looking at it, and `read` alone is not.
--- @type string
local PLAN_TOOLS = READ_ONLY_TOOLS .. ",web_fetch,web_search"

--- What a lightweight call is fenced with (`core/types.lua`: no tools, no project config, no user
--- MCP servers, no hooks, `utility_model`).
---
--- `--no-tools` is the whole of the first clause: Pi documents it as disabling built-in *and*
--- extension tools, so unlike copilot there is no empty-list-is-ignored hazard to work around. The
--- rest of the list is the project-config half — `AGENTS.md`/`CLAUDE.md` discovery, skills, prompt
--- templates and any extension the user installed — and `--no-approve` refuses project-local files
--- outright rather than trusting them for a call the user did not make. `--no-session` keeps a
--- title generation from leaving a session file behind.
--- @type string[]
M.LIGHTWEIGHT_ARGS = {
  "--no-tools",
  "--no-context-files",
  "--no-skills",
  "--no-extensions",
  "--no-prompt-templates",
  "--no-approve",
  "--no-session",
}

local MISSING_MESSAGE = "Pi CLI not found. Install it from https://pi.dev, or set ai.agents.pi.path."
M.BINARY = { name = "pi", missing = MISSING_MESSAGE }

function M._reset_path_cache()
  RequestBuilder.reset_binary(require("vibing.infrastructure.adapter.backends.pi").request)
end

--- `--provider <name>`, when one is configured.
---
--- Empty means "let Pi choose", which is Pi's own default — and for a local endpoint it is usually
--- the wrong one. `--model` is a fuzzy pattern matched over Pi's built-in cloud catalogue as well
--- as the user's `models.json`, so an unqualified `model: qwen` resolves to a cloud model and the
--- turn dies on a missing API key. Naming the provider confines the match to it, and makes an
--- unmatched id a passthrough custom id rather than an error — which is what lets any model the
--- endpoint can serve be chosen from `model:` alone. Measured on Pi 0.87.1; the table is in
--- `handbook/configuration.md` → "Model selection belongs to Pi".
--- @param ctx Vibing.RequestContext
--- @return string[]
function M.provider_args(ctx)
  local provider = vim.tbl_get(ctx.config or {}, "ai", "agents", "pi", "extensions", "provider")
  if type(provider) ~= "string" or provider == "" then
    return {}
  end
  if not require("vibing.infrastructure.adapter.modules.non_claude_model").resolve(ctx.opts, ctx.config) then
    local helpers = ctx.opts and (ctx.opts.lightweight or ctx.opts._ai_purpose == "helpers")
    error("Pi provider requires a model; configure " .. (helpers and "ai.helpers.model" or "ai.chat.model or chat model frontmatter"))
  end
  return { "--provider", provider }
end

--- @param ctx Vibing.RequestContext
--- @return string[]
function M.version_args(ctx)
  local version = PiVersion.get(ctx.config)
  if version and not PiVersion.at_least(version, PiVersion.MINIMUM) then
    PiVersion.invalidate(ctx.config)
    error(
      string.format(
        "Pi %s is too old. vibing.nvim requires Pi %s or newer; upgrade from https://pi.dev",
        PiVersion.format(version),
        PiVersion.format(PiVersion.MINIMUM)
      )
    )
  end
  return {}
end

--- @param config Vibing.Config
--- @return string[]
local function no_mcp(config)
  return PiVersion.supports_mcp(config) and { "--no-mcp" } or {}
end

--- Pi's user/project MCP configuration is opt-out through the common agent setting.
function M.mcp_args(ctx)
  if vim.tbl_get(ctx.config or {}, "ai", "agents", "pi", "mcp", "enabled") == false then
    return no_mcp(ctx.config)
  end
  return {}
end

--- @param ctx Vibing.RequestContext
--- @return string[]
function M.lightweight_mcp_args(ctx)
  return no_mcp(ctx.config)
end

--- @type string
M.EXTRA_TOOLS = "grep,find,ls,todo_write,task"

--- Which session this run continues, and whether it forks.
---
--- An `extra` rather than the `resume` primitive because Pi's fork is a *different flag* carrying
--- the same id (`--fork <id>`), not an extra flag alongside `--session-id`. The primitive's `fork`
--- modifier appends, which here would name the session twice and ask Pi to both continue and fork
--- it.
--- @param ctx Vibing.RequestContext
--- @return string[]
function M.session_args(ctx)
  local session_id = ctx.session_id
  if not session_id or session_id == "" then
    return {}
  end
  if ctx.opts and ctx.opts._is_fork then
    return { "--fork", session_id }
  end
  return { "--session-id", session_id }
end

--- Which tools this run may have.
---
--- Pi has no permission modes, no sandbox and no approval prompt: the gate is entirely
--- vibing.nvim's, through the extension named by `ctx.hook_arg`. So this function answers the only
--- question Pi's own argv can express — *which tools exist at all* — for the two cases where the
--- answer is not "all of them".
---
--- **`plan`.** Pi has no concept of it. Every other backend maps the mode onto something its CLI
--- understands; here the only way to make "do not change anything" true is to take the writing
--- tools away. Left unmapped, `plan` would be an ordinary editing session with a reassuring label,
--- which is worse than not offering the mode at all.
---
--- **No gate.** `cli_adapter` warns and carries on when a transport fails to install, which is the
--- right trade for a CLI that still has its own approval gate underneath. Pi has none, so the same
--- turn would run `bash` and `write` with the user's `permissions.deny` rules silently inert. It
--- degrades to the read-only set instead — visible to the model, which loses the tools, and
--- announced once to the user.
---
--- bypassPermissions is the one exception, and deliberately: there the user has said "do not gate
--- me", so there are no rules being silently skipped and overriding them would be us ignoring an
--- explicit instruction. What is lost there is the git-snapshot baseline the same round trip takes,
--- so the warning says that instead.
--- @param ctx Vibing.RequestContext
--- @return string[]
function M.permission_args(ctx)
  local mode = (ctx.opts or {}).permission_mode or "default"

  if not ctx.hook_arg then
    if mode == "bypassPermissions" then
      Notify.warn_once(
        "pi_bridge_missing_bypass",
        "Pi is running without vibing.nvim's permission bridge, so this turn produces no "
          .. "### Modified Files and no `gd` diff. Run ./build.sh to build pi-extension/."
      )
      return {}
    end
    Notify.warn_once(
      "pi_bridge_missing",
      "Pi is running without vibing.nvim's permission bridge, so it has been restricted to "
        .. "read-only tools: unrestricted, it does not ask before running bash and your "
        .. "permissions rules would not apply to it. Run ./build.sh to build pi-extension/."
    )
    return vim.list_extend(no_mcp(ctx.config), { "--tools", READ_ONLY_TOOLS })
  end

  if mode == "plan" then
    return vim.list_extend(no_mcp(ctx.config), { "--tools", PLAN_TOOLS })
  end
  return {}
end

--- Build the argv.
--- @param prompt string
--- @param opts Vibing.AdapterOpts
--- @param session_id string|nil
--- @param config Vibing.Config
--- @param extension_path string|nil what the `extension_file` transport resolved; nil degrades the
---   run to read-only tools (`permission_args`) rather than running ungated
--- @return string[]
function M.build(prompt, opts, session_id, config, extension_path)
  return RequestBuilder.build(
    require("vibing.infrastructure.adapter.backends.pi").request,
    prompt,
    opts,
    session_id,
    config,
    extension_path
  )
end

--- Environment for the extension running inside Pi.
---
--- The bridge needs two things vibing.nvim knows and Pi does not: where the shared hook script is,
--- and how long it may wait before failing closed. Both travel in the environment rather than in a
--- generated file, which is what lets `pi_settings_generator` write nothing per instance.
---
--- `VIBING_PI_WEB_SEARCH` chooses the `web_search` backend. Only the provider *name* travels: the
--- API keys stay in the user's own environment (`BRAVE_SEARCH_API_KEY`, `TAVILY_API_KEY`,
--- `SEARXNG_URL`), because a credential in `setup()` is a credential in a dotfiles repository.
---
--- Nothing is set on the lightweight path, which passes `--no-extensions` and so loads none of it.
--- @param env table<string, string>
--- @param opts Vibing.AdapterOpts
--- @param config Vibing.Config
function M.apply_env(env, opts, config)
  PiAgentDir.apply_env(env, config)
  if (opts or {}).lightweight then
    return
  end
  local SettingsGenerator = require("vibing.infrastructure.hooks.settings_generator")
  local PiSettingsGenerator = require("vibing.infrastructure.hooks.pi_settings_generator")
  local WaitBudget = require("vibing.infrastructure.hooks.wait_budget")
  env.VIBING_PI_HOOK_SCRIPT = SettingsGenerator.get_hook_script_path()
  env.VIBING_PI_HOOK_TIMEOUT_SEC = tostring(WaitBudget.cli_timeout_sec())
  local bridge = PiSettingsGenerator.bundle_path()
  if vim.fn.filereadable(bridge) == 1 then
    env.VIBING_PI_BRIDGE = bridge
  end

  local web_search = vim.tbl_get(config or {}, "ai", "agents", "pi", "extensions", "web_search")
  env.VIBING_PI_WEB_SEARCH = type(web_search) == "string" and web_search ~= "" and web_search or "auto"

  if (opts or {}).permission_mode ~= "plan" then
    env.VIBING_PI_ENABLE_TOOLS = M.enabled_tools(config)
  end

  local compact_at = M.compact_threshold(config)
  if compact_at then
    env.VIBING_PI_COMPACT_AT = tostring(compact_at)
  end

  local ok, binary = pcall(RequestBuilder.binary_path, require("vibing.infrastructure.adapter.backends.pi").request, "pi", config)
  if ok then
    env.VIBING_PI_BIN = binary
  end

  local mcp = PiMcpServers.resolve(opts, config)
  if next(mcp.servers) then
    env.VIBING_PI_MCP_SERVERS = vim.json.encode(mcp.servers)
  end
end

--- @param config Vibing.Config|nil
--- @return integer|nil
function M.compact_threshold(config)
  local compaction = vim.tbl_get(config or {}, "chat", "context", "compaction")
  if type(compaction) ~= "table" or not compaction.enabled then
    return nil
  end
  local at = tonumber(compaction.threshold_tokens) or require("vibing.core.utils.token_usage").DEFAULT_AUTO_COMPACT_AT
  if at <= 0 then
    return nil
  end
  return math.floor(at)
end

--- @param config Vibing.Config
--- @return string
function M.enabled_tools(config)
  if vim.tbl_get(config or {}, "ai", "agents", "pi", "extensions", "subagents") == false then
    return (M.EXTRA_TOOLS:gsub(",task", ""))
  end
  return M.EXTRA_TOOLS
end

return M
