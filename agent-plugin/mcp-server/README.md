# vibing.nvim MCP Server

Model Context Protocol (MCP) server for Neovim integration via vibing.nvim.

## Architecture

This MCP server enables Claude Code to interact with a running Neovim instance through a non-blocking RPC architecture:

```text
┌─────────────────────────────────────────────────────────┐
│ Neovim Process                                           │
│  ├─ RPC Server (lua/vibing/rpc_server.lua)              │
│  │   └─ vim.loop async TCP server (port 9876)           │
│  │       - Non-blocking I/O via libuv                    │
│  │       - vim.schedule() for safe API calls             │
│  │                                                        │
│  └─ Claude Code (subprocess)                             │
│       └─ MCP Server (this package)                       │
│            └─ TCP client → Neovim RPC server             │
│                 └─ JSON-RPC protocol                     │
└─────────────────────────────────────────────────────────┘
```

**Key Benefits:**

- **No Deadlocks**: Neovim's RPC server uses async I/O (libuv), never blocks
- **Safe API Access**: `vim.schedule()` ensures API calls run on main event loop
- **Bidirectional**: MCP server can both read and write Neovim buffers

## Installation

### Option 0: vibing.nvim's own bundled plugin (the default — nothing to install)

This MCP server ships inside vibing.nvim's [Claude Code plugin](https://code.claude.com/docs/en/plugins),
alongside Neovim-aware skills and an `nvim-navigator` subagent. vibing.nvim hands the plugin
directory to the `claude` CLI per session with `--plugin-dir`, so it is never installed into
Claude Code's global state and never has to be kept in sync with anything: the server that runs
is always the one in the checkout that spawned it — a git worktree included.

`../../build.sh` builds it; there is no registration step. The tools arrive as
`mcp__plugin_vibing-nvim_vibing-nvim__*`, the same names a marketplace install produced, because
the prefix comes from `../.claude-plugin/plugin.json`'s `name` rather than from how the plugin
was loaded.

The consequence worth knowing: a `claude` session started outside Neovim does not get these
tools. Reaching a running Neovim was always the point of them, so there is no opt-in for it.

