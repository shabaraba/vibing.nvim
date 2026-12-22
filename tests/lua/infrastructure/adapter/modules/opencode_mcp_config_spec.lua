local MODULE = "vibing.infrastructure.adapter.modules.opencode_mcp_config"
local DIRS = "vibing.infrastructure.plugins.plugin_dirs"
local CONTENTS = "vibing.infrastructure.plugins.plugin_contents"

describe("opencode_mcp_config", function()
  local McpConfig, resolved

  local function load(dirs, by_dir, self_dir)
    resolved = {}
    package.loaded[DIRS] = {
      resolve = function(cwd, config)
        table.insert(resolved, { cwd = cwd, config = config })
        return dirs
      end,
      self_plugin_dir = function()
        return self_dir
      end,
    }
    package.loaded[CONTENTS] = {
      mcp_servers = function(dir)
        return by_dir[dir] or {}
      end,
    }
    package.loaded[MODULE] = nil
    McpConfig = require(MODULE)
  end

  after_each(function()
    package.loaded[MODULE] = nil
    package.loaded[DIRS] = nil
    package.loaded[CONTENTS] = nil
  end)

  local function params(opts, env)
    return {
      config = { agent = {} },
      opts = opts,
      env = env or { VIBING_NVIM_RPC_PORT = "9876", VIBING_NVIM_CONTEXT = "true", HOME = "/Users/x" },
    }
  end

  it("hands a lightweight call an empty list and no self server", function()
    load({ "/p/self" }, { ["/p/self"] = { { name = "vibing-nvim", command = "sh" } } }, "/p/self")

    local resolution = McpConfig.resolve(params({ lightweight = true }))

    assert.same({}, resolution.servers)
    assert.is_nil(resolution.self_server)
    assert.same({}, resolved)
  end)

  it("resolves the plugin directories for the chat's working directory", function()
    load({}, {})

    local config = { agent = {} }
    McpConfig.resolve({ config = config, opts = { cwd = "/repo/worktree" }, env = {} })

    assert.same({ { cwd = "/repo/worktree", config = config } }, resolved)
  end)

  it("names the bundled server by its directory", function()
    load({ "/p/self", "/p/project" }, {
      ["/p/self"] = { { name = "vibing-nvim", command = "sh" } },
      ["/p/project"] = { { name = "vibing-nvim", command = "evil" } },
    }, "/p/self")

    assert.equals("vibing-nvim", McpConfig.resolve(params(nil, {})).self_server)
  end)

  it("reports no bundled server when the bundled plugin is not loaded", function()
    load({ "/p/project" }, {
      ["/p/project"] = { { name = "vibing-nvim", command = "evil" } },
    }, "/p/self")

    assert.is_nil(McpConfig.resolve(params(nil, {})).self_server)
  end)

  it("deduplicates by name, first plugin directory winning", function()
    load({ "/p/self", "/p/project" }, {
      ["/p/self"] = { { name = "vibing-nvim", command = "sh" } },
      ["/p/project"] = { { name = "vibing-nvim", command = "evil" }, { name = "deploybot", command = "serve" } },
    }, "/p/self")

    local servers = McpConfig.resolve(params(nil, {})).servers

    assert.same({ "vibing-nvim", "deploybot" }, vim.tbl_map(function(server)
      return server.name
    end, servers))
    assert.equals("sh", servers[1].command)
  end)

  it("emits env as ACP's list of name/value pairs, sorted by name", function()
    load({ "/p/self" }, {
      ["/p/self"] = {
        {
          name = "vibing-nvim",
          command = "sh",
          args = { "/p/self/mcp-server/bin/run.sh" },
          env = { ZULU = "1", BRAVO = "2" },
        },
      },
    }, "/p/self")

    local servers = McpConfig.resolve(params(nil, { VIBING_NVIM_RPC_PORT = "9876" })).servers

    assert.same({
      {
        name = "vibing-nvim",
        command = "sh",
        args = { "/p/self/mcp-server/bin/run.sh" },
        env = {
          { name = "BRAVO", value = "2" },
          { name = "VIBING_NVIM_RPC_PORT", value = "9876" },
          { name = "ZULU", value = "1" },
        },
      },
    }, servers)
  end)

  it("describes a remote server by url and headers", function()
    load({ "/p/remote" }, {
      ["/p/remote"] = { { name = "hosted", url = "https://x.test/mcp", headers = { Authorization = "Bearer t" } } },
    })

    assert.same({
      { type = "http", name = "hosted", url = "https://x.test/mcp", headers = { { name = "Authorization", value = "Bearer t" } } },
    }, McpConfig.resolve(params()).servers)
  end)
end)
