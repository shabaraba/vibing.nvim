local Modes = require("vibing.core.constants.modes")

---@class Vibing.ChatInit
local M = {}

function M.setup()
  local commands = require("vibing.application.chat.commands")

  commands.register({
    name = "context",
    handler = require("vibing.application.chat.handlers.context"),
    description = "Add file to context: /context <file_path>",
  })

  commands.register({
    name = "clear",
    handler = require("vibing.application.chat.handlers.clear"),
    description = "Clear context",
  })

  commands.register({
    name = "save",
    handler = require("vibing.application.chat.handlers.save"),
    description = "Save current chat",
  })

  commands.register({
    name = "summarize",
    handler = require("vibing.application.chat.handlers.summarize"),
    description = "Summarize conversation",
  })

  commands.register({
    name = "model",
    handler = require("vibing.application.chat.handlers.model"),
    description = "Set AI model: /model <model>",
  })

  commands.register({
    name = "effort",
    handler = require("vibing.application.chat.handlers.effort"),
    description = string.format("Set reasoning effort: /effort <%s>", table.concat(Modes.EFFORT_VALUES, "|")),
  })

  commands.register({
    name = "profile",
    handler = require("vibing.application.chat.handlers.profile"),
    -- Static text: the names come from `ai.profiles` and are completed at the prompt instead.
    description = "Set chat profile: /profile <name>",
  })

  commands.register({
    name = "help",
    handler = require("vibing.application.chat.handlers.help"),
    description = "Show available slash commands",
  })

  commands.register({
    name = "allow",
    handler = require("vibing.application.chat.handlers.allow"),
    description = "Allow tool: /allow <tool>, /allow Tool(pattern), or /allow -<tool> to remove",
  })

  commands.register({
    name = "deny",
    handler = require("vibing.application.chat.handlers.deny"),
    description = "Deny tool: /deny <tool> or /deny -<tool> to remove",
  })

  commands.register({
    name = "ask",
    handler = require("vibing.application.chat.handlers.ask"),
    description = "Ask before using tool: /ask <tool> or /ask -<tool> to remove",
  })

  commands.register({
    name = "permission",
    handler = require("vibing.application.chat.handlers.permission"),
    description = "Set permission mode: /permission <default|acceptEdits|plan|auto|dontAsk|bypassPermissions>",
  })

  commands.register({
    name = "permissions",
    handler = require("vibing.application.chat.handlers.permissions"),
    description = "Build and add permission rules: /permissions or /perm",
  })

  commands.register({
    name = "perm",
    handler = require("vibing.application.chat.handlers.permissions"),
    description = "Alias for /permissions",
  })

  commands.register({
    name = "new-session",
    handler = require("vibing.application.chat.handlers.new_session"),
    description = "Reset session and start fresh: /new-session",
  })

  commands.register({
    name = "recall",
    handler = require("vibing.application.chat.handlers.recall"),
    description = "Drop the session and re-read this chat on the frontmatter's agent/model: /recall",
  })
end

return M
