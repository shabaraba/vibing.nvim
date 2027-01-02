#!/usr/bin/env bash
set -e

# vibing.nvim build script
# Builds the chat parser and MCP server on plugin installation

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Everything shipped to Claude Code lives under agent-plugin/, which is what
# .claude-plugin/marketplace.json points `source` at. The repository root is the
# *marketplace* root; the plugin root is one level down.
PLUGIN_SRC_DIR="${SCRIPT_DIR}/agent-plugin"
MCP_DIR="${PLUGIN_SRC_DIR}/mcp-server"
# Not under agent-plugin/: that tree is what Claude Code loads as a plugin, and this is loaded by
# a different CLI entirely (`pi --extension`). It carries the permission gate for the Pi backend,
# which has none of its own, and registers the bundled MCP servers — see pi-extension/src/index.ts.
PI_EXTENSION_DIR="${SCRIPT_DIR}/pi-extension"
VIBING_PARSER_DIR="${SCRIPT_DIR}/tree-sitter-vibing"
VIBING_PARSER_OUTPUT_DIR="${SCRIPT_DIR}/parser"

# Use VIBING_NODE_EXECUTABLE env var if set, otherwise default to "node"
NODE_EXECUTABLE="${VIBING_NODE_EXECUTABLE:-node}"

# Global and user CLI config (Copilot `mcp add`, Claude user-scope cleanup) stays
# untouched unless this build is explicitly opted in. lazy.nvim runs the script
# with no arguments, so that has to be the default (#922).
REGISTER_GLOBAL=0
if [ "${VIBING_REGISTER_GLOBAL:-}" = "1" ]; then
    REGISTER_GLOBAL=1
fi
for _vibing_arg in "$@"; do
    case "$_vibing_arg" in
        --register-global)
            REGISTER_GLOBAL=1
            ;;
        *)
            echo "[vibing.nvim] Error: unknown argument '${_vibing_arg}' (the only flag is --register-global)" >&2
            exit 1
            ;;
    esac
done
unset _vibing_arg

# Delete every parser artifact except the one Neovim is meant to load.
#
# `vim.treesitter.language.add('vibing')` globs `parser/vibing.*` and loads *the first match*, so a
# leftover from an interrupted build is not inert -- a name sorting before "vibing.so" is loaded
# instead of the real parser, and the failure is a wrong grammar rather than a missing one. The
# directory is git-ignored, so nothing surfaces such a file in `git status` either.
#
# This runs before the build, not after, because the run that leaves the garbage behind is by
# definition the one that does not reach its own cleanup: build.sh is killed by SIGKILL when it
# exceeds lazy.nvim's build-step timeout (the same hazard run_with_timeout below exists for), and
# the `rm -f "$parser_tmp"` branches never execute.
prune_stale_parser_artifacts() {
    [ -d "$VIBING_PARSER_OUTPUT_DIR" ] || return 0
    local f pid
    while IFS= read -r -d '' f; do
        case "$f" in
        *.tmp.*)
            # A concurrently running build.sh (a manual rerun while an automated one is
            # still compiling) has a live temp file matching this same glob. Only its own
            # dead runs -- the ones this function exists for -- get pruned; a PID that
            # still answers `kill -0` is a build in progress, not garbage.
            pid="${f##*.tmp.}"
            if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
                continue
            fi
            ;;
        esac
        rm -f "$f"
    done < <(find "$VIBING_PARSER_OUTPUT_DIR" -maxdepth 1 -type f \
        \( -name 'vibing.*' -o -name '.vibing.so.tmp.*' \) \
        ! -name 'vibing.so' -print0 2>/dev/null)
    return 0
}

