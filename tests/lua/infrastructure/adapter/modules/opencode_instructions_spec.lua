local Instructions = require("vibing.infrastructure.adapter.modules.opencode_instructions")
local BackgroundJobInstructions = require("vibing.infrastructure.adapter.modules.background_job_instructions")
local AskUserQuestionInstructions = require("vibing.infrastructure.adapter.modules.ask_user_question_instructions")
local Fs = require("vibing.core.utils.fs")

describe("opencode_instructions", function()
  local root

  before_each(function()
    root = vim.fn.tempname()
    Fs.ensure_dir(root .. "/.vibing")
  end)

  after_each(function()
    vim.fn.delete(root, "rf")
  end)

  local function text(lines)
    return table.concat(lines, "\n")
  end

  it("names the bundled MCP tools when the bundled server is registered", function()
    local lines = Instructions.lines({ chat_bufnr = 321 }, {}, "vibing-nvim")
    local body = text(lines)

    assert.is_truthy(body:find("vibing-nvim_<tool>", 1, true))
    assert.is_truthy(body:find("vibing-nvim_nvim_list_windows", 1, true))
    assert.is_truthy(body:find("vibing-nvim_nvim_annotate", 1, true))
    assert.is_truthy(body:find(AskUserQuestionInstructions.ASK_TOOL, 1, true))
    assert.is_truthy(body:find(BackgroundJobInstructions.MARKER, 1, true))
    assert.is_truthy(body:find("nvim_job_start", 1, true))
    assert.is_truthy(body:find("Current vibing.nvim chat buffer number: 321", 1, true))
  end)

  it("uses the reply-block protocol and omits MCP tool names without the bundled server", function()
    local body = text(Instructions.lines({ chat_bufnr = 322 }, {}, nil))

    assert.is_truthy(body:find("vibing-question", 1, true))
    assert.is_nil(body:find("nvim_job_start", 1, true))
    assert.is_nil(body:find("vibing-nvim_nvim_list_windows", 1, true))
    assert.is_truthy(body:find("Current vibing.nvim chat buffer number: 322", 1, true))
  end)

  it("reads the project prompt and profile context files", function()
    Fs.ensure_dir(root .. "/.vibing")
    vim.fn.writefile({ "project-prompt-marker" }, root .. "/.vibing/system-prompt.md")
    vim.fn.writefile({ "profile-context-marker" }, root .. "/ops.md")
    local config = {
      ai = {
        profiles = {
          { name = "implementer", context_files = { "ops.md" } },
        },
      },
    }

    local body = text(Instructions.lines({ cwd = root, profile = "implementer" }, config, "vibing-nvim"))

    assert.is_truthy(body:find("project-prompt-marker", 1, true))
    assert.is_truthy(body:find("profile-context-marker", 1, true))
  end)

  it("describes the orchestrator report target with the bundled MCP tool name", function()
    local lines = Instructions.lines({
      chat_bufnr = 10,
      orchestrators = { { path = "notes/orchestrator.md", bufnr = 42 } },
    }, {}, "vibing-nvim")
    local body = text(lines)

    assert.is_truthy(body:find("notes/orchestrator.md", 1, true))
    assert.is_truthy(body:find("vibing-nvim_nvim_chat_send_message", 1, true))
  end)

  it("returns nothing for a lightweight call", function()
    assert.same({}, Instructions.lines({ lightweight = true }, {}, "vibing-nvim"))
  end)
end)
