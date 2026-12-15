# Pi backend

Pi 1.2.0 is the upstream interface this implementation targets; it has been checked through 1.9.x.
MCP registration and extension loading were measured against Pi 1.9.0 and 0.87.1; a full turn
through the chat is not yet.
Install Pi from <https://pi.dev>, run `./build.sh`,
and choose the backend through `ai.chat.agent` or chat frontmatter `agent: pi`.
Chats default to resident RPC; helpers and subagent chats use oneshot JSON.

```lua
require("vibing").setup({
  ai = {
    chat = { agent = "pi", model = "mlx-community/Qwen3.6-27B-4bit" },
    helpers = { model = "mlx-community/Qwen3.6-27B-4bit" },
    agents = {
      pi = {
        -- path = "/absolute/path/to/pi", -- omit to discover it on PATH
        extensions = { provider = "mlx-local" },
      },
    },
  },
})
```

Configure `ai.helpers.model` too when helpers use Pi: the provider flag requires a model,
and helpers deliberately have a separate model selection. Missing models fail with a configuration
message rather than letting a local provider selection fall back to a cloud default.

Pi reads local provider configuration from `~/.pi/agent/models.json`:

```json
{
  "providers": {
    "mlx-local": {
      "baseUrl": "http://127.0.0.1:8081/v1",
      "api": "openai-completions",
      "apiKey": "not-needed",
      "models": [
        {
          "id": "mlx-community/Qwen3.6-27B-4bit",
          "contextWindow": 32768,
          "maxTokens": 2048
        }
      ]
    }
  }
}
```

## Manual MLX verification

This procedure covers the local MLX model acceptance criterion. The current review environment
had no local model server, so these steps were **not executed during this revision**.
The original PR author reported a run with KAT-Coder-V2.5-Dev-OptiQ-4bit-REAP-18B; that historical
report is not a new verification result.

1. Install `mlx-lm` in a Python virtual environment on an Apple Silicon machine with enough
   memory for the selected model, and start `mlx_lm.server --model mlx-community/Qwen3.6-27B-4bit --port 8081`.
2. Verify `curl http://127.0.0.1:8081/v1/models` lists the model, then confirm
   `pi --provider mlx-local --model mlx-community/Qwen3.6-27B-4bit -p "Say hello"` answers.
3. Open a throwaway Git repository in Neovim with the configuration above. Create a Pi chat.
   Ask it to write `probe.txt` containing `one`, read it, change `one` to `two`, and run
   `printf probe` in the shell. Approve only the calls expected by this procedure.
4. Verify Read, Write, Edit and Bash headers/results are rendered. Verify the real file contains
   `two`, `### Modified Files` appears, a `.vibing/diffs/*.diff` is saved, and `gd` opens it.
5. Send a second prompt about the file. Check the chat session id stays the same and
   `ps -eo pid,command` shows the same `pi --mode rpc` PID across the two completed turns.
6. Start a long reply and cancel with the documented chat cancel action. Send another prompt;
   it must answer on the same session without an error or duplicate response.
7. Put Bash in `permissions_deny`, then ask for a shell command that creates a marker file.
   Verify the denial reaches the model and the marker is absent. Repeat with a denied edit path.

## MCP

Pi 1.2.0 includes an MCP client. The extension registers the servers vibing.nvim resolved (the
bundled `vibing-nvim` server and each plugin's) with `pi.registerMcpServer`, for the session only;
Pi's `mcp.json` is not written, and a server of the same name there wins. The binding variables
(`VIBING_NVIM_RPC_PORT`, `VIBING_PROCESS_ID`, ...) are passed explicitly. Pi names the tools
`mcp__vibing_nvim__<tool>` and runs them through the permission extension like any other tool.
`pi mcp list` shows the user's file-configured servers only.
The prompt names `nvim_*` tools only when the bundled server was registered for the run.
Plan, lightweight and degraded runs disable MCP with `--no-mcp`, which exists from Pi 1.2.0;
`ai.agents.pi.mcp.enabled = false` disables it as well. On an older Pi no server is registered and
the flag is not sent.

## Tool surface

`handbook/configuration.md` → "Pi: the rest of the tool surface". vibing.nvim supplies the
permission gate and the bundled MCP registration. `grep`/`find`/`ls` are enabled through Pi's own
`defaultTools` (they are inactive by default on 0.87.1 and 1.9.0), and compaction uses Pi's
`compaction` setting. The web tools, `todo_write` and `task` live in
[`pi-vibing-tools`](https://github.com/shabaraba/pi-vibing-tools); install it to get them.
This is a breaking change: without the package those four are absent, and the retired
`ai.agents.pi.extensions.web_search` / `.subagents` keys are accepted but ignored for one release.
Measured, not documented: 0.87.1 rejects `--no-mcp`; 1.9.0 loads the extension and registers the
bundled server (`getMcpServers`).

## Loop guard

`modules/pi_loop_guard.lua`, fed from `pi_duplex_protocol.process_line`, ends a run that is stuck.
It trips on 5 identical `tool_execution_start` events in a row (same tool, same arguments) or on 2
consecutive assistant messages whose only content is blank or quote-only thinking and text. A trip
sends `abort` once and completes the turn with an error naming the loop, so it is shown as a failure
and not as a cancellation.

It exists because of a session on Command Code's `deepseek/deepseek-v4.1-flash`: the model said it
would call `nvim_job_start` and emitted the same `bash` call 12 times, then produced blank output and
the gateway ended the stream with `stop_reason: "repetition"`. Pi's Anthropic Messages mapper throws
`Unhandled stop reason: repetition` on that value, so the user saw an opaque error after the run had
already spent its tokens. The gateway's own criterion for `repetition` is undocumented.

## Validation status

Pi実機での検証はユーザー指示により未実施扱いです。
Real Pi, local-model integration, cancellation on a real process and MCP execution are
**not validated for acceptance in this revision**. No measured approval wait floor is declared;
approvals retain kill-and-retry. The unit and conformance tests use synthetic records based on
[the upstream RPC reference](https://pi.dev/docs/latest/rpc) and
[`rpc-types.ts`](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/src/modes/rpc/rpc-types.ts).
The documented MLX procedure above is pending manual execution. Issue #814 remains open.