# The generated parser.c is committed, so building the small chat-boundary parser needs no
# tree-sitter CLI. A missing compiler is non-fatal: Lua falls back to the previous whole-buffer
# Markdown parser mapping, leaving vibing.nvim usable on minimal systems.
build_vibing_parser() {
    local parser_source="${VIBING_PARSER_DIR}/src/parser.c"
    local scanner_source="${VIBING_PARSER_DIR}/src/scanner.c"
    local parser_output="${VIBING_PARSER_OUTPUT_DIR}/vibing.so"
    # Deliberately not "${parser_output}.tmp.$$": that name matches the `parser/vibing.*` glob
    # Neovim loads from. The leading dot keeps the temporary file out of it while staying in the
    # same directory, which is what makes the `mv` below atomic.
    local parser_tmp="${VIBING_PARSER_OUTPUT_DIR}/.vibing.so.tmp.$$"
    local compiler="${VIBING_CC:-cc}"

    if [ ! -f "$parser_source" ] || [ ! -f "$scanner_source" ]; then
        echo "[vibing.nvim] ⚠ Chat Tree-sitter source is missing; using Markdown fallback"
        return 0
    fi
    if ! command -v "$compiler" &> /dev/null; then
        echo "[vibing.nvim] ⚠ C compiler '$compiler' not found; using Markdown fallback"
        return 0
    fi

    if ! mkdir -p "$VIBING_PARSER_OUTPUT_DIR"; then
        echo "[vibing.nvim] ⚠ Could not create parser output directory; using Markdown fallback"
        return 0
    fi
    prune_stale_parser_artifacts
    if "$compiler" -O2 -shared -fPIC -I"${VIBING_PARSER_DIR}/src" \
        "$parser_source" "$scanner_source" -o "$parser_tmp"; then
        if mv "$parser_tmp" "$parser_output"; then
            echo "[vibing.nvim] ✓ Chat Tree-sitter parser built"
        else
            rm -f "$parser_tmp"
            echo "[vibing.nvim] ⚠ Could not install compiled parser; using Markdown fallback"
        fi
    else
        rm -f "$parser_tmp"
        echo "[vibing.nvim] ⚠ Chat Tree-sitter parser build failed; using Markdown fallback"
    fi
}

# Timeouts (seconds) for the `claude plugin ...` cleanup calls below. Those calls
# run only with --register-global / VIBING_REGISTER_GLOBAL=1. Uninstalling a
# plugin is the same subcommand family that hangs (#480/#482). `claude plugin
# list --json` only reads local state, so it gets a shorter budget than the
# subcommands that may hit the network.
readonly CLAUDE_CLI_LIST_TIMEOUT=30
readonly CLAUDE_CLI_TIMEOUT=60

# Kill a process and everything it forked. Killing only the direct child would
# leave a grandchild alive (e.g. a network helper process spawned by `claude`)
# still holding this script's stdout/stderr open, reproducing the exact hang
# run_with_timeout exists to prevent. There's no grace period (SIGTERM then
# SIGKILL) — by the time this runs, the process is already deemed hung, so
# waiting on it to exit cleanly defeats the point of a hard timeout.
kill_tree() {
    local pid="$1"
    if command -v pgrep &> /dev/null; then
        local child
        for child in $(pgrep -P "$pid" 2>/dev/null); do
            kill_tree "$child"
        done
    fi
    kill -9 "$pid" 2>/dev/null
}

# Run a command with a hard timeout. macOS doesn't ship GNU coreutils' `timeout`,
# so this is implemented with a background watchdog instead of relying on it.
# Needed because `claude plugin ...` invocations can hang indefinitely on
# a stalled network call, which otherwise wedges this script forever and gets
# it killed by the caller's own timeout (e.g. lazy.nvim's build-step timeout),
# skipping every step after it.
run_with_timeout() {
    local timeout_secs="$1"
    shift
    "$@" &
    local cmd_pid=$!
    # Poll in ~1s steps instead of a single `sleep timeout_secs` so that killing
    # this watchdog below (once cmd_pid finishes on its own) only orphans a
    # short-lived sleep, not one holding stdout open for the full timeout — an
    # orphaned child of a killed subshell keeps its inherited fds open until it
    # exits on its own, which would otherwise stall any `$(run_with_timeout ...)`
    # or piped caller for the whole timeout period even on success.
    (
        local elapsed=0
        while kill -0 "$cmd_pid" 2>/dev/null && [ "$elapsed" -lt "$timeout_secs" ]; do
            sleep 1
            elapsed=$((elapsed + 1))
        done
        kill_tree "$cmd_pid"
    ) &
    local watchdog_pid=$!
    wait "$cmd_pid" 2>/dev/null
    local cmd_status=$?
    kill "$watchdog_pid" 2>/dev/null
    wait "$watchdog_pid" 2>/dev/null
    return "$cmd_status"
}

