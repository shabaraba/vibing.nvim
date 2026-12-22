local Skills = require("vibing.infrastructure.completion.providers.skills")
local Fs = require("vibing.core.utils.fs")

describe("skills provider frontmatter", function()
  local root

  ---Write `lines` as `<root>/<skill_name>/SKILL.md` and return its path.
  ---@param skill_name string
  ---@param lines string[]
  ---@return string
  local function write_skill(skill_name, lines)
    local dir = root .. "/" .. skill_name
    Fs.ensure_dir(dir)
    local path = dir .. "/SKILL.md"
    vim.fn.writefile(lines, path)
    return path
  end

  before_each(function()
    root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
  end)

  after_each(function()
    vim.fn.delete(root, "rf")
  end)

  it("describes a local skill by its frontmatter, not the body heading", function()
    -- The `/` picker used to show "思考整理" here while `list-commands` showed the frontmatter
    -- for a plugin skill, so the same menu described two skills from two different sources.
    local path = write_skill("thought-clarification", {
      "---",
      "name: thought-clarification",
      "description: >-",
      "  漠然とした課題感を言語化する。",
      "  TRIGGER: 「モヤモヤを整理したい」。",
      "---",
      "",
      "# 思考整理（Thought Clarification）",
    })

    local skill = Skills._parse_skill(path)

    assert.are.equal("thought-clarification", skill.name)
    assert.are.equal("漠然とした課題感を言語化する。 TRIGGER: 「モヤモヤを整理したい」。", skill.description)
  end)

  it("falls back to the body heading when no description is declared", function()
    local path = write_skill("headed", { "---", "name: headed", "---", "", "# A Heading" })

    assert.are.equal("A Heading", Skills._parse_skill(path).description)
  end)

  it("falls back to the directory name when there is neither", function()
    local path = write_skill("bare", { "Body with no frontmatter and no heading." })

    assert.are.equal("bare", Skills._parse_skill(path).description)
  end)

  it("still honours user-invocable: false", function()
    local path = write_skill("hidden", {
      "---",
      "name: hidden",
      "description: |",
      "  Literal block.",
      "user-invocable: false",
      "---",
    })

    assert.is_nil(Skills._parse_skill(path))
  end)

  it("returns nil for a missing file", function()
    assert.is_nil(Skills._parse_skill(root .. "/absent/SKILL.md"))
  end)
end)

describe("skills provider sources", function()
  it("gives each backend only the probe its descriptor declares", function()
    -- Each probe speaks one CLI's own protocol. Asking Claude's for a Codex chat offered /design
    -- to a CLI that cannot run it, so a backend gets the protocol its descriptor names and no other.
    assert.equals("claude_control", Skills._sources_for("claude").probe.protocol)
    assert.equals("codex_skills", Skills._sources_for("codex").probe.protocol)
    assert.equals("acp", Skills._sources_for("commandcode").probe.protocol)
  end)

  it("leaves a backend without a measured, side-effect-free probe alone", function()
    -- opencode, grok and copilot all answer over ACP, but each persists an empty session for every
    -- `session/new` (measured 2026-11-05), so probing them would fill the user's session list.
    for _, agent in ipairs({ "opencode", "grok", "copilot", "pi" }) do
      assert.is_nil(Skills._sources_for(agent).probe, agent .. " must not declare a probe")
    end
  end)

  it("lets only the claude probe's answer outrank a directory scan", function()
    assert.is_true(Skills._sources_for("claude").probe.authoritative)
    assert.is_falsy(Skills._sources_for("codex").probe.authoritative)
    assert.is_falsy(Skills._sources_for("commandcode").probe.authoritative)
  end)

  it("lists plugin skills only where the backend receives them", function()
    assert.is_true(Skills._sources_for("codex").plugin_skills)
    assert.is_true(Skills._sources_for("commandcode").plugin_skills)
    assert.is_true(Skills._sources_for("opencode").plugin_skills)
    -- Claude's probe already reports its namespaced copies, so scanning them here would list the
    -- same skill twice under two names.
    assert.is_nil(Skills._sources_for("claude").plugin_skills)
  end)

  it("declares the OpenCode skill roots without a probe", function()
    local sources = Skills._sources_for("opencode")
    local paths = {}
    for _, dir in ipairs(sources.dirs) do
      paths[dir.path] = dir.source
    end
    assert.is_nil(sources.probe)
    assert.equals("project", paths[".opencode/skills"])
    assert.equals("project", paths[".claude/skills"])
    assert.equals("project", paths[".agents/skills"])
    assert.equals("user", paths["~/.config/opencode/skills"])
    assert.equals("user", paths["~/.claude/skills"])
    assert.equals("user", paths["~/.agents/skills"])
  end)

  it("contributes nothing for a backend that declares no sources", function()
    assert.same({}, Skills._sources_for("not-a-backend"))
  end)
end)

