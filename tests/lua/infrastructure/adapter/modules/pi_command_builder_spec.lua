---@diagnostic disable: undefined-field
local Builder = require("vibing.infrastructure.adapter.modules.pi_command_builder")
local Notify = require("vibing.core.utils.notify")
local helper = require("tests.helpers.adapter_stream")

--- @param argv string[]
--- @param flag string
--- @return string|nil the token after `flag`
local function value_after(argv, flag)
  for i, token in ipairs(argv) do
    if token == flag then
      return argv[i + 1]
    end
  end
  return nil
end

--- @param argv string[]
--- @param token string
--- @return boolean
local function has(argv, token)
  return vim.tbl_contains(argv, token)
end

describe("pi_command_builder", function()
  local original_exepath
  local original_filereadable
  local warnings

  before_each(function()
    original_exepath = vim.fn.exepath
    original_filereadable = vim.fn.filereadable
    vim.fn.exepath = function()
      return helper.fake_binary("pi")
    end
    helper.reset_path_caches()
    warnings = {}
    Notify._warned = nil
    ---@diagnostic disable-next-line: duplicate-set-field
    Notify.warn_once = function(_key, message)
      table.insert(warnings, message)
    end
  end)

  after_each(function()
    vim.fn.exepath = original_exepath
    vim.fn.filereadable = original_filereadable
    helper.reset_path_caches()
    package.loaded["vibing.core.utils.notify"] = nil
  end)

  describe("permission_args", function()
    it("gives an ordinary gated turn every tool", function()
      assert.same({}, Builder.permission_args({ opts = {}, hook_arg = "/plugin/pi-extension/dist/index.js" }))
    end)

    it("takes the writing tools away in plan mode, which pi has no concept of", function()
      -- Pi cannot be told "plan"; the only way to make the label true is to remove the tools.
      local args = Builder.permission_args({ opts = { permission_mode = "plan" }, hook_arg = "/x.js" })
      assert.same({ "--no-mcp", "--tools", "read,grep,find,ls,web_fetch,web_search" }, args)
    end)

    it("still lets plan mode look things up on the web", function()
      -- `--tools` is an allowlist over extension tools too, so omitting these takes away the two
      -- tools `pi-extension` registers. Plan is "change nothing", not "read nothing"; a plan
      -- written without being able to open the linked issue is the worse failure, and claude's own
      -- plan mode allows WebFetch/WebSearch for the same reason.
      local args = Builder.permission_args({ opts = { permission_mode = "plan" }, hook_arg = "/x.js" })
      assert.is_truthy(args[3]:find("web_fetch", 1, true))
      assert.is_truthy(args[3]:find("web_search", 1, true))
    end)

    it("degrades to read-only when the permission bridge could not be installed", function()
      -- The failure this exists for: `cli_adapter` warns and carries on when a transport raises,
      -- which on every other backend still leaves the CLI's own gate in charge. Pi has none, so an
      -- ungated turn here runs bash with the user's deny rules silently inert.
      local args = Builder.permission_args({ opts = {}, hook_arg = nil })
      assert.same({ "--no-mcp", "--tools", "read,grep,find,ls" }, args)
    end)

    it("withholds the web tools from an ungated turn, unlike plan mode", function()
      -- The two lists differ on purpose and this is the difference. With no gate installed nothing
      -- is looking at the calls, and `read` plus an outbound URL is an exfiltration channel that
      -- `read` alone is not. (It is also moot in practice — the tools live in the extension that
      -- failed to load — but the argv must not be the thing that would have allowed them.)
      local args = Builder.permission_args({ opts = {}, hook_arg = nil })
      assert.is_nil(args[3]:find("web_", 1, true))
    end)

    it("says so, rather than degrading in silence", function()
      Builder.permission_args({ opts = {}, hook_arg = nil })
      assert.equals(1, #warnings)
      assert.is_truthy(warnings[1]:lower():find("read%-only"))
    end)

    it("does not override an explicit bypassPermissions, but warns about the lost diff", function()
      -- There the user has said "do not gate me", so no configured rule is being skipped and
      -- restricting tools would be us ignoring an instruction. What is lost is the git-snapshot
      -- baseline the same round trip takes, which is what the warning has to be about.
      local args = Builder.permission_args({ opts = { permission_mode = "bypassPermissions" }, hook_arg = nil })
      assert.same({}, args)
      assert.equals(1, #warnings)
      assert.is_truthy(warnings[1]:find("Modified Files", 1, true))
    end)
  end)

  describe("session_args", function()
    it("continues a session by id", function()
      assert.same({ "--session-id", "s-1" }, Builder.session_args({ session_id = "s-1", opts = {} }))
    end)

    it("forks with --fork instead of adding a flag beside --session-id", function()
      -- Pi's fork is a different flag carrying the same id, not an extra one. Naming the session
      -- twice asks pi to both continue and fork it.
      local args = Builder.session_args({ session_id = "s-1", opts = { _is_fork = true } })
      assert.same({ "--fork", "s-1" }, args)
      assert.is_false(has(args, "--session-id"))
    end)

    it("names no session on a fresh chat", function()
      assert.same({}, Builder.session_args({ session_id = nil, opts = {} }))
      assert.same({}, Builder.session_args({ session_id = "", opts = {} }))
    end)
  end)

  describe("provider_args", function()
    it("passes a configured provider", function()
      local ctx = { config = { ai = { chat = { agent = "pi", model = "local-model" }, helpers = { agent = "pi", model = "local-model" }, agents = { pi = { extensions = { provider = "mlx-local" } } } } } }
      assert.same({ "--provider", "mlx-local" }, Builder.provider_args(ctx))
    end)

    it("lets pi choose when none is configured", function()
      assert.same({}, Builder.provider_args({ config = { ai = { agents = { pi = { extensions = { provider = "" } } } } } }))
      assert.same({}, Builder.provider_args({ config = {} }))
    end)
  end)

  it("fails visibly when a local provider has no helper model instead of choosing a cloud default", function()
    local config = { ai = { chat = { agent = "pi", model = "local-model" }, agents = { pi = { extensions = { provider = "mlx-local" } } } } }
    local ok, err = pcall(Builder.build, "hi", { lightweight = true }, nil, config, nil)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("ai.helpers.model", 1, true))
  end)

  it("honors the common MCP disable option", function()
    local argv = Builder.build("hi", {}, nil, { ai = { agents = { pi = { mcp = { enabled = false } } } } }, "/x.js")
    assert.is_true(has(argv, "--no-mcp"))
  end)

  describe("the binary", function()
    it("uses a configured executable path as given, without consulting PATH", function()
      -- A user who named a path wants that binary; silently falling back to PATH runs a different
      -- one without saying so.
      local looked_up = false
      vim.fn.exepath = function()
        looked_up = true
        return "/somewhere/else/pi"
      end
      local path = helper.fake_binary("configured-pi")
      vim.fn.setfperm(path, "rwx------")
      local argv = Builder.build("hi", {}, nil, { ai = { agents = { pi = { path = path } } } }, "/x.js")
      assert.equals(path, argv[1])
      assert.is_false(looked_up)
    end)
  end)

  describe("the argv", function()
    local CONFIG = { ai = { chat = { agent = "pi", model = "local-model" }, helpers = { agent = "pi", model = "local-model" }, agents = { pi = { extensions = { provider = "mlx-local" } } } } }

    it("runs pi in json mode with the prompt behind a -- terminator", function()
      local argv = Builder.build("hello", {}, nil, CONFIG, "/x.js")
      assert.equals("json", value_after(argv, "--mode"))
      -- The prompt carries vibing's background-process policy as a prefix, so it ends with the
      -- caller's text rather than equalling it.
      assert.is_truthy(vim.endswith(argv[#argv], "hello"))
      assert.equals("--", argv[#argv - 1])
    end)

    it("names the permission bridge with --extension", function()
      local argv = Builder.build("hello", {}, nil, CONFIG, "/plugin/pi-extension/dist/index.js")
      assert.equals("/plugin/pi-extension/dist/index.js", value_after(argv, "--extension"))
    end)

    it("carries no gate flag at all on a lightweight call", function()
      -- The `core/types.lua` bargain. A utility call is fenced by --no-tools instead, and routing
      -- its tool calls into the chat's approval UI would prompt about a request nobody made.
      local argv = Builder.build("hello", { lightweight = true }, nil, CONFIG, "/x.js")
      assert.is_false(has(argv, "--extension"))
      assert.is_false(has(argv, "/x.js"))
      assert.is_true(has(argv, "--no-tools"))
    end)

    it("fences a lightweight call off from the user's project configuration", function()
      local argv = Builder.build("hello", { lightweight = true }, nil, CONFIG, nil)
      for _, flag in ipairs({ "--no-mcp", "--no-context-files", "--no-skills", "--no-extensions", "--no-approve", "--no-session" }) do
        assert.is_true(has(argv, flag), "lightweight argv is missing " .. flag)
      end
    end)

    it("does not restrict tools twice on a lightweight call", function()
      -- `permission_args` is `unless = "lightweight"`; without that the degraded read-only branch
      -- would add `--tools read,...` next to `--no-tools`, and the allowlist wins in pi.
      local argv = Builder.build("hello", { lightweight = true }, nil, CONFIG, nil)
      assert.is_false(has(argv, "--tools"))
    end)
  end)

  describe("apply_env", function()
    it("tells the bridge where the shared hook script is and when to give up", function()
      local env = {}
      Builder.apply_env(env, {})
      assert.is_truthy(env.VIBING_PI_HOOK_SCRIPT:find("pre%-tool%-use%.sh$"))
      assert.is_truthy(tonumber(env.VIBING_PI_HOOK_TIMEOUT_SEC))
    end)

    it("gives the bridge a deadline that outlasts the script's own", function()
      -- The bridge kills the script and fails closed at this number, so it has to be strictly later
      -- than the script's own expiry -- otherwise a denial the script was about to produce is
      -- replaced by a timeout that says less.
      local env = {}
      Builder.apply_env(env, {})
      local WaitBudget = require("vibing.infrastructure.hooks.wait_budget")
      assert.is_true(tonumber(env.VIBING_PI_HOOK_TIMEOUT_SEC) > WaitBudget.script_wait_sec())
    end)

    it("publishes the bridge bundle path for child Pi processes", function()
      local PiSettingsGenerator = require("vibing.infrastructure.hooks.pi_settings_generator")
      local bundle = PiSettingsGenerator.bundle_path()
      vim.fn.filereadable = function(path)
        if path == bundle then
          return 1
        end
        return original_filereadable(path)
      end
      local env = {}
      Builder.apply_env(env, {})
      assert.equals(bundle, env.VIBING_PI_BRIDGE)
    end)

    it("publishes no bridge path when the bundle is not built", function()
      local PiSettingsGenerator = require("vibing.infrastructure.hooks.pi_settings_generator")
      local bundle = PiSettingsGenerator.bundle_path()
      vim.fn.filereadable = function(path)
        if path == bundle then
          return 0
        end
        return original_filereadable(path)
      end
      local env = {}
      Builder.apply_env(env, {})
      assert.is_nil(env.VIBING_PI_BRIDGE)
    end)

    it("leaves a lightweight call's environment alone, since it registers no bridge", function()
      local env = {}
      Builder.apply_env(env, { lightweight = true })
      assert.same({}, env)
    end)

    it("names the configured web_search backend", function()
      local env = {}
      Builder.apply_env(env, {}, { ai = { agents = { pi = { extensions = { web_search = "brave" } } } } })
      assert.equals("brave", env.VIBING_PI_WEB_SEARCH)
    end)

    it("falls back to auto rather than leaving the extension to guess", function()
      -- Unset reads as "auto" inside the extension too, but the two defaults would then be in two
      -- files and could drift apart silently: `off` is a real value here, so an absent variable
      -- must not be the way it is spelled.
      local env = {}
      Builder.apply_env(env, {}, {})
      assert.equals("auto", env.VIBING_PI_WEB_SEARCH)
    end)

    it("hands the compaction threshold to the extension when compaction is enabled", function()
      local env = {}
      Builder.apply_env(
        env,
        {},
        { chat = { context = { compaction = { enabled = true, threshold_tokens = 150000 } } } }
      )
      assert.equals("150000", env.VIBING_PI_COMPACT_AT)
    end)

    it("falls back to the shared default threshold when none is set", function()
      local env = {}
      Builder.apply_env(env, {}, { chat = { context = { compaction = { enabled = true } } } })
      assert.equals(
        tostring(require("vibing.core.utils.token_usage").DEFAULT_AUTO_COMPACT_AT),
        env.VIBING_PI_COMPACT_AT
      )
    end)

    it("sets no threshold while compaction is disabled or switched off by a non-positive value", function()
      local disabled = {}
      Builder.apply_env(disabled, {}, { chat = { context = { compaction = { enabled = false, threshold_tokens = 1 } } } })
      assert.is_nil(disabled.VIBING_PI_COMPACT_AT)

      local off = {}
      Builder.apply_env(off, {}, { chat = { context = { compaction = { enabled = true, threshold_tokens = 0 } } } })
      assert.is_nil(off.VIBING_PI_COMPACT_AT)
    end)

    it("carries the provider name and never a credential", function()
      -- The keys stay in the user's own environment. A search API key routed through setup() is a
      -- key in a dotfiles repository, and this is the only place it could have been put.
      local env = {}
      Builder.apply_env(env, {}, { ai = { agents = { pi = { extensions = { web_search = "tavily" } } } } })
      for name, value in pairs(env) do
        assert.is_nil(name:upper():find("KEY"), name .. " looks like a credential")
        assert.is_nil(tostring(value):find("sk-", 1, true))
      end
    end)
  end)
end)
