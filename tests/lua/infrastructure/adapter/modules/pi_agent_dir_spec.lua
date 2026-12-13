---@diagnostic disable: undefined-field
local Builder = require("vibing.infrastructure.adapter.modules.pi_command_builder")
local PiAgentDir = require("vibing.infrastructure.adapter.modules.pi_agent_dir")
local PiSkillArgs = require("vibing.infrastructure.adapter.modules.pi_skill_args")
local PiVersion = require("vibing.infrastructure.adapter.modules.pi_version")
local helper = require("tests.helpers.adapter_stream")

local function absolute(path)
  return (vim.fn.fnamemodify(vim.fn.expand(path), ":p"):gsub("/$", ""))
end

local function has(argv, token)
  return vim.tbl_contains(argv, token)
end

describe("pi_agent_dir", function()
  local original_exepath, saved_env, binary

  before_each(function()
    saved_env = vim.env.PI_CODING_AGENT_DIR
    vim.env.PI_CODING_AGENT_DIR = nil
    original_exepath = vim.fn.exepath
    binary = helper.fake_binary("pi")
    vim.fn.exepath = function()
      return binary
    end
    helper.reset_path_caches()
    PiVersion._reset()
    PiVersion._set(binary, { 1, 9, 0 })
  end)

  after_each(function()
    vim.env.PI_CODING_AGENT_DIR = saved_env
    vim.fn.exepath = original_exepath
    helper.reset_path_caches()
    PiVersion._reset()
  end)

  describe("resolve", function()
    it("uses the vibing setting first, expanded to an absolute path", function()
      local config = { ai = { agents = { pi = { extensions = { agent_dir = "~/vibing-pi" } } } } }
      local resolved = PiAgentDir.resolve(config)
      assert.equals(absolute("~/vibing-pi"), resolved.dir)
      assert.is_true(resolved.from_setting)
      assert.is_nil(resolved.dir:find("/$"))
    end)

    it("resolves a relative setting against Neovim's current directory", function()
      local config = { ai = { agents = { pi = { extensions = { agent_dir = "relative-pi-dir" } } } } }
      assert.equals(vim.fn.getcwd() .. "/relative-pi-dir", PiAgentDir.resolve(config).dir)
    end)

    it("prefers the setting over the environment", function()
      vim.env.PI_CODING_AGENT_DIR = "/from-env"
      local config = { ai = { agents = { pi = { extensions = { agent_dir = "/from-setting" } } } } }
      assert.equals("/from-setting", PiAgentDir.resolve(config).dir)
    end)

    it("uses PI_CODING_AGENT_DIR when the setting is empty", function()
      vim.env.PI_CODING_AGENT_DIR = "/from-env"
      local config = { ai = { agents = { pi = { extensions = { agent_dir = "" } } } } }
      local resolved = PiAgentDir.resolve(config)
      assert.equals("/from-env", resolved.dir)
      assert.is_false(resolved.from_setting)
    end)

    it("resolves a relative PI_CODING_AGENT_DIR for completion", function()
      vim.env.PI_CODING_AGENT_DIR = "env-relative"
      assert.equals(vim.fn.getcwd() .. "/env-relative", PiAgentDir.resolve({}).dir)
    end)

    it("falls back to Pi's own default directory", function()
      local resolved = PiAgentDir.resolve({})
      assert.equals(absolute("~/.pi/agent"), resolved.dir)
      assert.is_false(resolved.from_setting)
    end)
  end)

  describe("apply_env", function()
    it("delivers a non-empty setting as PI_CODING_AGENT_DIR, absolute", function()
      local env = {}
      PiAgentDir.apply_env(env, {
        ai = { agents = { pi = { extensions = { agent_dir = "relative-pi-dir" } } } },
      })
      assert.equals(vim.fn.getcwd() .. "/relative-pi-dir", env.PI_CODING_AGENT_DIR)
    end)

    it("leaves the environment alone when only the environment or the default decides", function()
      local env = {}
      PiAgentDir.apply_env(env, {})
      assert.is_nil(env.PI_CODING_AGENT_DIR)

      vim.env.PI_CODING_AGENT_DIR = "kept-relative"
      PiAgentDir.apply_env(env, {})
      assert.is_nil(env.PI_CODING_AGENT_DIR)
      assert.equals("kept-relative", vim.env.PI_CODING_AGENT_DIR)
    end)

    it("warns once about a missing setting directory and still sets it", function()
      local dir = vim.fn.tempname()
      local original_notify = vim.notify
      local notified = {}
      vim.notify = function(message)
        table.insert(notified, message)
      end
      local config = { ai = { agents = { pi = { extensions = { agent_dir = dir } } } } }
      local first = {}
      local second = {}
      PiAgentDir.apply_env(first, config)
      PiAgentDir.apply_env(second, config)
      vim.notify = original_notify
      assert.equals(1, #notified)
      assert.is_truthy(notified[1]:find(dir, 1, true))
      assert.equals(dir, first.PI_CODING_AGENT_DIR)
      assert.equals(dir, second.PI_CODING_AGENT_DIR)
    end)
  end)

  describe("the argv", function()
    local AGENT_DIR = vim.fn.getcwd()
    local CONFIG = {
      ai = {
        chat = { agent = "pi", model = "local-model" },
        helpers = { agent = "pi", model = "local-model" },
        agents = { pi = { extensions = { agent_dir = AGENT_DIR } } },
      },
    }

    it("never passes --agent-dir, which the admitted Pi versions do not all implement", function()
      assert.is_false(has(Builder.build("hello", {}, nil, CONFIG, "/x.js"), "--agent-dir"))
      assert.is_false(has(Builder.build("hello", { lightweight = true }, nil, CONFIG, nil), "--agent-dir"))
    end)
  end)

  describe("the child environment", function()
    local CONFIG = {
      ai = { agents = { pi = { extensions = { agent_dir = "relative-pi-dir" } } } },
    }

    it("carries the setting on an ordinary request", function()
      local env = {}
      Builder.apply_env(env, {}, CONFIG)
      assert.equals(vim.fn.getcwd() .. "/relative-pi-dir", env.PI_CODING_AGENT_DIR)
    end)

    it("carries the setting on a lightweight request too", function()
      local env = {}
      Builder.apply_env(env, { lightweight = true }, CONFIG)
      assert.equals(vim.fn.getcwd() .. "/relative-pi-dir", env.PI_CODING_AGENT_DIR)
    end)
  end)

  describe("skill completion", function()
    it("follows the resolved agent directory", function()
      local dirs = PiSkillArgs.completion_dirs({
        ai = { agents = { pi = { extensions = { agent_dir = "/opt/pi-config" } } } },
      })
      local by_path = {}
      for _, entry in ipairs(dirs) do
        by_path[entry.path] = entry.source
      end
      assert.equals("user", by_path["/opt/pi-config/skills"])
      assert.equals("user", by_path["~/.agents/skills"])
      assert.equals("project", by_path[".pi/skills"])
      assert.is_nil(by_path["~/.pi/agent/skills"])
    end)

    it("resolves a relative PI_CODING_AGENT_DIR for the menu", function()
      vim.env.PI_CODING_AGENT_DIR = "env-relative"
      local dirs = PiSkillArgs.completion_dirs({})
      local paths = {}
      for _, entry in ipairs(dirs) do
        paths[entry.path] = true
      end
      assert.is_true(paths[vim.fn.getcwd() .. "/env-relative/skills"])
    end)

    it("uses the default Pi skills root when nothing is configured", function()
      local dirs = PiSkillArgs.completion_dirs({})
      local paths = {}
      for _, entry in ipairs(dirs) do
        paths[entry.path] = true
      end
      assert.is_true(paths[absolute("~/.pi/agent") .. "/skills"])
    end)
  end)

  describe("the minimum version", function()
    it("refuses a measured Pi older than 1.2.0", function()
      PiVersion._set(binary, { 1, 1, 9 })
      local ok, err = pcall(Builder.build, "hello", {}, nil, {}, "/x.js")
      assert.is_false(ok)
      local message = tostring(err)
      assert.is_truthy(message:find("1.1.9", 1, true))
      assert.is_truthy(message:find("1.2.0", 1, true))
      assert.is_truthy(message:find("https://pi.dev", 1, true))
    end)

    it("refuses an old Pi on a lightweight request as well", function()
      PiVersion._set(binary, { 1, 0, 0 })
      local ok = pcall(Builder.build, "hello", { lightweight = true }, nil, {}, nil)
      assert.is_false(ok)
    end)

    it("allows exactly the minimum", function()
      PiVersion._set(binary, { 1, 2, 0 })
      assert.is_true(pcall(Builder.build, "hello", {}, nil, {}, "/x.js"))
    end)

    it("allows a version it could not measure", function()
      PiVersion._set(binary, nil)
      assert.is_true(pcall(Builder.build, "hello", {}, nil, {}, "/x.js"))
    end)

    it("measures a rejected binary again on the next request", function()
      vim.fn.setfperm(binary, "rwx------")
      local function write_version(version)
        local fd = assert(io.open(binary, "w"))
        fd:write("#!/bin/sh\necho " .. version .. "\n")
        fd:close()
      end
      write_version("1.1.9")
      helper.reset_path_caches()
      PiVersion._reset()
      assert.same({ 1, 1, 9 }, PiVersion.get({}))

      assert.is_false(pcall(Builder.build, "hello", {}, nil, {}, "/x.js"))

      write_version("1.9.0")
      assert.same({ 1, 9, 0 }, PiVersion.get({}))
    end)
  end)
end)