describe("skills provider CLI command list", function()
  ---@param commands table[]
  ---@return table<string, Vibing.CompletionItem>
  local function by_word(commands)
    local indexed = {}
    for _, item in ipairs(Skills._to_items(commands, Skills._sources_for("claude").probe.hide)) do
      indexed[item.word] = item
    end
    return indexed
  end

  it("keeps a built-in skill the CLI grew after this code was written", function()
    -- The whole point: /design is backed by no file, so nothing here can enumerate it. It has to
    -- survive on the CLI having said so.
    local items = by_word({
      { name = "design", description = "Grant or revoke Claude agent access" },
      { name = "dataviz", description = "Use this skill for any chart." },
    })

    assert.is_truthy(items["design"])
    assert.are.equal("bundled", items["dataviz"].source)
  end)

  it("drops the CLI's terminal-only commands and its internal ones", function()
    local items = by_word({
      { name = "color", description = "Set the prompt bar color for this session" },
      { name = "__remote-workflow", description = "Run the workflow script" },
      { name = "usage", description = "Show session cost" },
      { name = "run", description = "Launch and drive this project's app" },
    })

    assert.is_nil(items["color"])
    assert.is_nil(items["__remote-workflow"])
    assert.is_nil(items["usage"])
    assert.is_truthy(items["run"])
  end)

  it("reads the source from the namespace and the description marker", function()
    local items = by_word({
      { name = "vibing-nvim:vibing-code-tour", description = "Walk the user through a path." },
      { name = "android-dev", description = "Android tooling. (user)" },
      { name = "self-testing", description = "E2E self-testing workflow. (project)" },
    })

    assert.are.equal("plugin", items["vibing-nvim:vibing-code-tour"].source)
    assert.are.equal("vibing-nvim", items["vibing-nvim:vibing-code-tour"].detail)
    assert.are.equal("user", items["android-dev"].source)
    assert.are.equal("project", items["self-testing"].source)
  end)

  it("hides only what the descriptor names, so another backend's list is untouched", function()
    local commands = { { name = "color" }, { name = "goal" } }

    assert.equals(1, #Skills._to_items(commands, { "color" }))
    assert.equals(2, #Skills._to_items(commands, {}))
    assert.equals(2, #Skills._to_items(commands))
  end)

  it("takes the source a probe reports, but a namespace still means plugin", function()
    local items = Skills._to_items({
      { name = "imagegen", source = "bundled" },
      { name = "docx", source = "user" },
      { name = "anthropic-skills:pdf", source = "user" },
    })

    assert.equals("bundled", items[1].source)
    assert.equals("user", items[2].source)
    assert.equals("plugin", items[3].source)
  end)

  it("ignores an entry with no usable name instead of listing a blank one", function()
    local items = Skills._to_items({ { description = "No name" }, { name = "" }, "not a table" })

    assert.are.equal(0, #items)
  end)
end)

describe("skills provider for pi", function()
  local root
  local Config = require("vibing.config")
  local original_get

  before_each(function()
    root = vim.fn.tempname()
    Fs.ensure_dir(root .. "/unslop")
    vim.fn.writefile({ "---", "name: unslop", "description: Fix AI-looking UI", "---" }, root .. "/unslop/SKILL.md")
    original_get = Config.get
    Config.get = function()
      local config = vim.deepcopy(original_get())
      config.ai.agents.pi.extensions.skills = { root }
      return config
    end
  end)

  after_each(function()
    Config.get = original_get
    vim.fn.delete(root, "rf")
  end)

  it("offers a skill under the name pi accepts, from the root the user configured", function()
    local words = {}
    for _, item in ipairs(Skills._scan_skills("pi", Skills._sources_for("pi"))) do
      words[item.word] = item
    end

    assert.is_truthy(words["skill:unslop"])
    assert.equals("/skill:unslop", words["skill:unslop"].label)
    assert.is_nil(words["unslop"])
  end)

  it("leaves other backends' names unprefixed", function()
    assert.is_nil(Skills._sources_for("commandcode").name_prefix)
    assert.is_nil(Skills._sources_for("codex").name_prefix)
  end)
end)