The manual options below remain useful for development, for a non-default RPC port/timeout, or
for Copilot. A default `../../build.sh` prints the `copilot mcp add` command and writes its build
outputs only inside the checkout (npm's own cache and logs aside). `../../build.sh --register-global`
runs that add (Copilot has no per-session equivalent of Claude's `--plugin-dir` for this server) and
prints a `Global change:` line for it.
Codex is handed the server per session too, as `-c mcp_servers.vibing-nvim.*` overrides, so a
global `codex mcp add` entry is only needed for codex sessions started outside Neovim
(`handbook/architecture/plugin-and-commands.md` → "Codex").

**Upgrading:** an older user-scope plugin stays installed through a default `../../build.sh`.
`../../build.sh --register-global` removes it and prints each change; the same run also adds the
Copilot MCP server when `copilot` is on `PATH`. By hand:

```text
/plugin uninstall vibing-nvim@vibing
/plugin marketplace remove vibing
```

**Auto-build mechanism:** `mcp-server/bin/run.mjs` hashes `package.json`, `pnpm-lock.yaml`,
`tsconfig.json`, and everything under `src/` into a fingerprint stored at
`dist/.build-fingerprint`, and compares it on every launch. To force a rebuild manually, delete
`dist/.build-fingerprint` (or the whole `dist/` directory) and relaunch, or just run
`pnpm install --ignore-workspace && pnpm run --ignore-workspace build` directly in this directory.

What it does about a mismatch depends on whether there is anything runnable to fall back on, and
that distinction is the whole point. Claude Code allows a plugin's MCP server 30 seconds to start;
a build that overruns it leaves the tools **silently** absent from the session — no error anywhere
the user looks, while the plugin's skills load normally.

- `dist/` holds a finished build of **older** source → it is launched as-is, and
  `bin/rebuild.mjs` runs **detached**, outside the deadline. The session runs one turn on the
  previous server instead of none on a missing one, and the next launch picks up the new build.
- `dist/` holds **no finished build** → there is nothing to launch, so the build runs first. This
  is the only path still inside the deadline, and the only one that can still end with no tools, so
  it says so first — over vibing.nvim's RPC server, which reaches `vim.notify`. The launcher's
  `stderr` does not reach the user (it is captured into Claude Code's own MCP log, and only when
  the connection times out).

The self-build uses pnpm, and falls back to npm on a machine without it. npm crashes on a
`node_modules` that pnpm installed, so in that case the build stops and asks for pnpm instead.

The install avoids registry round-trips (`--prefer-offline`, and `--no-audit --no-fund` on npm), which
are not a fixed cost — the same `npm ci` on the same warm cache was measured at 31.1s
once and ~1.5s hours later. A **cold** cache still takes minutes and no flag helps; the background
rebuild is what absorbs that now. Run `./build.sh` after a dependency bump to do it deliberately —
the same install under no deadline, stamping the fingerprint so the next launch skips the build.
See `handbook/architecture/plugin-and-commands.md` → "The MCP server's own startup budget".

### 1. Build the MCP Server

**Option 1: Using build script (simplest)**

From the repository root (one level above this plugin root, where `build.sh` lives):

```bash
./build.sh
```

**Option 2: Manual build**

```bash
cd agent-plugin/mcp-server
pnpm install --ignore-workspace
pnpm run --ignore-workspace build
```

**Option 3: From Neovim**

```vim
:VibingBuildMcp
```

The build script automatically checks for Node.js 18+, installs dependencies, and compiles TypeScript.

### 2. Configure Claude Code

Add to `~/.claude.json`:

```json
{
  "mcpServers": {
    "vibing-nvim": {
      "command": "node",
      "args": ["/path/to/vibing.nvim/agent-plugin/mcp-server/dist/index.js"],
      "env": {
        "VIBING_NVIM_RPC_PORT": "9876",
        "VIBING_RPC_TIMEOUT": "30000"
      }
    }
  }
}
```

**Environment Variables:**

- `VIBING_NVIM_RPC_PORT`: Neovim RPC server port. vibing.nvim supplies this automatically;
  configure it only when launching the MCP server manually.
- `VIBING_RPC_TIMEOUT`: Request timeout in milliseconds (default: 30000 = 30 seconds)

### 3. Enable MCP in vibing.nvim

```lua
require("vibing").setup({
  integrations = {
    nvim = {
      enabled = true,
      port = 9876,
    },
  },
})
```

## Available Tools

The MCP server exposes the following tools to Claude:

### External CLI Sessions (Claude and Codex)

- **nvim_session_search** — Search actual JSONL transcripts, including conversations started
  outside vibing.nvim. Optional `query` (literal, case-insensitive), `backend`, `session_id`
  (substring), `working_dir` (exact absolute cwd), and `limit` (default 20, maximum 100).
- **nvim_session_read** — Read a found session with required `backend` and `session_id`.
  Optional `offset`, `limit`, and `max_chars`; follow `next_offset` for further pages.

Both tools read local CLI logs directly and work without Neovim RPC. They honor
`CLAUDE_CONFIG_DIR` and `CODEX_HOME`, defaulting to `~/.claude/projects` and
`~/.codex/{sessions,archived_sessions}`. See [the session handoff workflow](../../handbook/mcp-tools.md#external-cli-sessions).

### Buffer Operations

- **nvim_get_buffer** - Get current buffer content
  - `bufnr` (optional): Buffer number (0 for current)
  - `file_path` (optional): A vibing.nvim chat file to read instead, opened in the background if
    it is not already open. Mutually exclusive with `bufnr`; chat files only (use
    **nvim_load_buffer** for an ordinary file)

- **nvim_set_buffer** - Replace buffer content
  - `lines` (required): New content (newline-separated string)
  - `bufnr` (optional): Buffer number (0 for current)

- **nvim_list_buffers** - List all loaded buffers
  - Returns: Array of buffer info (bufnr, name, modified, filetype)

- **nvim_load_buffer** - Load a file into a buffer without displaying it
  - `filepath` (required): Absolute or relative path to file
  - Returns: `{ bufnr, already_loaded }`
  - Use case: give the LSP tools a buffer to work on without changing what the user is looking at

### File Information

- **nvim_get_info** - Get metadata for the current file only, no content (use **nvim_get_buffer** for content)
  - Returns: `{ bufnr, filename, filetype, modified }`

### Cursor Operations

- **nvim_get_cursor** - Get cursor position
  - Returns: `{ line, col }`

- **nvim_set_cursor** - Set cursor position
  - `line` (required): Line number (1-indexed)
  - `col` (optional): Column number (0-indexed)

- **nvim_get_visual_selection** - Get visual selection
  - Returns: `{ lines, start, end }`

### Window Operations

- **nvim_list_windows** - List all windows with their properties
  - Returns: Array of window info (winnr, bufnr, buffer_name, filetype, width, height, position,
    is_current, is_floating)

- **nvim_get_window_info** - Get detailed information for a specific window
  - `winnr` (optional): Window number (0 for current)
  - Returns: Detailed window info including cursor position

- **nvim_get_window_view** - Get window viewport information
  - `winnr` (optional): Window number (0 for current)
  - Returns: `{ winnr, bufnr, topline, botline, width, height, cursor, leftcol }`

- **nvim_list_tabpages** - List all tab pages with their windows
  - Returns: Array of tab info (tabnr, window_count, windows, is_current)

- **nvim_set_window_size** - Resize window
  - `winnr` (optional): Window number (0 for current)
  - `width` (optional): New window width
  - `height` (optional): New window height

- **nvim_focus_window** - Move focus to a specific window
  - `winnr` (required): Window number to focus

- **nvim_win_set_buf** - Set an existing buffer in a specific window
  - `winnr` (required): Window number
  - `bufnr` (required): Buffer number to display

- **nvim_win_open_file** - Open a file in a specific window without switching focus
  - `winnr` (required): Window number
  - `filepath` (required): Path to file to open
  - Returns: `{ success, bufnr }`

### Command Execution

- **nvim_execute** - Execute Neovim command
  - `command` (required): Neovim command string (e.g., "write", "edit foo.txt")

### Background Jobs

- **nvim_job_start** - Start an argv command as a Neovim-owned process that survives the current
  model turn. Use it for a process that must outlive the turn (development server, watcher,
  `--watch` runner, log tailer, queue worker), not for a step of the turn itself. Do not use shell
  `&`, `nohup`, `setsid` or `disown`, and do not register it with the CLI's own background-task
  or monitor mechanism: that registry lives in the CLI process, which vibing.nvim replaces
  between turns and reclaims after an idle period
  - `command` (required): Executable followed by arguments, e.g. `["npm", "run", "dev"]`
  - `from_bufnr` (required): Calling chat buffer to notify when the job exits
  - `name` / `cwd` / `env` (optional): Display name, working directory inside the calling Git
    root, and string environment overrides
  - `ready_pattern` / `ready_timeout_ms` (optional): Plain output substring that changes readiness
    from `pending` to `ready`, and its timeout; process existence alone is never readiness
  - `notify` (optional): `always` (default), `on_failure`, `passive` (append without an LLM turn),
    or `never`
- **nvim_job_status** - Read one job and a bounded output tail
- **nvim_job_list** - List jobs owned by this Neovim instance
- **nvim_job_stop** - Request graceful termination of a job
- **nvim_job_wait** - Wait up to 25 seconds for exit or readiness without stopping on timeout

Full logs and metadata are kept under `<git-root>/.vibing/jobs/`. With notifications enabled, a
completed job is delivered to the originating chat as a new `## Notice` turn once that chat is
idle.

Every backend receives the same per-session policy
(`adapter/modules/background_job_instructions.lua`) on whichever instruction channel it has, and
names `nvim_job_start` only where the bundled server is reachable; the others are told to refuse
instead of substituting. As a deterministic fallback, vibing.nvim's PreToolUse hook rejects Bash
native background mode and shell detachment (`&`, `nohup`, `setsid`, or `disown`) while MCP
integration is enabled, and directs the agent back to `nvim_job_start`.

### Highlighting

- **nvim_highlight_range** - Temporarily highlight a line range so the user can see which code you
  mean. Pair with `nvim_win_open_file` and `nvim_set_cursor` to open and jump there first
  - `bufnr` (required): Buffer number (0 for current)
  - `start_line` (required): First line to highlight (1-indexed)
  - `end_line` (optional): Last line, inclusive (defaults to `start_line`)
  - `duration_ms` (optional): Auto-clear delay, default 3000. `0` keeps it until the next
    highlight or `nvim_clear_highlight`
  - Uses the `VibingHighlight` group, `default link`ed to `Visual` and overridable with
    `hi VibingHighlight ...`

- **nvim_clear_highlight** - Remove the highlight before it times out
  - `bufnr` (required): Buffer number (0 for current)

### Chat

- **nvim_chat_create** - Create a worker chat buffer and return its `bufnr` and `file_path`
  - `position` (optional): Window position, defaults to `back` (buffer only, no window)
  - `working_dir` (optional): Git-root-relative directory the chat runs in; must already exist
  - `from_bufnr` (optional): The calling chat's buffer number, recorded as this chat's
    orchestrator in both files' frontmatter

- **nvim_chat_send_message** - Send a message to a chat buffer and start an AI request
  - `file_path` / `bufnr` (exactly one): The target chat. `file_path` is the form that survives a
    Neovim restart — a buffer number only means anything in the session that issued it, while the
    path is what the chats record in their own frontmatter — and a chat that is not open is
    opened in the background. Passing both is an error rather than a silent preference
  - `message` (required): Message text
  - `sender` (optional): Sender label, defaults to "User"
  - `from_bufnr` (optional): The calling chat's buffer number. Records the orchestration
    relationship in both chat files' frontmatter (`orchestrated` / `orchestrated_by`), so it
    outlives the buffer numbers and file names it was built from

- **nvim_chat_answer_approval** - Answer another chat's pending tool-approval prompt, the stop
  that leaves it at status `waiting_approval` unable to continue or report. **Refused unless the
  user set `permissions.delegated_approval`** — by default only the user can clear that
  prompt, and the error says so
  - `file_path` / `bufnr` (exactly one): The blocked chat, addressed as above
  - `action` (required): `allow_once` / `deny_once` / `allow_for_session` / `deny_for_session` —
    the same four options the prompt offers the user. The `_for_session` pair is written into that
    chat's frontmatter and applies to every later call in it
  - `from_bufnr` (**required**, unlike on the two tools above): The answering chat's buffer
    number. The answer is recorded in the blocked chat as coming from it, so a call that cannot
    say whose decision it was is refused

### Instances

- **nvim_list_instances** - List running Neovim instances with a vibing.nvim RPC server
  - Returns: `{ instances: [{ pid, port, cwd, started_at }] }`

### LSP Operations

- **nvim_lsp** - Query the live LSP of the running Neovim
  - `method` (required): one of
    - `definition` - definition location(s) of the symbol → `{ locations: [{ uri, range }] }`
    - `references` - all references to the symbol → `{ references: [{ uri, range }] }`
    - `hover` - type and documentation → the hover text
    - `type_definition` - type definition location(s) → `{ locations: [{ uri, range }] }`
    - `call_hierarchy_incoming` - callers → `{ calls: [{ from, fromRanges }] }`
    - `call_hierarchy_outgoing` - callees → `{ calls: [{ to, fromRanges }] }`
    - `document_symbols` - all symbols in the buffer → `{ symbols: [...] }`
    - `diagnostics` - errors and warnings → `{ diagnostics: [{ lnum, col, severity, message, source }] }`
  - `bufnr` (optional): Buffer number (0 for current)
  - `line` / `col`: 1-indexed line, 0-indexed column; required for every method except
    `document_symbols` and `diagnostics`

### Quickfix

- **nvim_set_qflist** - Push a route of file:line stops as a NEW quickfix list
  - `items` (required): `[{ filename, lnum, col?, text? }]` in visiting order. `lnum`/`col` are
    1-based here, matching native quickfix — not the 0-based `col` the cursor and LSP tools use
  - `title` (optional): quickfix list title (default `"vibing.nvim"`)
  - `open` (optional): also open the quickfix window, without moving focus
  - Returns: `{ success, count, title, qf_winnr? }`
  - The previous quickfix list is never overwritten — it stays reachable with `:colder`. Any
    invalid or nonexistent stop rejects the whole call rather than being dropped

## Usage Examples

### From Claude Code

```javascript
// Get current buffer content
const content = await use_mcp_tool('vibing-nvim', 'nvim_get_buffer', {});

// Modify buffer
await use_mcp_tool('vibing-nvim', 'nvim_set_buffer', {
  lines: 'line 1\nline 2\nline 3',
});

// Execute Neovim command
await use_mcp_tool('vibing-nvim', 'nvim_execute', {
  command: 'write',
});

// List all buffers
const buffers = await use_mcp_tool('vibing-nvim', 'nvim_list_buffers', {});

// Leave a code tour route in quickfix for the user to replay with :cnext
await use_mcp_tool('vibing-nvim', 'nvim_set_qflist', {
  title: 'Code tour: request handling',
  open: true,
  items: [
    { filename: 'src/server.ts', lnum: 42, text: 'request enters here' },
    { filename: 'src/router.ts', lnum: 17, text: 'dispatched by path' },
  ],
});

// List all windows
const windows = await use_mcp_tool('vibing-nvim', 'nvim_list_windows', {});

// Get current window viewport
const viewport = await use_mcp_tool('vibing-nvim', 'nvim_get_window_view', {});

// Resize current window
await use_mcp_tool('vibing-nvim', 'nvim_set_window_size', {
  winnr: 0,
  width: 100,
  height: 40,
});

// Focus window 1000
await use_mcp_tool('vibing-nvim', 'nvim_focus_window', { winnr: 1000 });

// Open file in specific window without switching focus
await use_mcp_tool('vibing-nvim', 'nvim_win_open_file', {
  winnr: 1000,
  filepath: '/path/to/file.txt',
});

// Set buffer in specific window
await use_mcp_tool('vibing-nvim', 'nvim_win_set_buf', {
  winnr: 1000,
  bufnr: 5,
});

// Load file into buffer without displaying it (for LSP operations)
const { bufnr } = await use_mcp_tool('vibing-nvim', 'nvim_load_buffer', {
  filepath: 'src/logger.ts',
});
// Now use bufnr for LSP operations without disrupting user's view

// Get definition of symbol at line 10, column 5
const definition = await use_mcp_tool('vibing-nvim', 'nvim_lsp', {
  method: 'definition',
  line: 10,
  col: 5,
});

// Who calls this function?
const incomingCalls = await use_mcp_tool('vibing-nvim', 'nvim_lsp', {
  method: 'call_hierarchy_incoming',
  line: 10,
  col: 5,
});

// Diagnostics for the current buffer (no position needed)
const diagnostics = await use_mcp_tool('vibing-nvim', 'nvim_lsp', { method: 'diagnostics' });
```

## Development

### Watch Mode

```bash
npm run dev
```

### Testing

1. Start Neovim with vibing.nvim and MCP enabled
2. Start Claude Code with the MCP server configured
3. Use Claude to interact with your Neovim instance

## RPC Protocol

The server uses a simple JSON-RPC protocol over TCP:

**Request:**

```json
{ "id": 1, "method": "buf_get_lines", "params": { "bufnr": 0 } }
```

**Response:**

```json
{ "id": 1, "result": ["line 1", "line 2", "line 3"] }
```

**Error:**

```json
{ "id": 1, "error": "Buffer not found" }
```

## Troubleshooting

### Connection Refused

- Ensure Neovim is running with MCP enabled
- Check that RPC server port (9876) is not in use
- Verify `VIBING_NVIM_RPC_PORT` matches `integrations.nvim.port`

### Request Timeout

- Default timeout is 30 seconds (configurable via `VIBING_RPC_TIMEOUT` env var)
- For heavy LSP operations (e.g., call hierarchy in large projects), consider increasing timeout:

  ```json
  "env": {
    "VIBING_NVIM_RPC_PORT": "9876",
    "VIBING_RPC_TIMEOUT": "60000"
  }
  ```

- Check Neovim logs for errors in RPC server
- Ensure `vim.schedule()` is not blocked

### Buffer Modifications Not Appearing

- Verify buffer is modifiable (`:set modifiable?`)
- Check if buffer is loaded (`:ls`)
- Reload buffer if needed (`:edit!`)

## License

Same as vibing.nvim (MIT)
