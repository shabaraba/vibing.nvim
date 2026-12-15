local M = {}

M.MAX_IDENTICAL_TOOL_CALLS = 5
M.MAX_EMPTY_MESSAGES = 2

local PLACEHOLDER_CHARS = "[%s\"'`]"

--- @class Vibing.PiLoopGuard
--- @field signature string|nil
--- @field identical_calls integer
--- @field empty_messages integer

--- @return Vibing.PiLoopGuard
function M.new()
  return { signature = nil, identical_calls = 0, empty_messages = 0 }
end

--- @param name string
--- @param args any
--- @return string
local function signature_of(name, args)
  return name .. "\0" .. vim.inspect(args, { newline = "", indent = "" })
end

--- @param text any
--- @return boolean
local function is_placeholder(text)
  return type(text) ~= "string" or text:gsub(PLACEHOLDER_CHARS, "") == ""
end

--- @param message table
--- @return boolean
local function is_empty_message(message)
  local saw_thinking = false
  for _, block in ipairs(message.content or {}) do
    if block.type == "thinking" then
      saw_thinking = true
      if not is_placeholder(block.thinking) then
        return false
      end
    elseif block.type == "text" and not is_placeholder(block.text) then
      return false
    elseif block.type == "toolCall" then
      return false
    end
  end
  return saw_thinking
end

--- @param guard Vibing.PiLoopGuard
--- @param msg table
--- @return string|nil
local function observe_tool_call(guard, msg)
  local signature = signature_of(msg.toolName or "tool", msg.args)
  if signature == guard.signature then
    guard.identical_calls = guard.identical_calls + 1
  else
    guard.signature = signature
    guard.identical_calls = 1
  end
  if guard.identical_calls >= M.MAX_IDENTICAL_TOOL_CALLS then
    return string.format(
      "Pi was stopped: the model issued the same %s call %d times in a row. It looks stuck in a loop; send a new message to continue.",
      msg.toolName or "tool",
      guard.identical_calls
    )
  end
end

--- @param guard Vibing.PiLoopGuard
--- @param msg table
--- @return string|nil
local function observe_assistant_message(guard, msg)
  if type(msg.message) ~= "table" or msg.message.role ~= "assistant" then
    return nil
  end
  if not is_empty_message(msg.message) then
    guard.empty_messages = 0
    return nil
  end
  guard.empty_messages = guard.empty_messages + 1
  if guard.empty_messages >= M.MAX_EMPTY_MESSAGES then
    return string.format(
      "Pi was stopped: the model returned only blank output %d times in a row. Send a new message to continue.",
      guard.empty_messages
    )
  end
end

--- @type table<string, fun(guard: Vibing.PiLoopGuard, msg: table): string|nil>
local observers = {
  tool_execution_start = observe_tool_call,
  message_end = observe_assistant_message,
}

--- @param guard Vibing.PiLoopGuard
--- @param msg table one decoded Pi RPC event
--- @return string|nil reason set when the run should be stopped
function M.observe(guard, msg)
  local observer = observers[msg.type]
  return observer and observer(guard, msg) or nil
end

return M
