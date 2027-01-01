local NewSession = require("vibing.application.chat.handlers.new_session")

local RECALL_PROMPT = "Re-read this chat's own buffer to restore the conversation so far "
  .. "(the vibing-chat-recall skill describes how, where it is available). "
  .. "Then reply with a one-line acknowledgment and resume the work in progress in the same turn: "
  .. "continue only what the conversation already authorizes, ask before an outward-facing or "
  .. "hard-to-reverse step the user did not request; before redoing an action with no recorded "
  .. "result, check whether it took effect. Ask if there is no clear next step."

---frontmatterの `agent` / `model` を引き継ぎ先として、このチャットの履歴を読み直させる。
---session_idは捨てる。別のバックエンドやモデルは前のセッションを再開できないので、
---文脈はバッファから組み直す
---
---引き継ぎ状態（frontmatter の `handoff_state`）があるチャットでは、全文の読み直しではなく状態＋
---未反映の交換だけをプロンプトに埋め込んで渡す。状態が無い・大きすぎる場合は従来の
---全文読み直しに落とす（`/recall` の既存用途はそのまま保つ）。
---@param _ string[]
---@param chat_buffer Vibing.ChatBuffer
---@return boolean handled
---@return string? expanded
return function(_, chat_buffer)
  NewSession.execute("", chat_buffer)

  local ok, HandoffState = pcall(require, "vibing.application.chat.handoff_state")
  if ok and HandoffState and HandoffState.resume_payload then
    local payload = HandoffState.resume_payload(chat_buffer)
    if payload then
      return true, payload
    end
  end

  return true, RECALL_PROMPT
end