echo "[vibing.nvim] Building chat parser and MCP server..."
build_vibing_parser

# Check if Node.js is installed
# Handle both absolute paths and PATH lookups
if [[ "$NODE_EXECUTABLE" = /* ]]; then
    # Absolute path - check if file exists and is executable
    if [ ! -x "$NODE_EXECUTABLE" ]; then
        echo "[vibing.nvim] Error: Node.js not found at '$NODE_EXECUTABLE'. Please install Node.js 18+ from https://nodejs.org/"
        exit 1
    fi
else
    # Relative or command name - check PATH
    if ! command -v "$NODE_EXECUTABLE" &> /dev/null; then
        echo "[vibing.nvim] Error: Node.js not found at '$NODE_EXECUTABLE'. Please install Node.js 18+ from https://nodejs.org/"
        exit 1
    fi
fi

# Check Node.js version
NODE_VERSION=$("$NODE_EXECUTABLE" -v | cut -d'v' -f2 | cut -d'.' -f1)
if [ "$NODE_VERSION" -lt 18 ]; then
    echo "[vibing.nvim] Warning: Node.js version 18+ recommended (found: $("$NODE_EXECUTABLE" -v))"
fi

# The repository's lockfiles are pnpm's, and a node_modules that pnpm laid out (symlinks into
# .pnpm) makes `npm install` crash inside arborist. So pnpm is preferred and npm is the fallback
# for a machine that has only npm.
if command -v pnpm &> /dev/null; then
    PACKAGE_MANAGER=pnpm
elif command -v npm &> /dev/null; then
    PACKAGE_MANAGER=npm
else
    echo "[vibing.nvim] Error: neither pnpm nor npm found. Please install pnpm (or npm)"
    exit 1
fi
echo "[vibing.nvim] Using $PACKAGE_MANAGER"

# Check if MCP directory exists
if [ ! -d "$MCP_DIR" ]; then
    echo "[vibing.nvim] Error: MCP server directory not found: $MCP_DIR"
    exit 1
fi

# Record the exact node binary resolved above so the Claude Code plugin's MCP
# server launcher (agent-plugin/mcp-server/bin/run.sh) can invoke it directly by absolute
# path instead of relying on `node` being on PATH. Claude Code spawns
# plugin-declared MCP server commands with a minimal PATH that doesn't
# include version-manager shims (mise, nvm, volta, asdf, ...), so a bare
# `command: "node"` fails with "Executable not found in $PATH" on any machine
# where node is only installed through one of those. Written after the
# directory check above so a missing agent-plugin/mcp-server/ checkout fails with that
# clear error instead of a raw redirect failure here. `command -v` is
# guaranteed to succeed here (the checks above already proved $NODE_EXECUTABLE
# is either an executable absolute path or resolvable on PATH), so no extra
# empty-value guard is needed around it.
echo "$(command -v "$NODE_EXECUTABLE")" > "${MCP_DIR}/bin/.node-path"

# npm's audit and funding requests are pure registry round-trips that say nothing about whether
# the install succeeded, and against a warm cache they are most of what `npm install` spends here.
# agent-plugin/mcp-server/bin/run.mjs turns them off for the same reason, where it matters far
# more: that path runs under Claude Code's 30s MCP startup deadline.
readonly NPM_QUIET_FLAGS=(--no-audit --no-fund --silent)

# The repository's lockfiles are pnpm's. Without this, npm writes a package-lock.json that nothing
# commits and that would change the MCP server's build fingerprint.
readonly NPM_INSTALL_FLAGS=("${NPM_QUIET_FLAGS[@]}" --no-package-lock)

readonly PNPM_INSTALL_FLAGS=(--reporter=silent --config.confirmModulesPurge=false)

pnpm_accepts_root_workspace_file() {
    (cd "$SCRIPT_DIR" && pnpm --version &> /dev/null)
}

install_root_dependencies() {
    if [ "$PACKAGE_MANAGER" = npm ]; then
        npm install "${NPM_INSTALL_FLAGS[@]}"
    elif pnpm_accepts_root_workspace_file; then
        pnpm install "${PNPM_INSTALL_FLAGS[@]}"
    else
        pnpm install "${PNPM_INSTALL_FLAGS[@]}" --ignore-workspace --no-lockfile
    fi
}

install_mcp_dependencies() {
    if [ "$PACKAGE_MANAGER" = pnpm ]; then
        pnpm install "${PNPM_INSTALL_FLAGS[@]}" --ignore-workspace
    else
        npm install "${NPM_INSTALL_FLAGS[@]}"
    fi
}

run_mcp_build_script() {
    if [ "$PACKAGE_MANAGER" = pnpm ]; then
        pnpm run --silent --ignore-workspace build
    else
        npm run build --silent
    fi
}

# Install root dependencies. Nothing at the root is bundled any more -- the only build left is
# the MCP server's, below, and agent-plugin/mcp-server/package.json declares its own runtime
# dependencies (#792) rather than relying on this install to hoist them.
echo "[vibing.nvim] Installing root dependencies..."
cd "$SCRIPT_DIR"
install_root_dependencies

# One-shot cleanup for checkouts that predate the mote removal. The integration is
# gone (diffs come from a per-request git tree snapshot now), so these downloaded
# binaries are dead weight -- and they are git-ignored, so nothing else deletes them.
rm -f bin/mote-darwin-arm64 bin/mote-darwin-x64 bin/mote-linux-arm64 bin/mote-linux-x64

# Build MCP server
cd "$MCP_DIR"

echo "[vibing.nvim] Installing MCP server dependencies..."
install_mcp_dependencies

echo "[vibing.nvim] Building TypeScript..."
run_mcp_build_script

# Record the fingerprint run.mjs's self-build check compares against (same
# algorithm, via bin/build-fingerprint.mjs), so run.mjs recognizes this build as
# fresh on first launch instead of spending a `npm ci` + `npm run build` on the
# very tree that was just built.
"$NODE_EXECUTABLE" bin/write-fingerprint.mjs

# Build the Pi extension: the permission bridge and the bundled MCP registration.
#
# No install step: pi-extension/ declares no dependencies and is compiled by the typescript already
# installed at the root, so there is no second node_modules and no second lockfile for audit:deps
# and Dependabot to have to cover.
#
# Non-fatal on purpose, unlike the MCP server check below: a user who does not use the Pi backend
# should not have their install fail over it. The cost of skipping is paid at the right moment
# instead — lua/vibing/infrastructure/hooks/pi_settings_generator.lua raises when the bundle is
# missing, and pi_command_builder.permission_args then restricts the turn to read-only tools rather
# than letting Pi run its bash with no gate.
if [ -d "$PI_EXTENSION_DIR" ]; then
    echo "[vibing.nvim] Building Pi extension..."
    if (cd "$SCRIPT_DIR" && ./node_modules/.bin/tsc -p pi-extension); then
        echo "[vibing.nvim] ✓ Pi extension built"
    else
        echo "[vibing.nvim] ⚠ Pi extension build failed; the pi backend will run read-only"
    fi
fi
cd "$MCP_DIR"

# Verify build succeeded
if [ -f "dist/index.js" ]; then
    echo "[vibing.nvim] ✓ MCP server built successfully"

    # vibing.nvim is NOT installed into Claude Code's global state. Its plugin
    # (agent-plugin/) is handed to the CLI per session with `--plugin-dir`,
    # assembled in lua/vibing/infrastructure/plugins/plugin_dirs.lua. The MCP
    # tool names are identical either way — the prefix comes from plugin.json's
    # `name`, not from how the plugin was loaded (measured on claude 2.1.231).
    #
    # That removes three standing problems at once: `claude plugin ...` calls
    # that hang and needed the watchdog above (#480/#482), a plugin cache that
    # had to be rsync'd and symlinked back to this checkout on every build, and
    # an MCP server that updated independently of the Neovim plugin it serves —
    # so a worktree edited its own copy while a different one actually ran.
    #
    # Machines that already have the old user-scope install can still clean it up,
    # but only when asked (--register-global or VIBING_REGISTER_GLOBAL=1). An
    # inline `--plugin-dir` plugin wins over an installed one of the same name
    # (measured), so a leftover is inert rather than a conflict, and a default
    # build must not rewrite ~/.claude or ~/.copilot to remove it (#922).
    cd "$SCRIPT_DIR"

    MCP_SERVER_PATH="${MCP_DIR}/dist/index.js"
    # Quoted so paths containing spaces stay a single argument when the user copy-pastes the hint
    MANUAL_MCP_ARGS="$(printf '%q %q' "$NODE_EXECUTABLE" "$MCP_SERVER_PATH")"

    if [ "$REGISTER_GLOBAL" -ne 1 ]; then
        echo "[vibing.nvim] No global or user CLI config was changed."
        echo "[vibing.nvim] Opt in with: ./build.sh --register-global"
        echo "[vibing.nvim] or: VIBING_REGISTER_GLOBAL=1 ./build.sh"
        echo "[vibing.nvim] That adds the Copilot MCP server and removes a legacy Claude user-scope install."
        echo "[vibing.nvim] To do it yourself:"
        echo "[vibing.nvim]   copilot mcp add vibing-nvim -- $MANUAL_MCP_ARGS"
        echo "[vibing.nvim]   claude mcp remove vibing-nvim --scope user"
        echo "[vibing.nvim]   claude plugin uninstall vibing-nvim@vibing"
        echo "[vibing.nvim]   claude plugin marketplace remove vibing"
        echo "[vibing.nvim]   claude plugin uninstall vibing-nvim@vibing-nvim"
        echo "[vibing.nvim]   claude plugin marketplace remove vibing-nvim"
        exit 0
    fi

    echo "[vibing.nvim] Updating global CLI config (--register-global)."
    if command -v claude &> /dev/null; then
        # Legacy direct "vibing-nvim" mcpServers registration (e.g. from `claude
        # mcp add`, predating the plugin install). That path hardcodes a single
        # RPC port and silently targets the wrong Neovim instance whenever more
        # than one is running. It exits non-zero when no such entry exists, which
        # is the common case, so only a success is reported as a change.
        if claude mcp remove vibing-nvim --scope user &> /dev/null; then
            echo "[vibing.nvim] Global change: claude mcp remove vibing-nvim --scope user"
        fi

        # The user-scope plugin install and its marketplace, from before #618 —
        # under the current name and the pre-rename one. These are historical
        # identifiers to clean up, not configuration to follow, which is why they
        # appear nowhere else in the repository any more.
        #
        # Gated on evidence rather than fired unconditionally: each
        # `claude plugin ...` call is a process spawn under a 60s watchdog. One
        # `list` answers for all four.
        PLUGIN_LIST_JSON="$(run_with_timeout "$CLAUDE_CLI_LIST_TIMEOUT" claude plugin list --json 2>/dev/null)" || true
        for legacy_marketplace in "vibing" "vibing-nvim"; do
            # The closing quote is part of the pattern on purpose: "vibing-nvim@vibing" is a
            # prefix of "vibing-nvim@vibing-nvim", so an unanchored match would report the
            # pre-rename install as the current one and print a misleading line.
            case "$PLUGIN_LIST_JSON" in
                *"\"vibing-nvim@${legacy_marketplace}\""*)
                    for legacy_cmd in "uninstall vibing-nvim@${legacy_marketplace}" "marketplace remove ${legacy_marketplace}"; do
                        # shellcheck disable=SC2086 # word-split on purpose: both are fixed, space-free tokens
                        if run_with_timeout "$CLAUDE_CLI_TIMEOUT" claude plugin $legacy_cmd &> /dev/null; then
                            echo "[vibing.nvim] Global change: claude plugin ${legacy_cmd}"
                        else
                            echo "[vibing.nvim] ⚠ claude plugin ${legacy_cmd} failed; run it by hand"
                        fi
                    done
                    ;;
            esac
        done
    fi

    # Register the built MCP server with a CLI that speaks `<cli> mcp add`.
    # Copilot exits 1 when the name already exists, so an existing entry is
    # detected first and left untouched — re-running build.sh must not report a false failure,
    # and a hand-edited config must never be clobbered.
    #
    # No port is baked into the registration: the MCP server takes `rpc_port` as an explicit
    # argument on every tool call (agent-plugin/mcp-server/src/rpc.ts throws without it) and reads no port
    # from its environment, so persisting one via `--env` would only enshrine a value nothing
    # reads and mislead anyone running Neovim on a non-default port.
    register_mcp_server() {
        local cli="$1"
        command -v "$cli" &> /dev/null || return 0

        if "$cli" mcp list 2>/dev/null | grep -qE '^[[:space:]]*vibing-nvim[[:space:]]'; then
            # `copilot mcp list` renders a disabled server exactly like an enabled one, so the
            # plain-text hit above is not proof it will actually be launched. Only copilot has
            # this per-server flag and only its --json view exposes it; codex has no equivalent.
            if [ "$cli" = "copilot" ] && copilot mcp list --json 2>/dev/null |
                "$NODE_EXECUTABLE" -e "const e=(JSON.parse(require('fs').readFileSync(0,'utf8')||'{}').mcpServers||{})['vibing-nvim'];process.exit(e&&e.enabled===false?0:1)" 2>/dev/null; then
                echo "[vibing.nvim] ⚠ vibing-nvim MCP server is registered with copilot but disabled"
                echo "[vibing.nvim] Enable it from copilot, or replace it: copilot mcp remove vibing-nvim && copilot mcp add vibing-nvim -- $MANUAL_MCP_ARGS"
                return 0
            fi
            echo "[vibing.nvim] ✓ vibing-nvim MCP server already registered with $cli"
            echo "[vibing.nvim] To update it: $cli mcp remove vibing-nvim && $cli mcp add vibing-nvim -- $MANUAL_MCP_ARGS"
            return 0
        fi

        echo "[vibing.nvim] Global change: $cli mcp add vibing-nvim -- $MANUAL_MCP_ARGS"
        if "$cli" mcp add vibing-nvim -- "$NODE_EXECUTABLE" "$MCP_SERVER_PATH" 2>/dev/null; then
            echo "[vibing.nvim] ✓ Registered vibing-nvim MCP server with $cli"
        else
            echo "[vibing.nvim] ⚠ Warning: $cli MCP registration failed"
            echo "[vibing.nvim] You can manually register by running: $cli mcp add vibing-nvim -- $MANUAL_MCP_ARGS"
        fi
    }

    # Not codex: since the codex backend loads the plugin per session the way claude does --
    # `-c mcp_servers.vibing-nvim.*` and `-c developer_instructions` overrides assembled in
    # lua/vibing/infrastructure/adapter/modules/codex_plugin_config.lua, because codex has no
    # `--plugin-dir` -- a global `codex mcp add` entry is no longer needed. One this script made
    # earlier is left alone rather than removed: the per-session override deep-merges over it,
    # so it is inert inside vibing.nvim, and it may be what a plain `codex` session outside
    # Neovim relies on.
    if command -v codex &> /dev/null &&
        codex mcp list 2>/dev/null | grep -qE '^[[:space:]]*vibing-nvim[[:space:]]'; then
        echo "[vibing.nvim] ℹ vibing-nvim is still registered globally with codex; vibing.nvim now"
        echo "[vibing.nvim]   passes it per session, so that entry is only needed for codex sessions"
        echo "[vibing.nvim]   started outside Neovim. Remove it with: codex mcp remove vibing-nvim"
    fi
    register_mcp_server copilot

    exit 0
else
    echo "[vibing.nvim] ✗ Build failed: dist/index.js not found"
    exit 1
fi
