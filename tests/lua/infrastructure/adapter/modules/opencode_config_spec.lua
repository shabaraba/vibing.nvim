local MODULE = "vibing.infrastructure.adapter.modules.opencode_config"
local DIRS = "vibing.infrastructure.plugins.plugin_dirs"
local CONTENTS = "vibing.infrastructure.plugins.plugin_contents"
local SERVER = "vibing.infrastructure.rpc.server"
local Fs = require("vibing.core.utils.fs")

describe("opencode_config", function()
  local Config, root, work, self_dir, project_dir
  local resolve_called
  local server_original_get_port

  local function load(entries, by_dir, self_path)
    resolve_called = false
    package.loaded[DIRS] = {
      resolve_entries = function()
        resolve_called = true
        return entries
      end,
      self_plugin_dir = function()
        return self_path
      end,
    }
    package.loaded[CONTENTS] = {
      mcp_servers = function(dir)
        return by_dir[dir] or {}
      end,
    }
    package.loaded[MODULE] = nil
    Config = require(MODULE)
  end

  before_each(function()
    root = vim.fn.tempname()
    work = root .. "/work"
    self_dir = root .. "/self"
    project_dir = root .. "/project"
    Fs.ensure_dir(work)
    Fs.ensure_dir(self_dir .. "/skills")
    Fs.ensure_dir(project_dir .. "/skills")
    server_original_get_port = require(SERVER).get_port
    require(SERVER).get_port = function()
      return 9999
    end
  end)

  after_each(function()
    require(SERVER).get_port = server_original_get_port
    package.loaded[MODULE] = nil
    package.loaded[DIRS] = nil
    package.loaded[CONTENTS] = nil
    vim.fn.delete(root, "rf")
  end)

  local function decode(env)
    return vim.json.decode(env.OPENCODE_CONFIG_CONTENT)
  end

  it("restricts a lightweight call and writes no instruction file", function()
    load({}, {})
    local env = {
      OPENCODE_CONFIG_CONTENT = vim.json.encode({ skills = { "/user-skills" }, mcp = { servers = { user = {} } } }),
    }

    Config.apply(env, { lightweight = true, cwd = work }, {})

    assert.equals("1", env.OPENCODE_DISABLE_PROJECT_CONFIG)
    assert.equals("1", env.OPENCODE_DISABLE_CLAUDE_CODE)
    assert.is_false(resolve_called)
    local cfg = decode(env)
    assert.same({ { action = "*", resource = "*", effect = "deny" } }, cfg.permissions)
    assert.is_nil(cfg.instructions)
    assert.is_nil(cfg.skills)
    assert.is_nil(cfg.plugins)
    assert.is_nil(cfg.mcp)
    assert.is_false(vim.fn.isdirectory(work .. "/.vibing") == 1)
  end)

  it("registers the bridge, MCP servers, plugin skills and instructions", function()
    local entries = {
      { name = "vibing-nvim", path = self_dir },
      { name = "project", path = project_dir },
      { name = "no-skills", path = root .. "/plain" },
    }
    local by_dir = {
      [self_dir] = {
        {
          name = "vibing-nvim",
          command = "node",
          args = { "${CLAUDE_PLUGIN_ROOT}/mcp.js" },
          env = { FOO = "bar" },
        },
      },
      [project_dir] = {
        { name = "hosted", url = "https://example.test/mcp" },
      },
    }
    load(entries, by_dir, self_dir)
    local env = { VIBING_PROCESS_ID = "proc-1" }

    Config.apply(env, {
      cwd = work,
      chat_bufnr = 55,
      _opencode_plugin_dir = "/hook/plugin",
    }, {})

    local cfg = decode(env)
    assert.same({ "/hook/plugin" }, cfg.plugins)
    assert.is_true(vim.tbl_contains(cfg.skills, self_dir .. "/skills"))
    assert.is_true(vim.tbl_contains(cfg.skills, project_dir .. "/skills"))
    assert.equals(2, #cfg.skills)
    assert.equals("local", cfg.mcp.servers["vibing-nvim"].type)
    assert.same({ "node", self_dir .. "/mcp.js" }, cfg.mcp.servers["vibing-nvim"].command)
    assert.equals("bar", cfg.mcp.servers["vibing-nvim"].environment.FOO)
    assert.equals("9999", cfg.mcp.servers["vibing-nvim"].environment.VIBING_NVIM_RPC_PORT)
    assert.equals("true", cfg.mcp.servers["vibing-nvim"].environment.VIBING_NVIM_CONTEXT)
    assert.equals("proc-1", cfg.mcp.servers["vibing-nvim"].environment.VIBING_PROCESS_ID)
    assert.equals("remote", cfg.mcp.servers.hosted.type)
    assert.equals("https://example.test/mcp", cfg.mcp.servers.hosted.url)
    assert.equals("deny", cfg.permissions[#cfg.permissions].effect)
    assert.equals("execute", cfg.permissions[#cfg.permissions].action)
    assert.equals(1, #cfg.instructions)
    local instr_path = cfg.instructions[1]
    assert.is_truthy(instr_path:find(work .. "/.vibing/opencode%-instructions%-"))
    assert.equals(1, vim.fn.filereadable(instr_path))
    local text = table.concat(vim.fn.readfile(instr_path), "\n")
    assert.is_truthy(text:find("vibing-nvim_<tool>", 1, true))
    assert.is_truthy(text:find("Current vibing.nvim chat buffer number: 55", 1, true))
    assert.is_truthy(text:find("nvim_job_start", 1, true))
  end)

  it("keeps existing inline config and extends the deprecated skills object", function()
    load({
      { name = "vibing-nvim", path = self_dir },
    }, {
      [self_dir] = { { name = "vibing-nvim", command = "sh" } },
    }, self_dir)
    local env = {
      OPENCODE_CONFIG_CONTENT = vim.json.encode({
        plugins = { "/existing-plugin" },
        permissions = { { action = "read", resource = "*", effect = "allow" } },
        instructions = { "/existing.md" },
        skills = { paths = { "/user-skills" } },
      }),
    }

    Config.apply(env, { cwd = work }, {})

    local cfg = decode(env)
    assert.same({ "/existing-plugin" }, cfg.plugins)
    assert.equals("allow", cfg.permissions[1].effect)
    assert.equals("deny", cfg.permissions[#cfg.permissions].effect)
    assert.is_true(vim.tbl_contains(cfg.instructions, "/existing.md"))
    assert.equals(2, #cfg.instructions)
    assert.same({ "/user-skills", self_dir .. "/skills" }, cfg.skills.paths)
    assert.is_nil(cfg.skills[1])
  end)
end)
