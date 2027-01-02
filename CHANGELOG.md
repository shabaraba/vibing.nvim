# Changelog

## Unreleased

### Breaking Changes

- **The Codex backend now requires codex 0.140+.** Lightweight calls (chat title generation,
  `/summarize`, daily summary) are run with `--ignore-user-config --strict-config`, so that they
  cannot reach the user's MCP servers and so that a renamed Codex config key fails the call instead
  of silently removing a restriction. Both flags were verified present in 0.140.0 and 0.147.0;
  older releases were not tested. Ordinary chat is unaffected — only lightweight calls would fail,
  with an unknown-argument error. `--ignore-user-config` also drops `model_provider`; lightweight
  calls copy that provider back from `config.toml` (see Fixed). When the copy cannot be made,
  vibing.nvim warns once per Neovim session rather than letting the default OpenAI endpoint be
  discovered from a bill or an unexplained 401.

- **Remove the inline code action feature.** The `:VibingInline` command, its
  action picker/preview UI, and the `language.inline` configuration option have
  been removed. Use the chat interface (`:VibingChat`) for code assistance instead.

### Changed

- **Per-request diffs now come from a git tree snapshot, and mote is gone.** In a git working
  directory, a turn that runs a tool capable of writing snapshots the working tree as a git tree
  object and diffs it against a second snapshot when the response completes, so a change made
  through Bash (`sed -i`, `mv`, a formatter) is now tracked exactly like an `Edit` — which the
  previous mechanism could not do, because it only backed up the file a write tool named in its
  arguments. A turn that only reads takes no snapshot at all. Your index and working
  tree are never touched (`git add -A` runs against a temporary `GIT_INDEX_FILE`, so it takes no
  `.git/index.lock`), and nothing is committed to a branch.

  That covers what the opt-in mote backend was there for, without an external binary or a setup
  step, so mote is removed along with `diff.mote`, `diff.tool = "mote"`, the `mote_dirs` /
  `mote_cwd` frontmatter keys, `:VibingMoteDir`, `:VibingCleanMote`, and the bundled binaries and
  their download step in `build.sh`. The mote backend itself is of course gone, but **nothing errors
  and nothing has to change before you upgrade:** a config carrying the old settings still loads,
  warns once, and runs on the snapshot path instead — `diff.tool = "mote"` behaves as `"git"`,
  while `diff.mote` and the frontmatter keys are ignored, and the two commands survive as stubs
  that explain the replacement. Deleting the settings is all there is to do, whenever you get to
  it.

  Two things do change in kind. **Untracked** files matched by `.gitignore` no longer appear in a
  patch — a tracked file still does, even if it matches an ignore pattern, since `.gitignore` only
  governs what gets added — and an excluded one is still listed under `### Modified Files` when a
  write tool reported it (`.vibing/` itself is always excluded, git-ignored or not). And two cases
  keep the old per-tool backups for that turn: a working directory outside any git repository, and
  a turn whose write window overlapped another chat's in the same worktree, where a shared tree
  cannot say whose change was whose. Patch files written by mote can still be viewed but no longer
  reverted; use git to undo those.

### Fixed

- **Codex lightweight calls keep the configured model provider (#925).** Title generation,
  `/summarize` and the daily summary still run with `--ignore-user-config` so they cannot reach
  MCP servers, but the user's `model_provider`, that provider's `[model_providers.<id>]`
  definition, `openai_base_url`, and the configured `model` (when no helper model is passed with
  `-m`) are copied back as `-c` overrides. A configured `ai.helpers.model` is still the model
  those calls use, on that same provider. The one-time provider warning runs only when that copy
  cannot be made.

### Added

- **Codex replies now end with a `### Tokens` section too.** The adapter consumes
  `turn.completed.usage` and shows input, cached input, output and reasoning output. Because Codex
  reports cumulative session counters on resume, each heading retains the exact totals and the
  next reply displays their delta. The first observed reply in an existing session is explicitly
  labelled as a session total; Codex does not expose current context fill, so the section does not
  fabricate Claude's context gauge or warning.

- **`agent.token_usage.auto_compact` now also controls Codex's native compaction.** With the
  option enabled, ordinary `codex exec` calls — new and resumed alike — receive
  `model_auto_compact_token_limit=<at>` as a per-process config override. Codex owns the trigger
  because its JSONL stream does not expose the context figure to vibing.nvim; no extra prompt turn
  is inserted. Lightweight calls do not inherit the chat threshold, and disabling the option
  leaves Codex's own default compaction behavior untouched. `focus` remains Claude-only.

- **Project-local Codex permission profiles.** vibing.nvim creates
  `.vibing/codex-permissions.toml` when initializing a project (and backfills it when `.vibing/`
  already exists), without overwriting an existing file. The generated profile enables workspace
  and Git metadata writes. vibing.nvim converts it to deterministic `-c` overrides for new and
  resumed ordinary turns, keeps plan and utility calls read-only, rejects project-local
  `:danger-full-access`, and maps `.git = "write"` to the common Git directory in linked worktrees.
  Git-tracked profiles fail closed unless explicitly trusted with
  `permissions.codex_allow_tracked_profile = true`. Set
  `permissions.codex_profile_file = false` to disable loading it.

- **`nvim_get_buffer` (MCP): `tail_lines` and `last_section` read only part of a buffer.** A
  vibing.nvim chat can run to hundreds of thousands of lines, and reading it all is effectively
  the same as not being able to read it at all. `tail_lines: N` returns only the last N lines;
  `last_section: true` cuts at the last `## User` / `## Assistant` / `## Request` / `## Report` /
  `## Notice` heading; the two combine to take the last N lines of the last section. The result
  reports the buffer's real total line count whenever the window actually truncated it, so a
  caller that only saw the tail still learns the overall scale.

- **`:VibingChatHandoff [position]` — continue a long chat in a new one that carries only its
  summary.** The current chat is summarized (the `## summary` stays in it, as with
  `:VibingSummarize`), and a new chat opens whose first, still unsent User message starts with
  that summary; type the next instruction under it and send. The new chat inherits the source's
  model, effort, permissions, working directory and language, starts a fresh session, and records
  the source in `continued_from` (kept in step with renames). The summary is placed in the message
  rather than read back with a tool, because a tool call re-reads the whole context and the file
  would then stay in every later request. This is the cheap way out of a chat the `### Tokens`
  warning flags, and the cheaper one once the prompt cache has gone cold — a cold `/compact`
  re-reads the whole conversation at creation price first. The warning now names it.

- **Codex: warn when lightweight calls leave your configured provider.** On the first lightweight
  Codex call of a Neovim session, vibing.nvim asks Codex itself which provider is configured
  (`codex doctor --json`, which reports the _resolved_ `model_provider` — no `config.toml` parsing,
  so a provider set through a profile is not missed and one in an inactive section is not
  misreported) and warns once if it is not the `openai` default. The probe is asynchronous and
  nothing waits for it; if Codex cannot answer, nothing is said. Controlled by
  `agent.codex_provider_notice.enabled`, which — unlike `subagent` and `auto_resume_on_limit` —
  defaults to `true`: it spends no tokens, and a warning about a change you cannot otherwise see is
  useless if it is off until you ask for it. Set it to `false` to stop the warning and its probe.

## 7.1.0 (2027-01-02)

## What's Changed
* feat(chat): store the handoff state as per-purpose bundles by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/1009
* fix(mcp): prefer pnpm in the MCP server self-build by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/1010
* feat(project): run a goal as coordinated worker chats with :VibingProject by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/1011


**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v7.0.0...v7.1.0

## 7.0.0 (2027-01-01)

## What's Changed
* feat(integrations): show chat status marks in the pile.nvim sidebar by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/969
* fix(rpc): keep another Neovim from deleting or overwriting a running instance's comm dir by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/983
* feat(integrations): group a worktree chat and its files in pile by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/982
* feat(mcp): expose pile groups and window colors through MCP tools by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/981
* fix(integrations): make pile status marks distinguishable and mark idle chats by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/978
* feat(integrations): open a turn's modified files as a pile group by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/979
* feat(integrations): add buffers selected in the pile sidebar to the chat context by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/980
* feat(permissions): add trust_background_jobs to skip the Bash prompt for nvim_job_start by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/985
* feat(pi): bring claude-level tools and harness to the Pi backend by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/988
* fix(build): prefer pnpm over npm when installing dependencies by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/987
* fix(chat): refuse to send when the chat's frontmatter cannot be read by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/989
* feat(completion): offer Pi's skills in the slash menu as /skill:<name> by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/990
* feat(skills): make vibing-chat-recall resume the work in progress by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/991
* feat(pi): stop looping runs and compact Pi sessions at the configured threshold by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/992
* feat(pi): add ai.agents.pi.extensions.agent_dir and refuse Pi older than 1.2.0 by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/993
* fix(pi): harden the permission gate against other Pi extensions by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/994
* feat(pi)!: leave web, todo, subagent, compaction and tool activation to Pi and pi-vibing-tools by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/995
* fix(ui): rotate gradient colours instead of re-creating line marks by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/998
* chore(deps-dev): bump prettier from 3.10.1 to 3.10.2 in the minor-and-patch group by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/986
* fix(pi): do not count tool-calling messages as blank output in the loop guard by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/999
* fix(chat): keep the session when the provider rejects one request by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/1000
* feat(opencode): align instructions, skills and approvals with other backends by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/1004
* docs: split doc/vibing.txt into per-topic help files by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/1003
* chore(deps-dev): bump the minor-and-patch group with 3 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/1001
* chore(deps-dev): bump @types/node from 26.6.11 to 26.6.12 in /agent-plugin/mcp-server in the minor-and-patch group by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/1002
* chore(deps-dev): bump typescript from 7.0.2 to 7.1.2 in the minor-and-patch group by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/1005
* chore(deps): bump the minor-and-patch group in /agent-plugin/mcp-server with 2 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/1006


**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v6.2.0...v7.0.0

## 6.2.0 (2026-12-04)

## What's Changed
* fix(duplex): show turns the CLI starts by itself after a background subagent finishes by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/935
* feat: add OpenCode and Command Code CLI backends by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/937
* feat(chat): configure the values ]v and [v cycle through by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/938
* fix(config): ignore entries this checkout does not register by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/939
* fix(fold): merge reasoning and tool calls into one fold by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/940
* feat(commandcode): apply effort to the resident ACP session by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/941
* fix(orchestration): notify recorded orchestrators when a worker waits for approval by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/942
* fix(commandcode): resume with --session so a moved working_dir keeps the chat by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/944
* feat(commandcode): load vibing's plugin skills and MCP server by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/945
* feat(config): let each backend set its default model by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/943
* feat(prompts): tell every backend where a long-running process belongs by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/946
* feat(completion): offer each backend the skills it actually runs by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/947
* feat(permissions): answer claude's own permission prompts from the chat by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/948
* feat(completion): show the skills each CLI reports in the slash menu by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/950
* fix(chat): ignore non-string tool input when building the call header by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/953
* fix(commandcode): report the real context window for duplex turns by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/954
* chore(deps-dev): bump @types/node from 26.6.5 to 26.6.6 in /agent-plugin/mcp-server in the minor-and-patch group by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/952
* chore(deps-dev): bump the minor-and-patch group with 2 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/951
* fix(chat): write the reply's last chunk before handling the turn's end by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/955
* docs(architecture): explore a resident HTTP MCP server and queued question/approval tools by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/958
* feat(chat): queue questions and approvals as MCP tools by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/959
* fix: complete chat grep with no terms and fix tab terminal spec by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/962
* chore(deps-dev): bump vitest from 5.0.5 to 5.1.0 in /agent-plugin/mcp-server in the minor-and-patch group across 1 directory by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/956
* fix(chat): take the question a turn started by an approval retry ends on by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/957
* feat(chat): add /recall to continue a chat on the frontmatter's agent and model by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/963
* chore(deps): move dev tooling and CI from npm to pnpm and refresh lockfiles by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/964
* test(job): wait for the scheduled finish before the spec ends by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/968
* chore(deps-dev): bump the minor-and-patch group across 1 directory with 4 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/967


**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v6.1.0...v6.2.0

## 6.1.0 (2026-10-31)

## What's Changed
* chore(main): release 6.0.0 by @github-actions[bot] in https://github.com/shabaraba/vibing.nvim/pull/904
* fix(chat): keep a blank line before Tokens after taking a question block by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/905
* chore: add gh-relay label configuration by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/909
* chore(deps): bump the minor-and-patch group in /agent-plugin/mcp-server with 2 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/908
* fix(chat): take a question block the turn tried to stop on before a Stop hook by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/910
* feat(chat): search past chats with a Lua pipeline that a small model keeps up with by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/911
* chore(deps): bump zod from 4.6.5 to 4.6.6 in the minor-and-patch group by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/907
* fix(orchestration): keep the parent informed when a worker resumes after a usage limit by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/912
* ci: bump Node.js to 26 by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/913
* fix(grok): drop session/load catch-up from the new Assistant by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/916
* chore(deps): bump the minor-and-patch group with 2 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/914
* chore(deps): bump the minor-and-patch group in /agent-plugin/mcp-server with 2 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/915
* chore(deps): bump body-parser to 2.4.0 for GHSA-27r3-jxmh-p828 by @shaba-grok-bot in https://github.com/shabaraba/vibing.nvim/pull/933
* chore(deps-dev): bump markdownlint-cli from 0.49.1 to 0.50.0 in the minor-and-patch group by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/918
* chore(deps): bump @modelcontextprotocol/sdk from 1.32.1 to 1.32.2 in /agent-plugin/mcp-server in the minor-and-patch group by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/919
* fix(rpc): require a session token on the local RPC server by @shaba-grok-bot in https://github.com/shabaraba/vibing.nvim/pull/932
* fix: nvim_execute shell commands and nvim_job_start follow Bash permissions by @shaba-grok-bot in https://github.com/shabaraba/vibing.nvim/pull/931
* fix(codex): keep a custom model_provider on lightweight calls by @shaba-grok-bot in https://github.com/shabaraba/vibing.nvim/pull/930
* fix: recover stalled resident CLI turns by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/917
* fix(build): leave global CLI config alone unless opted in by @shaba-grok-bot in https://github.com/shabaraba/vibing.nvim/pull/927
* fix(hooks): document the netcat requirement and warn when nc is missing by @shaba-grok-bot in https://github.com/shabaraba/vibing.nvim/pull/929
* fix(screenshot): use v6 Neovim integration configuration by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/934
* docs: replace removed v5 setup keys with the v6 schema by @shaba-grok-bot in https://github.com/shabaraba/vibing.nvim/pull/928

## New Contributors
* @shaba-grok-bot made their first contribution in https://github.com/shabaraba/vibing.nvim/pull/933

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v6.0.0...v6.1.0

## 6.0.0 (2026-10-14)

## What's Changed
* feat: make Codex profile template configurable by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/759
* chore: update gitignore by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/763
* feat(diff): rework `gd` into a three-pane patch viewer by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/760
* chore: point AGENTS.md and .agents/skills at the Claude originals by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/765
* feat(auto-resume): detect usage limits on every backend by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/764
* fix(permissions): reach codex's own-named built-ins and MCP spelling by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/766
* feat(auto-resume): read codex's reset time from its limit message by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/767
* fix(auto-resume): resolve a stated reset minute to its end, not its start by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/769
* refactor(adapter): descriptor-based CLI backends (ADR 009, P0–P6) by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/770
* refactor(lightweight): resolve every utility call's adapter the same way by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/768
* feat(codex): support choice-list question UI by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/771
* feat(chat): apply summarize and title to linked chats with --linked by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/772
* feat(chat): show a progress tree while --linked runs by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/773
* feat(auto_compact): compact before a delivery from another chat, not only before <CR> by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/785
* chore(deps): bump the minor-and-patch group with 2 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/784
* refactor(adapter): split handle_id into a process id and a turn id by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/775
* refactor(adapter): split the stream registry and finish the handle_id → turn_id rename by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/780
* feat(adapter): add the duplex transport, one resident CLI process per chat by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/781
* feat(permissions): answer a tool approval without killing the CLI by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/786
* docs(rules): update .claude/rules for the process/turn split and the measured gate order by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/787
* test(ci): gate the MCP server's vitest suite, and stop it collecting dist/ by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/791
* feat(permissions): answer nvim_ask_user_question in place instead of killing the turn by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/795
* research(permissions): measure arm B, and decide whether the third shape comes back by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/793
* fix(mcp): tell the model an answered question comes back as a tool result by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/796
* test(e2e): pin the assistant section boundary with an exact-match assertion by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/798
* docs(rules): state the four answer-attribution invariants of the question channel by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/797
* fix(chat): hold every waiting question, not just the last one asked by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/799
* test: close three holes in the gates themselves by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/800
* docs(skills): how to read exit 1 with no failing spec by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/802
* fix(chat): send back the answer, not the question it was asked by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/801
* docs(skills): bound what an orchestrator decides and what it verifies by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/803
* docs(ci-gates): require a new guard to be watched failing by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/804
* docs(testing): make mutation verification a step of its own by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/805
* docs(skills): add a stacked-PR merge procedure by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/806
* fix(duplex): stop a /compact turn wedging the resident CLI process by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/815
* feat(chat): open image and video paths with gx by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/817
* docs(readme): add feature demos and restructure in the common plugin layout by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/825
* docs(readme): add feature demos and restructure in the common plugin layout by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/824
* chore(deps-dev): bump the minor-and-patch group in /claude-plugin/mcp-server with 2 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/818
* chore(deps-dev): bump the minor-and-patch group with 3 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/819
* feat(chat): jump to a slash command's definition with gd by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/822
* feat(chat): cycle frontmatter enum values with ]v and [v by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/823
* fix(annotations): wrap a note that is wider than the window by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/826
* feat(chat): fold rendered tool calls and reasoning by default by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/821
* fix(chat): stop a fold query error from being raised on every turn by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/827
* feat(chat): show a waiting color on line numbers while a prompt holds the turn by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/828
* feat(chat): show background subagent completions and recover dropped notifications by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/829
* Tighten the worker report shape to a few lines by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/832
* feat(chat): reserve messages while a chat is responding by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/833
* fix(orchestration): stop a worker's report from subscribing it to its orchestrator by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/830
* fix(chat): retry a delivery held behind an unsent draft by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/834
* fix(duplex): stop a result the CLI produced for itself from ending the user's turn by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/843
* docs: record worker reuse-vs-new-chat cost and brief-completeness guidance by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/835
* fix(deps): bring pnpm-lock.yaml's brace-expansion in line with package-lock.json by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/850
* fix(mcp-server): declare zod as a direct dependency by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/836
* fix(permissions): always allow ListAgents by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/847
* refactor(adapter): give both transports one first-byte budget and one response shape by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/837
* fix(chat): drop the dead session-corruption callback by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/844
* docs: fix table/conclusion mismatch in worker cost section by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/845
* fix(chat): wake a chat whose turn ended with background subagents outstanding by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/838
* fix(chat): wake a duplex chat whose process is reclaimed with subagents outstanding by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/849
* feat(completion): discover model candidates from each backend CLI by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/852
* chore(deps): bump the minor-and-patch group in /claude-plugin/mcp-server with 3 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/854
* chore(deps-dev): bump the minor-and-patch group with 2 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/853
* fix: allow Codex MCP tools by default by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/856
* fix(chat): register a waiting question under the turn's own chat buffer by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/858
* feat(chat): follow a Markdown link from anywhere in its notation with gf and gd by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/857
* feat(chat): name a changed tool list as a prefix-rewrite cause; index worktrees for CodeGraph by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/855
* feat(codex): add opt-in app-server duplex transport by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/860
* feat(codex): answer native approval requests from the chat in duplex mode by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/863
* fix(codex): 制御ツールを既定で許可する by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/868
* perf(codex): 同一内容のフック再配置を省略し検証の失敗を修正 by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/869
* fix(codex): keep duplex process when model or effort changes by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/871
* feat(chat): add :VibingChatSearch, and fix the E95 behind it by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/876
* chore(deps-dev): bump the minor-and-patch group in /claude-plugin/mcp-server with 2 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/873
* feat(codex): add backends.codex.auto_approve for sandbox escape requests by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/872
* feat(mcp): Claude・CodexのJSONLセッション検索・取得を追加 by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/870
* feat(chat): search chats and CLI sessions with a background agent by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/878
* docs: trim measurements and history out of .claude/rules by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/880
* chore(deps-dev): bump the minor-and-patch group with 2 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/884
* Add chat profiles to control what each chat loads per request by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/883
* feat(chat): show search summaries in a separate Telescope pane by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/881
* feat(grok): serve chats over a resident grok agent stdio ACP process by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/885
* fix(codex): 並行チャットでも編集の patch を生成する by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/877
* feat!: 設定APIを用途別に再構成し補助agentを独立設定できるようにする by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/886
* fix(chat-search): gitignore 対象の過去チャットも検索する by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/887
* perf(mcp): load the server in the launcher's own process by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/859
* fix(summary): resolve reference links from conversation evidence by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/888
* fix(mcp): support delegated Codex native approvals by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/890
* fix(subagents): avoid waiting on exited CLI processes by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/891
* docs: rename subagents_lost to process_killed in background subagents rule by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/892
* refactor(adapter): make duplex protocols explicit by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/893
* docs: describe explicit duplex protocols in architecture rule by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/894
* fix(codex): correlate native approvals and preserve cancellation by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/895
* fix(codex): surface duplex hook blocks and retry approved calls by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/896
* refactor(diff): name per-turn artifacts as diffs by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/897
* docs(rules): rename patch artifacts to diffs by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/898
* feat(adapter): add Pi RPC backend for local models by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/816
* refactor: rename claude-plugin to agent-plugin by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/900
* chore: ignore the pnpm store directory by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/903
* chore(deps-dev): bump @types/node from 26.6.4 to 26.6.5 in /agent-plugin/mcp-server in the minor-and-patch group by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/901
* chore(deps-dev): bump the minor-and-patch group with 2 updates by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/902
* chore(main): release 6.0.0 by @github-actions[bot] in https://github.com/shabaraba/vibing.nvim/pull/762


**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.9.0...v6.0.0

## 5.9.0 (2026-09-12)

## What's Changed
* feat(summary): list PRs handled in the chat under the issue section by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/727
* feat: support backend model frontmatter completion by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/729
* fix(mcp): keep RPC routing out of cached prompts by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/730
* fix(codex): restore per-turn patches and diff previews by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/731
* fix(codex): recognize bundled MCP tool names by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/732
* feat(codex): load project-local permission profiles by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/734
* feat(codex): show token usage and configure auto-compaction by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/733
* feat(chat): add boundary-aware Tree-sitter parser by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/736
* fix(orchestration): stop workers reporting user-initiated turns to the orchestrator by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/737
* fix(build): prune stale Tree-sitter parser artifacts by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/738
* fix(diff): synthesize patches for gitignored files from PreToolUse backups by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/739
* fix(chat): split prose that follows a closing code fence by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/740
* fix(chat): open markdown links from label text by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/741
* test(orchestration): cover the held completion edge on the on_sent dispatch path by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/742
* feat(agent): pass cost-related environment variables to the Claude CLI by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/743
* feat(mcp): add agent.mcp.user_servers to exclude user-level MCP servers by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/745
* refactor(frontmatter): unify the frontmatter parsers behind one YAML codec by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/746
* feat(grok): fence lightweight calls from project instructions and hooks by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/748
* chore(deps): audit both npm trees in CI and clear the open advisories by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/747
* fix(orchestration): canonicalize chat paths in task projection and close out the #692 postmortem by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/744
* fix(mcp): rebuild the server in the background instead of missing its startup deadline by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/750
* chore(deps-dev): bump vitest from 4.1.11 to 5.0.0 in /claude-plugin/mcp-server by @dependabot[bot] in https://github.com/shabaraba/vibing.nvim/pull/749
* feat(adapter): support frontmatter effort across backends by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/751
* feat(diff): render the turn diff inline with mini.diff by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/752
* feat(mcp): manage Neovim-owned background jobs by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/757
* feat(mcp): manage Neovim-owned background jobs by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/756

## New Contributors
* @dependabot[bot] made their first contribution in https://github.com/shabaraba/vibing.nvim/pull/749

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.8.0...v5.9.0

## 5.8.0 (2026-09-05)

## What's Changed
* chore: add SessionStart hook so web sessions can run the test suite by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/671
* feat: add :VibingChatHandoff to continue a long chat from its summary by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/680
* feat(orchestration): let an orchestrator answer a worker's tool approval by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/679
* feat(chat): reuse an existing summary in :VibingChatHandoff by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/684
* fix(agent): disable the CLI's per-process git status block by default by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/683
* fix(mcp-server): keep the self-build inside Claude Code's MCP startup deadline by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/687
* docs: shrink CLAUDE.md and .claude/rules from 100KB to 32KB by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/685
* feat(chat): warn before a send that rewrites an expired prompt cache by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/689
* feat(token-usage): opt-in automatic /compact when context exceeds a threshold by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/686
* feat: flag a prefix rewrite in the `### Tokens` section and name its likely cause by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/688
* feat(mcp): add tail_lines / last_section to nvim_get_buffer by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/707
* Trigger Claude Code Review by review label instead of every push by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/708
* feat(notifier): include the worker's last section tail in the stopped-without-report notice by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/709
* feat(mcp): add nvim_chat_list to enumerate all open chats in one call by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/711
* feat(orchestration): inject a vibing-worker skill into orchestrated_by chats by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/710
* Replace @claude-mention issue trigger with claude:in-progress label by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/714
* fix(auto-resume): write one line to the chat when max_retries is exhausted by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/713
* fix(queue): persist message_queue and never silently drop it (#697) by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/715
* ci: run /code-review with --fix in the PR review Action by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/716
* fix(ci): give Claude Code Review's gh commands a token by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/718
* fix(ci): Claude Code Review's silent no-comment failures by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/719
* docs(skill): add chat-vs-subagent criteria and operator rules to vibing-orchestrate by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/720
* feat(mcp): record task/assignment in frontmatter at nvim_chat_create by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/712
* fix(ci): remove invalid workflows:write permission that broke claude.yml entirely by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/721
* chore(e2e): ignore stray pnpm-lock.yaml in claude-plugin/mcp-server by @claude[bot] in https://github.com/shabaraba/vibing.nvim/pull/722
* feat(concurrency): count in-flight subagents in at_capacity() by @claude[bot] in https://github.com/shabaraba/vibing.nvim/pull/724
* feat(permissions): scope delegated_approval to declared tool patterns by @claude[bot] in https://github.com/shabaraba/vibing.nvim/pull/726
* feat(orchestration): warn when live chat branches touch the same files by @claude[bot] in https://github.com/shabaraba/vibing.nvim/pull/725
* feat(codex): load plugin_dirs plugins into codex without --plugin-dir by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/682


**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.7.0...v5.8.0

## 5.7.0 (2026-09-03)

## What's Changed
* feat: add a linked issue section to the chat summary by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/623
* feat: replace mote with per-request git tree snapshots by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/626
* feat: discover slash commands from the CLI instead of a hardcoded list by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/633
* fix: locate the prompts directory without relying on the checkout being named vibing.nvim by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/634
* feat: link related chat buffers via frontmatter and keep the links in sync on rename by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/629
* feat: notify the sender chat when a chat it messaged finishes responding by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/631
* fix: stop the test suite reading and writing ShaDa by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/635
* fix: complete CLI cancellation without exit callback by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/636
* fix: read chat frontmatter to its closing delimiter instead of a fixed window by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/637
* fix: stage AskUserQuestion choices synchronously so the question renders by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/650
* fix: hold the completion edge through a chat's intermediate turn by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/647
* feat: address chats by file path in MCP tools and system prompts by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/648
* feat: generalize the notification queue into a message queue with queue_if_busy delivery by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/651
* feat: replace the global wake counter with per-pair round-trip counters by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/655
* feat: fire completion notifications only when a chat has truly stopped by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/652
* feat: revise vibing-orchestrate for push-style reporting and the fan-in convention by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/657
* feat: give messages delivered from another chat their own section by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/658
* fix: reject a from_bufnr that names no chat buffer by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/662
* feat: orchestration tree visualization, tree-wide cancel, and a concurrency limit by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/660
* feat: instruct workers to keep push reports brief by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/663
* fix: stop naming gitignored .vibing in the snapshot's git add pathspec by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/664
* test: stop the permission decision spec snapshotting the developer's repository by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/665
* fix: tell the orchestrator when a worker stops on a question or an approval by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/666
* test: cover the notifier wiring the unit spec has to fake by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/668
* feat: report each turn's token cost in the chat by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/669
* docs: split architecture.md into always-loaded invariants and handbook detail by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/670


**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.6.0...v5.7.0

## 5.6.0 (2026-08-27)

## What's Changed
* feat: expose a completion callback for :VibingSummarize by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/616
* feat: self-host the Claude Code plugin via --plugin-dir by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/619
* fix: read a block scalar description in skill and agent completion by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/620
* fix: split multi-line values before writing chat buffer lines by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/621
* fix: schedule a continuation prompt when a limit interrupts a turn mid-flight by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/622


**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.5.1...v5.6.0

## 5.5.1 (2026-08-26)

## What's Changed
* fix: stop gx URL extraction at Japanese punctuation by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/612
* fix: bound and clean the input to :VibingSummarize by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/614


**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.5.0...v5.5.1

## 5.5.0 (2026-08-25)

## What's Changed
* feat: give the chat summary template a per-section emoji by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/607
* feat: use an existing ## summary as the title-generation input by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/608
* perf: move startup-path disk I/O off setup() by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/610
* perf: defer RPC server start and adapter creation off setup() by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/611


**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.4.0...v5.5.0

## 5.4.0 (2026-08-24)

## What's Changed
* fix: exclude release-please CHANGELOG.md from prettier check by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/601
* fix: scope the usage-limit record to the backend that hit it by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/603
* fix: register the markdown treesitter parser for the vibing filetype by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/605
* feat: make :VibingSummarize write a decision log, not a work log by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/604


**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.3.1...v5.4.0

## 5.3.1 (2026-08-19)

## What's Changed
* Rename docs/ to handbook/ to avoid clashing with doc/ by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/596
* refactor: drop plugin/vibing.lua, which setup() already did by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/595
* refactor: move everything shipped to Claude Code under claude-plugin/ by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/598
* fix: give the two MCP tool-call rules one home, and gate the stale one by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/599
* fix: exclude markdown decorations and brackets from gx URL matching by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/600


**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.3.0...v5.3.1

## 5.3.0 (2026-08-15)

## What's Changed

- fix(ci): make the Lua test gate actually fail when specs fail by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/565
- fix(permissions): actually grant vibing-nvim MCP tools in the PreToolUse hook by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/567
- fix: title chats after what the user asked for, not the commands that ran by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/566
- chore: delete bin/types.ts, which nothing imports by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/569
- ci: verify doc/vibing.txt instead of trusting manual review by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/570
- fix(codex): restrict lightweight calls instead of running them unfenced by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/571
- refactor: extract a shared runtime for the four CLI adapters by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/572
- fix(ci): stop losing a mkdir race, which is what flaked view_spec by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/579
- ci: match CONTENTS by section number, and stop skipping what it cannot read by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/580
- refactor: cache copilot's binary lookup like the other builders by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/581
- fix(permissions): always-allow read-only builtin tools by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/578
- fix(codex): block MCP servers for real, and fail closed on a renamed key by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/582
- feat(mcp): add nvim_chat_create so one chat can drive worker chats by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/584
- fix(git): bound working_dir to the git root by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/591
- fix(codex): say when a lightweight call leaves the configured provider by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/592
- fix(copilot,grok): restrict lightweight utility calls by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/585
- feat(copilot): support the in-chat Tool Approval UI by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/583
- test(copilot): reset the binary path cache so the exepath stub is authoritative by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/590
- fix(adapter): re-validate the cached binary path, and guard every spawn by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/594

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.2.0...v5.3.0

## 5.2.0 (2026-08-13)

## What's Changed

- docs: remove obsolete config items from README by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/499
- feat: auto-resume chats when a usage limit resets by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/509
- fix: recognize chat buffers with frontmatter past line 50 by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/511
- docs: sync CLAUDE.md and .claude/rules with the CLI-direct architecture by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/521
- docs: add pending-resume commands to README by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/517
- chore: remove the unimplemented node.dev_mode option by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/519
- fix: wire chat.auto_context and drop two unread setup() options by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/518
- feat: apply .vibing/system-prompt.md to every request by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/520
- fix: stop treating overageStatus as a usage-limit rejection by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/533
- test: stop RPC specs racing on machine-wide shared paths by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/525
- perf: key the chat routing on bufnr so renames don't bust the prompt cache by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/526
- chore: remove agent-wrapper remnants and wire up node tests by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/523
- refactor: unify the frontmatter permission mode key on the singular form by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/524
- fix: make chat.window width/height match their documented spec by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/527
- refactor: simplify ui.tool_markers to a flat tool -> string table by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/528
- feat: validate the agent mode instead of accepting any string by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/529
- feat: ship deny rules for destructive Bash commands by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/530
- docs: rewrite :help vibing against the current implementation by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/531
- test: stop asserting an exact size for a full-screen float by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/534
- feat(copilot): add GitHub Copilot CLI as a selectable backend by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/510
- chore: delete unused prompt files that contradict the live system prompt by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/535
- feat: let /perm narrow any tool that supports an argument, not just Bash by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/544
- fix(codex): stop registering a chat_bufnr Codex can never use by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/540
- fix: empty the tool set for lightweight calls instead of listing tools to deny by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/536
- refactor: shrink the MCP tool surface where it costs the most by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/549
- refactor: read the default allow list from tools.lua instead of restating it by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/538
- fix: resolve an omitted rpc_port from the instance registry for read-only tools by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/539
- refactor: stop the shared layers from knowing which backend is running by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/546
- test: cover what stream() sets up, and make all three adapters agree by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/547
- feat: let the agent point at code instead of describing where it is by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/543
- fix: state the rpc_port policy as reads, so new write tools stop breaking it by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/556
- feat: show review points next to the code instead of only in the chat by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/545
- feat: make subagent output visible in the chat buffer by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/550
- feat: notice when the agent stops honouring this project's contracts by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/553
- fix: stop a stray narration line becoming the chat's filename by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/555
- feat: walk the user through code instead of listing file paths at them by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/551
- feat: add /effort so reasoning depth is a per-chat knob, not just the model by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/548
- feat: keep talking to a subagent after the turn that spawned it by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/552
- feat: let the agent read the debugger instead of guessing from the source by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/554
- fix: make the bundled Claude Code plugin actually start its MCP server by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/557
- fix(mcp): repair the open-then-jump path that "show me the code" and code tours run on by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/562
- feat: jump between User sections in the chat buffer by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/559
- feat: add Grok Build CLI as a fourth backend by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/558
- fix(test): make the E2E specs actually run, and keep them out of test:lua by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/563
- feat(schedule): schedule chat requests during a usage limit by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/560

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.1.0...v5.2.0

## 5.1.0 (2026-08-07)

## What's Changed

- feat: add fable as a selectable Claude model by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/456
- fix: avoid scientific-notation handle_id breaking the approval hook by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/462
- revert: remove /template slash command by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/459
- refactor: split vibing-worktree skill into per-operation skills by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/461
- fix: resolve mote context directory against session cwd by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/465
- fix: scope cmp.setup.buffer() to the target buffer explicitly by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/467
- fix: skip cursor-follow when chat window shows a different buffer by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/464
- fix: prevent duplicate message sends from rapid Enter presses by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/466
- feat: lightweight per-request diff tracking without mote snapshots by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/479
- fix: address review findings on per-request diff tracking by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/481
- fix: bound claude plugin CLI calls in build.sh with a timeout by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/480
- feat: make --setting-sources configurable by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/474
- feat: use --resume --fork-session for summarize/title instead of resending flattened history by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/475
- fix: remove per-turn handle_id from system prompt to preserve prompt cache by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/477
- feat: add lightweight execution profile for utility calls by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/476
- fix: prevent set -e from silently aborting build.sh on a claude plugin timeout by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/482
- docs: reduce auto-loaded rules size via skill extraction by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/478

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v5.0.0...v5.1.0

## 5.0.0 (2026-07-11)

## What's Changed

- fix: skip mote diff when no files were modified to reduce response latency by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/439
- feat: add auto permission mode and complete mode coverage by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/441
- fix: unify AskUserQuestion and permissions_ask flows to prevent repeated questions by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/442
- feat: replace VibingChatWorktree with vibing-worktree skill by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/438
- feat: add vibing-chat-recall and vibing-chat-search skills by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/445
- fix: resolve worktree hook-settings path and buffer identification issues by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/447
- feat: add vibing.nvim-dedicated ask_user_question MCP tool by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/446
- Let nvim_ask_user_question own its cancel+render behavior directly by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/448
- fix: pass handle_id and rpc_port as MCP tool arguments instead of env vars by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/449
- feat: respect user-invocable: false in skill slash-command completion by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/443
- chore: update claude-code-action to v1.0.171 by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/451
- feat: dedupe legacy vibing-nvim mcpServers entry and refresh plugin cache on build by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/450
- fix: pre-approve plugin-scoped vibing-nvim MCP tool names in --allowedTools by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/452
- fix: edit unsaved chat buffer directly in vibing-worktree skill by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/453
- chore: update all dependencies to latest versions by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/454
- fix: track every rendered chat buffer, not just the most recent one by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/455

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v4.5.1...v5.0.0

## 4.5.1 (2026-07-08)

## What's Changed

- fix: daily summary file save issues on Ubuntu by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/400

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v4.5.0...v4.5.1

## 4.5.0 (2026-07-08)

## What's Changed

- fix: prevent mote diff pollution between concurrent sessions by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/435
- Remove inline code action feature by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/434

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v4.4.0...v4.5.0

## 4.4.0 (2026-07-04)

## What's Changed

- fix: fix plugin skill completion truncated at 65536 bytes by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/429
- fix: fix plugin skill completion truncated at 65536 bytes by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/431
- fix: allow Task management and subagent messaging tools internally by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/432
- feat: package MCP server as a Claude Code plugin with skills and agents by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/433

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v4.3.0...v4.4.0

## 4.3.0 (2026-06-30)

## What's Changed

- fix: introduce ALWAYS_ALLOWED_TOOLS and fix local plugin loading by projectPath by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/426
- feat: respect language config in VibingSetFileTitle title generation by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/428

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v4.2.0...v4.3.0

## 4.2.0 (2026-06-26)

## What's Changed

- fix: load local-scope plugins and fix skill completion for plugin commands by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/422
- fix: add StructuredOutput tool support and limit modified files display by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/424
- feat: add VibingCleanMote command and fix mote patch path resolution by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/425

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v4.1.0...v4.2.0

## 4.1.0 (2026-06-25)

## What's Changed

- feat: apply frontmatter permissions to codex adapter via PreToolUse hook by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/419
- perf: async preload skill completion to eliminate first-slash delay by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/420

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v4.0.0...v4.1.0

## 4.0.0 (2026-05-13)

## What's Changed

- fix: resolve plugin skill completion not appearing in chat buffer by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/415
- refactor: nest mote config under diff section by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/404
- chore: remove unnecessary files and directories from repository by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/418
- feat: add codex-cli adapter with per-chat agent selection by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/417

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v3.0.4...v4.0.0

## 3.0.4 (2026-04-17)

## What's Changed

- fix: remove extra blank lines before assistant response by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/413

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v3.0.3...v3.0.4

## 3.0.3 (2026-04-02)

## What's Changed

- fix: remove hardcoded READ_ONLY_TOOLS in plan mode to respect permissions_allow by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/411

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v3.0.2...v3.0.3

## 3.0.2 (2026-03-28)

## What's Changed

- docs: update README, CLAUDE.md, and rules to reflect current codebase by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/409

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v3.0.1...v3.0.2

## 3.0.1 (2026-03-27)

## What's Changed

- fix: dynamically scan frontmatter in is_vibing_chat_file by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/407

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v3.0.0...v3.0.1

## 3.0.0 (2026-03-25)

## What's Changed

- feat!: migrate from Agent SDK wrapper to Claude CLI by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/405

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v2.0.0...v3.0.0

## 2.0.0 (2026-03-17)

## What's Changed

- refactor: remove invalid mode field, update permissions to support all 5 permissionMode values by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/401

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.31.5...v2.0.0

## 1.31.5 (2026-02-19)

## What's Changed

- fix: handle permission denied in daily summary search and detect fdfind on Ubuntu by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/398

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.31.4...v1.31.5

## 1.31.4 (2026-02-08)

## What's Changed

- fix: apply chat buffer settings after file load in fork flow by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/395

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.31.3...v1.31.4

## 1.31.3 (2026-02-08)

## What's Changed

- fix: support mote v0.2.4 and fix .md chat buffer keymaps by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/392
- fix: increase frontmatter line limit from 20 to 50 by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/394

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.31.2...v1.31.3

## 1.31.2 (2026-02-08)

## What's Changed

- fix: improve chat buffer wrap settings management by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/390

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.31.1...v1.31.2

## 1.31.1 (2026-02-07)

## What's Changed

- fix: improve daily summary search_dirs and mtime handling by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/388

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.31.0...v1.31.1

## 1.31.0 (2026-02-07)

## What's Changed

- feat: migrate chat buffer extension from .vibing to .md by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/386

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.30.2...v1.31.0

## 1.30.2 (2026-02-06)

## What's Changed

- fix: enable buflisted for chat buffer to support Copilot attachment by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/383
- fix: improve title generation robustness and sanitization by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/384

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.30.1...v1.30.2

## 1.30.1 (2026-02-05)

## What's Changed

- fix: merge user's cmp sources instead of overwriting by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/380
- fix: use force overwrite for file save to prevent E13 error by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/382

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.30.0...v1.30.1

## 1.30.0 (2026-02-04)

## What's Changed

- feat: add YAML frontmatter completion support by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/377
- fix: use JSON output format for daily summary by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/379

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.29.1...v1.30.0

## 1.29.1 (2026-02-02)

## What's Changed

- fix: exclude .worktrees/ from mote ignore only in main context by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/375

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.29.0...v1.29.1

## 1.29.0 (2026-01-31)

## What's Changed

- feat: add chat file deletion with comprehensive mote cleanup by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/373

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.28.0...v1.29.0

## 1.28.0 (2026-01-30)

## What's Changed

- feat: auto-update daily summary links when renaming chat files by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/366
- feat: add chat fork functionality and enhance chat management by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/368
- fix: use relative paths for mote snap restore in patch viewer by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/372
- feat: add self-testing infrastructure with E2E test framework by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/371

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.27.0...v1.28.0

## 1.27.0 (2026-01-28)

## What's Changed

- feat: add Skill tool to default permissions allow list by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/360
- chore: migrate to mote v0.2.0 with context-dir and worktree isolation by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/359
- fix: cancel Agent SDK process immediately on approval_required event by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/362
- feat: upgrade to mote v0.2.1 with standalone mode support by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/363

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.26.0...v1.27.0

## 1.26.0 (2026-01-27)

## What's Changed

- fix: add search_dirs config for VibingDailySummaryAll by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/355
- fix: prevent Agent SDK from bypassing permissions_ask checks by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/357
- feat: add file_finder and section_parser adapters for DailySummary optimization by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/358

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.25.0...v1.26.0

## 1.25.0 (2026-01-25)

## What's Changed

- feat: add daily summary generation commands by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/349
- feat: add configurable tool markers with Task-specific defaults by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/348
- feat: add :VibingSummarize command to insert summary into chat buffer by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/346
- fix: isolate mote snapshots per worktree to prevent cross-worktree diff pollution by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/347
- docs: add daily_summary and tool_markers configuration examples by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/352
- feat: add pattern matching support for tool_markers configuration by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/353
- feat: improve daily summary with project grouping and external prompts by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/354

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.24.1...v1.25.0

## 1.24.1 (2026-01-23)

## What's Changed

- fix: improve tool result display and permissions_ask priority by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/340

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.24.0...v1.24.1

## 1.24.0 (2026-01-23)

## What's Changed

- feat: externalize system prompts to MD files with Agent SDK preset by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/336
- fix: correct commit message to prevent unwanted major version bump by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/338

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.23.0...v1.24.0

## 1.23.0 (2026-01-22)

## What's Changed

- feat: add completion engine for slash commands, file paths, and agents by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/334

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.22.0...v1.23.0

## 1.22.0 (2026-01-21)

## What's Changed

- refactor: migrate from git-based patch to mote-only diff system by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/330
- feat: display subagent type in Task tool output by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/332

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.21.1...v1.22.0

## 1.21.1 (2026-01-20)

## What's Changed

- refactor: simplify session validation by delegating to SDK by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/327

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.21.0...v1.21.1

## 1.21.0 (2026-01-20)

## What's Changed

- docs: replace claude.md and e2e-tests by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/319
- feat: Add mote integration for fine-grained snapshot diffing by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/323
- feat: load installed plugins dynamically via SDK plugins option by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/324
- fix: remove self-development assumption and simplify system prompt by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/321
- refactor: improve code clarity and maintainability across core modules by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/325
- fix: allow slash in branch names for feature/xxx pattern by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/326

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.20.0...v1.21.0

## 1.20.0 (2026-01-17)

## What's Changed

- chore(main): release 1.19.0 by @github-actions[bot] in https://github.com/shabaraba/vibing.nvim/pull/302
- feat: Prioritize vibing.nvim commands in Claude Agent SDK by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/307
- feat: implement programmatic message sending to chat buffers (#304) by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/309
- feat: implement Squad Naming System Phase 1 for multi-agent coordination by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/310
- revert: Squad Naming System Phase 1 by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/315

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.19.0...v1.20.0

## 1.19.0 (2026-01-14)

## What's Changed

- feat: add configurable Node.js executable support by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/289
- docs: enhance README with architecture comparison and FAQ by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/282
- docs: add race condition analysis for patch storage issue by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/283
- docs: add self-development loop ADR and design spec by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/290
- feat: add top/bottom/back position options for VibingChat by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/294
- feat: add session validation and recovery for worktree chat sessions by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/296
- refactor: comprehensive codebase modularization and cleanup by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/295
- fix: Support simultaneous main/worktree sessions + staging warnings by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/299
- feat: add interactive tool approval UI with session-level permissions by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/288
- fix: Display question text with choices in AskUserQuestion by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/301

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.18.0...v1.19.0

## 1.18.0 (2026-01-11)

## What's Changed

- feat: add VibingCopyUnsentUserHeader command by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/284
- refactor: modularize agent-wrapper.mjs for better maintainability by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/281
- fix: enhance AskUserQuestion with ol/ul support and proactive usage by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/287

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.17.2...v1.18.0

## 1.17.2 (2026-01-09)

## What's Changed

- fix: save file content before Edit/Write to preserve diff after commit by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/279

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.17.1...v1.17.2

## 1.17.1 (2026-01-08)

## What's Changed

- fix: capture nvim_execute output and prevent blocking by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/276
- fix: improve VibingContext with clipboard copy and path normalization by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/275

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.17.0...v1.17.1

## 1.17.0 (2026-01-07)

## What's Changed

- refactor: comprehensive project-wide refactoring and security enhancements by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/272
- feat: remove time from VibingSetFileTitle filename format by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/274

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.16.0...v1.17.0

## 1.16.0 (2026-01-07)

## What's Changed

### Features

- feat: Add position argument to VibingChat command by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/264
- feat: Add line number gradient animation during AI response by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/267
- feat: Add tool result display configuration by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/271
- feat: simplify AskUserQuestion implementation by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/270

### Refactoring (Week 1-2)

- refactor: split chat/buffer.lua into focused modules by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/272
  - Split `presentation/chat/buffer.lua` (1086 lines) into main file (375 lines) + 8 modules (824 lines total)
  - Created dedicated modules: window_manager, file_manager, preview_data, frontmatter_handler, renderer, streaming_handler, conversation_extractor, keymap_handler
  - Each module follows single responsibility principle and is under 201 lines
  - Improves maintainability and testability per issue #269

- refactor: split inline/use_case.lua into focused modules by @shabaraba
  - Split `application/inline/use_case.lua` (472 lines) into main file (129 lines) + 5 modules (425 lines total)
  - Created dedicated modules: action_config, unsaved_buffer, task_queue, execution, prompt_builder
  - All modules under 201 lines, following single responsibility principle
  - Maintains full backward compatibility with exported functions and action configurations

- refactor: split adapter/agent_sdk.lua into focused modules by @shabaraba
  - Split `infrastructure/adapter/agent_sdk.lua` (405 lines) into main file (195 lines, 52% reduction) + 4 modules (461 lines total)
  - Created specialized modules:
    - command_builder.lua (227 lines): Command-line argument construction with all configuration flags
    - event_processor.lua (83 lines): JSON Lines event handling (session, chunk, tool_use, insert_choices, error)
    - stream_handler.lua (76 lines): stdout/stderr buffering and line-by-line processing
    - session_manager.lua (75 lines): Session ID storage, retrieval, and cleanup
  - Each module follows single responsibility principle and is under 227 lines
  - Improves code organization and maintainability

### Security Enhancements (Week 3)

- feat: add path traversal attack prevention by @shabaraba
  - Implemented `domain/security/path_sanitizer.lua` (138 lines) with functions:
    - `normalize()`: Path normalization with tilde expansion and symlink resolution
    - `check_traversal_patterns()`: Detection of `../` and other traversal patterns
    - `validate_within_roots()`: Ensure paths stay within allowed directories
    - `sanitize()`: Complete sanitization pipeline
  - Integrated into `domain/permissions/evaluator.lua` for enhanced path validation
  - Integrated into `core/utils/git.lua` to protect Git operations from malicious paths

- feat: add command injection attack prevention by @shabaraba
  - Implemented `domain/security/command_validator.lua` (195 lines) with functions:
    - `contains_metacharacters()`: Detects shell metacharacters (`;`, `&`, `|`, `$`, `` ` ``, etc.)
    - `matches_dangerous_pattern()`: Detects dangerous commands (`rm -rf`, `sudo`, `dd`, `eval`, etc.)
    - `validate_command()` and `validate_arguments()`: Command and argument validation
    - `is_allowed_command()`: Whitelist-based command filtering
    - `escape_for_shell()`: Safe shell string escaping
  - Integrated into `core/utils/git.lua` to validate all Git commands before execution

- test: comprehensive security test suite by @shabaraba
  - Created `tests/security_spec.lua` (280 lines) with 38 test cases
  - PathSanitizer tests: normalization, traversal detection, root validation, sanitization
  - CommandValidator tests: metacharacter detection, dangerous patterns, validation, whitelisting, escaping
  - All 38 tests passing with full coverage of security modules

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.15.1...v1.16.0

## 1.15.1 (2026-01-06)

## What's Changed

- fix: apply wrap settings only to vibing buffers by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/260

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.15.0...v1.15.1

## 1.15.0 (2026-01-06)

## What's Changed

- fix: custom command execution error due to missing use_case.send by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/251
- feat: add multi-instance Neovim support for MCP integration by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/255

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.14.2...v1.15.0

## 1.14.2 (2026-01-04)

## What's Changed

- fix: prevent wrap settings from leaking to non-vibing buffers by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/252
- docs: add ADR 003 - Agent SDK vs CLI Architecture Decision by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/254

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.14.1...v1.14.2

## 1.14.1 (2025-12-30)

## What's Changed

- fix: handle table language config in build_command by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/248

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.14.0...v1.14.1

## 1.14.0 (2025-12-30)

## What's Changed

- feat: truncate long descriptions in command picker by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/246

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.13.2...v1.14.0

## 1.13.2 (2025-12-30)

## What's Changed

- fix: resolve undefined function error in command_picker by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/244

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.13.1...v1.13.2

## 1.13.1 (2025-12-30)

## What's Changed

- refactor: complete Clean Architecture migration by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/242

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.13.0...v1.13.1

## 1.13.0 (2025-12-29)

## What's Changed

- feat: Add concurrent execution support with handle/session maps and inline queue by @shabaraba in <https://github.com/shabaraba/vibing.nvim/pull/239>
- fix: Display plugin slash commands with plugin name in VibingSlashCommands by @shabaraba in <https://github.com/shabaraba/vibing.nvim/pull/241>

**Full Changelog**: <https://github.com/shabaraba/vibing.nvim/compare/v1.12.1...v1.13.0>

## 1.12.1 (2025-12-29)

## What's Changed

- fix: resolve issue#214 and improve header spacing by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/235

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.12.0...v1.12.1

## 1.12.0 (2025-12-29)

## What's Changed

- feat: Add timestamps to chat message headers by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/231

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.11.0...v1.12.0

## 1.11.0 (2025-12-27)

## What's Changed

- feat: add :VibingSetFileTitle command for AI-powered chat file renaming by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/228

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.10.0...v1.11.0

## 1.10.0 (2025-12-26)

## What's Changed

- feat: move cursor to end after send to enable auto-scroll mode by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/219
- feat: add permissions_ask for manual tool approval workflow (Issue #174) by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/223

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.9.1...v1.10.0

## 1.9.1 (2025-12-25)

## What's Changed

- chore: update changelog by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/217

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.9.0...v1.9.1

## 1.9.0 (2025-12-25)

## What's Changed

- feat: VibingChat always creates new chat, VibingToggleChat preserves conversation by @shabaraba in https://github.com/shabaraba/vibing.nvim/pull/215

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.8.0...v1.9.0

## 1.8.0 (2025-12-25)

## What's Changed

- feat: implement smart auto-scroll in chat (scroll only when cursor is at bottom) by @claude[bot] in https://github.com/shabaraba/vibing.nvim/pull/208

**Full Changelog**: https://github.com/shabaraba/vibing.nvim/compare/v1.7.0...v1.8.0

## [1.7.0](https://github.com/shabaraba/vibing.nvim/compare/v1.6.1...v1.7.0) (2025-12-25)

### Features

- add line wrap configuration for vibing buffers ([#204](https://github.com/shabaraba/vibing.nvim/issues/204)) ([4e6d160](https://github.com/shabaraba/vibing.nvim/commit/4e6d160787614601a7c92225eedc4a7cb0883c6c))

## [1.6.1](https://github.com/shabaraba/vibing.nvim/compare/v1.6.0...v1.6.1) (2025-12-25)

### Bug Fixes

- format CHANGELOG.md to comply with Prettier rules ([#199](https://github.com/shabaraba/vibing.nvim/issues/199)) ([c67a007](https://github.com/shabaraba/vibing.nvim/commit/c67a007eb153f5bb86f2b034773556a911dec91b))

## [1.6.0](https://github.com/shabaraba/vibing.nvim/compare/v1.5.0...v1.6.0) (2025-12-25)

### Features

- Add direct window buffer operations (win_set_buf, win_open_file) ([#188](https://github.com/shabaraba/vibing.nvim/issues/188)) ([bb770c1](https://github.com/shabaraba/vibing.nvim/commit/bb770c1e2409c52cbc700b372257447de06bdfa0))
- Add window/pane information and manipulation MCP tools ([#186](https://github.com/shabaraba/vibing.nvim/issues/186)) ([51ad1ad](https://github.com/shabaraba/vibing.nvim/commit/51ad1add7b87fbc1e8c200251470fa2ced9afb03))

### Bug Fixes

- support diff display for unsaved new buffers in preview UI ([#194](https://github.com/shabaraba/vibing.nvim/issues/194)) ([f5a3eb1](https://github.com/shabaraba/vibing.nvim/commit/f5a3eb1c7c2d92bb8f86b572184805777d61d78f))

### Documentation

- add missing English docstrings to adapter and UI modules ([#192](https://github.com/shabaraba/vibing.nvim/issues/192)) ([223edd5](https://github.com/shabaraba/vibing.nvim/commit/223edd5fd99a970e02a6c7616c5f0d8ac1c6b5bf))

### Miscellaneous

- cleanup root directory structure ([#196](https://github.com/shabaraba/vibing.nvim/issues/196)) ([5604769](https://github.com/shabaraba/vibing.nvim/commit/560476970f81e16afd94ee6fcfe2a327481f015c))
- fix CHANGELOG.md formatting ([#183](https://github.com/shabaraba/vibing.nvim/issues/183)) ([81465ea](https://github.com/shabaraba/vibing.nvim/commit/81465ea1075f798bf8b0bd7420b903cfb4166594))

## [1.5.0](https://github.com/shabaraba/vibing.nvim/compare/v1.4.0...v1.5.0) (2025-12-24)

### Features

- support visual selection for VibingContext command ([#181](https://github.com/shabaraba/vibing.nvim/issues/181)) ([2b01a41](https://github.com/shabaraba/vibing.nvim/commit/2b01a41343bef5a0b17db4293d6754847214098f))

## [1.4.0](https://github.com/shabaraba/vibing.nvim/compare/v1.3.0...v1.4.0) (2025-12-24)

### Features

- add inline preview UI with diff viewer for inline actions ([#177](https://github.com/shabaraba/vibing.nvim/issues/177)) ([6f75db4](https://github.com/shabaraba/vibing.nvim/commit/6f75db4aa601a1656c23f8c3b1c0c16c3f88ca9c))
- add status notifications with floating window ([#172](https://github.com/shabaraba/vibing.nvim/issues/172)) ([b45fb54](https://github.com/shabaraba/vibing.nvim/commit/b45fb543f7ba9244679018b7b376ed3317799bb2))
- enable user MCP servers, slash commands, skills, and subagents in vibing.nvim ([#171](https://github.com/shabaraba/vibing.nvim/issues/171)) ([44deb67](https://github.com/shabaraba/vibing.nvim/commit/44deb6783db32eed217b3f77a3d0c23b11504c5b))

### Bug Fixes

- prioritize frontmatter permissions over config defaults ([#169](https://github.com/shabaraba/vibing.nvim/issues/169)) ([f7cbfd5](https://github.com/shabaraba/vibing.nvim/commit/f7cbfd505285a89bb9acd5bcb3d268ee81e99f13))

### Code Refactoring

- remove redundant and deprecated commands ([#175](https://github.com/shabaraba/vibing.nvim/issues/175)) ([ba629e2](https://github.com/shabaraba/vibing.nvim/commit/ba629e2b9652cdc76d2eb417393faabf2b08eb1c))

## [1.3.0](https://github.com/shabaraba/vibing.nvim/compare/v1.2.1...v1.3.0) (2025-12-23)

### Features

- add default language configuration for AI responses ([#142](https://github.com/shabaraba/vibing.nvim/issues/142)) ([8c3e4c2](https://github.com/shabaraba/vibing.nvim/commit/8c3e4c277dd57639d612d4354ccd631819f6cef0))
- add filetype detection for .vibing extension ([#141](https://github.com/shabaraba/vibing.nvim/issues/141)) ([3a65290](https://github.com/shabaraba/vibing.nvim/commit/3a6529035f1bac9f7c863f535010e70308d5e868))
- add granular permissions control with rules-based configuration ([#146](https://github.com/shabaraba/vibing.nvim/issues/146)) ([e5d1cb3](https://github.com/shabaraba/vibing.nvim/commit/e5d1cb3b51d699fe1cf71205248bfe705233dcb0))
- add granular permissions control with rules-based configuration ([#156](https://github.com/shabaraba/vibing.nvim/issues/156)) ([7f3f804](https://github.com/shabaraba/vibing.nvim/commit/7f3f804ac857ea68952025bf14faa3730b25f8be))
- add Neovim Agent Tools via MCP integration ([#166](https://github.com/shabaraba/vibing.nvim/issues/166)) ([cdae130](https://github.com/shabaraba/vibing.nvim/commit/cdae130a60ec66210b8d8133a4a102481667ba8c))
- add slash command completion for vibing files ([#144](https://github.com/shabaraba/vibing.nvim/issues/144)) ([b2105ed](https://github.com/shabaraba/vibing.nvim/commit/b2105ed207caf1d1531ac80f412a0147d57552c0))
- add slash command completion with custom command support ([051bd9e](https://github.com/shabaraba/vibing.nvim/commit/051bd9ee1ada8b76ecb7664ac951e1183ea12ee3))
- add slash command completion with custom command support ([91e782b](https://github.com/shabaraba/vibing.nvim/commit/91e782b010316cfb84d84aa565916b308338b563))
- change default chat window mode to current buffer ([#161](https://github.com/shabaraba/vibing.nvim/issues/161)) ([8203fee](https://github.com/shabaraba/vibing.nvim/commit/8203fee6b27f2a01e1cc87b90ff747634afc905e))
- display edited files with diff viewer in chat ([#143](https://github.com/shabaraba/vibing.nvim/issues/143)) ([ba663bd](https://github.com/shabaraba/vibing.nvim/commit/ba663bdc3298e932a0d6bdfdd987f41dca70dc3c))
- enhance inline actions with optional arguments and progress display ([#132](https://github.com/shabaraba/vibing.nvim/issues/132)) ([0139c0f](https://github.com/shabaraba/vibing.nvim/commit/0139c0f3453feebce4fc5b65b35c8a0646fa1957))
- migrate to V2 Agent SDK API for proper session resumption ([11ab2c6](https://github.com/shabaraba/vibing.nvim/commit/11ab2c6810ee0f6d29c66f6371e37852257a23ae))
- prompt for arguments when custom command requires them ([#134](https://github.com/shabaraba/vibing.nvim/issues/134)) ([ccaf0de](https://github.com/shabaraba/vibing.nvim/commit/ccaf0de7a823ab705ba5c0bb598b371eb6a62728))
- support $ARGUMENTS and {{ARGUMENTS}} placeholders ([c186f59](https://github.com/shabaraba/vibing.nvim/commit/c186f59911b5f459efd89ea6eef90cb43e2a7a22))
- unify permission builder with improved architecture ([#162](https://github.com/shabaraba/vibing.nvim/issues/162)) ([b4cec79](https://github.com/shabaraba/vibing.nvim/commit/b4cec7972e182ce6e7415a4c065897637fcc9794))
- use .vibing extension and vibing filetype to prevent plugin conflicts ([9026d81](https://github.com/shabaraba/vibing.nvim/commit/9026d81b0a1d402ccf6ee8cd37c0f4e5a63c6a7d))

### Bug Fixes

- add context gathering to GitHub workflow ([#157](https://github.com/shabaraba/vibing.nvim/issues/157)) ([8877ec9](https://github.com/shabaraba/vibing.nvim/commit/8877ec9508645a3ada98b98bb0753022b33b541c))
- add file operation tools for implementation tasks ([cdeb784](https://github.com/shabaraba/vibing.nvim/commit/cdeb784dd2b094e77d41b07ad200175415d529a3))
- address PR review comments ([c7577af](https://github.com/shabaraba/vibing.nvim/commit/c7577af4c714615c45cba4144220b1f726e42999))
- clear adapter session_id for new chats to prevent session sharing ([8d89445](https://github.com/shabaraba/vibing.nvim/commit/8d89445f81d7192f02d25db07a925abcbcb5f3e0))
- consolidate and streamline user commands (18 → 9 commands) ([#163](https://github.com/shabaraba/vibing.nvim/issues/163)) ([#165](https://github.com/shabaraba/vibing.nvim/issues/165)) ([b43e34a](https://github.com/shabaraba/vibing.nvim/commit/b43e34a182492e62927d85dd61b02071ac5b1b98))
- execute custom commands and remove omnifunc to avoid LSP conflicts ([2ae4456](https://github.com/shabaraba/vibing.nvim/commit/2ae445659d80f05be6a1abc2a6865fdb187b6464))
- update inline_spec test for new feat prompt ([720e35a](https://github.com/shabaraba/vibing.nvim/commit/720e35aa31aa2deb26ad9b6e1f65b9d52713b923))
- update test to use attached_buffers instead of chat_buffer ([ce79431](https://github.com/shabaraba/vibing.nvim/commit/ce794319aea605b8331dd5e31c427b8075b25fd1))
- update tests and format for new commands ([7d9b6eb](https://github.com/shabaraba/vibing.nvim/commit/7d9b6eb43bc0c4a628afaa9e1c8843ed34f8cec9))
- use claude_args instead of invalid allowed_tools param ([#138](https://github.com/shabaraba/vibing.nvim/issues/138)) ([5a6adf6](https://github.com/shabaraba/vibing.nvim/commit/5a6adf60e631f730b393dafe4d3672ca1d875c16))
- use frontmatter values and add permission control ([#130](https://github.com/shabaraba/vibing.nvim/issues/130)) ([cbfecf0](https://github.com/shabaraba/vibing.nvim/commit/cbfecf03928bd148a7953386b207ba6846b32c9f))

### Documentation

- update README and CLAUDE.md with latest features ([#164](https://github.com/shabaraba/vibing.nvim/issues/164)) ([d66e3bc](https://github.com/shabaraba/vibing.nvim/commit/d66e3bc95fe0ecb974d7bab4487157dfe26a9bfc))

### Miscellaneous

- cleanup gitignore and fix PR [#117](https://github.com/shabaraba/vibing.nvim/issues/117) review comments ([#121](https://github.com/shabaraba/vibing.nvim/issues/121)) ([a84f906](https://github.com/shabaraba/vibing.nvim/commit/a84f9068c394f4c589977b5cc3445b02d5c6a869))
- enable full output in Claude Code GitHub Action ([#139](https://github.com/shabaraba/vibing.nvim/issues/139)) ([f944e2c](https://github.com/shabaraba/vibing.nvim/commit/f944e2c127c54e48a2f5dad980b1464f129ee498))

## [1.2.1](https://github.com/shabaraba/vibing.nvim/compare/v1.2.0...v1.2.1) (2025-12-18)

### Bug Fixes

- address PR [#117](https://github.com/shabaraba/vibing.nvim/issues/117) review comments ([#119](https://github.com/shabaraba/vibing.nvim/issues/119)) ([482da11](https://github.com/shabaraba/vibing.nvim/commit/482da11f90e1cd6d5a42e1f9d06aba4e286f3487))
- complete notify API migration in chat handlers ([#120](https://github.com/shabaraba/vibing.nvim/issues/120)) ([4ea29e5](https://github.com/shabaraba/vibing.nvim/commit/4ea29e56946e44a989e14bd98a783c9ed5097e42))

### Performance Improvements

- optimize buffer operations and file I/O ([#117](https://github.com/shabaraba/vibing.nvim/issues/117)) ([4138185](https://github.com/shabaraba/vibing.nvim/commit/41381859b152c58f9d48fd927f146f94b77e41d8))

### Tests

- add comprehensive test coverage for action commands ([#94](https://github.com/shabaraba/vibing.nvim/issues/94)) ([59c5b3c](https://github.com/shabaraba/vibing.nvim/commit/59c5b3cb1a3a421f19369d816a13f5f00672f83b))
- add comprehensive test coverage for chat command handlers ([#86](https://github.com/shabaraba/vibing.nvim/issues/86)) ([15a8ff1](https://github.com/shabaraba/vibing.nvim/commit/15a8ff11e255f78c83ca49f41a7f1bce21e779c1))
- add comprehensive test coverage for chat command parser ([#88](https://github.com/shabaraba/vibing.nvim/issues/88)) ([3cdd8f8](https://github.com/shabaraba/vibing.nvim/commit/3cdd8f811a82cc156bec8ab306ab9f512b4faf8d))
- add comprehensive test coverage for chat initialization ([#92](https://github.com/shabaraba/vibing.nvim/issues/92)) ([e182032](https://github.com/shabaraba/vibing.nvim/commit/e182032e07129977f8f94c6fc5ae1cbb1eea5cb4))
- add comprehensive test coverage for Claude API adapters ([#84](https://github.com/shabaraba/vibing.nvim/issues/84)) ([387fd37](https://github.com/shabaraba/vibing.nvim/commit/387fd371711b5ae25736c7c299ee832bdb82e8bc))
- add comprehensive test coverage for context management module ([#82](https://github.com/shabaraba/vibing.nvim/issues/82)) ([4329b1d](https://github.com/shabaraba/vibing.nvim/commit/4329b1dee97622230a9a11d1732984963616cab8))
- add comprehensive test coverage for context migrator ([#90](https://github.com/shabaraba/vibing.nvim/issues/90)) ([1e0ea3c](https://github.com/shabaraba/vibing.nvim/commit/1e0ea3c7fe634e0895fae2cf8f9d9ae9bc8d6e02))
- add comprehensive test coverage for init module (plugin entry point) ([#100](https://github.com/shabaraba/vibing.nvim/issues/100)) ([6e471d0](https://github.com/shabaraba/vibing.nvim/commit/6e471d0c7d0223c1ce3d8027fa2bd6ad11bcdc08))
- add comprehensive test coverage for inline actions module ([#80](https://github.com/shabaraba/vibing.nvim/issues/80)) ([01a1066](https://github.com/shabaraba/vibing.nvim/commit/01a10666e5ce93d3401e94f84da905aeb22583bf)), closes [#78](https://github.com/shabaraba/vibing.nvim/issues/78)
- add comprehensive test coverage for oil.nvim integration ([#96](https://github.com/shabaraba/vibing.nvim/issues/96)) ([d665acc](https://github.com/shabaraba/vibing.nvim/commit/d665acc4bf5dd0032b38b58ae1c459f8f44764be))
- add comprehensive test coverage for remote control module ([#98](https://github.com/shabaraba/vibing.nvim/issues/98)) ([96b816c](https://github.com/shabaraba/vibing.nvim/commit/96b816cc3ce99f2d56ea1c0ad258a415e43d4054))

### Code Refactoring

- enhance type annotations in agent_sdk adapter (partial [#101](https://github.com/shabaraba/vibing.nvim/issues/101)) ([#107](https://github.com/shabaraba/vibing.nvim/issues/107)) ([b3c5370](https://github.com/shabaraba/vibing.nvim/commit/b3c53708a26f4da1d75ff3b09454783d8b4b7fd0))
- enhance type annotations in UI modules (partial [#101](https://github.com/shabaraba/vibing.nvim/issues/101)) ([#106](https://github.com/shabaraba/vibing.nvim/issues/106)) ([d3b1bed](https://github.com/shabaraba/vibing.nvim/commit/d3b1bede3087627370cbb5ecf3c218f9cf78e142))
- enhance type annotations in utils and context modules (partial [#101](https://github.com/shabaraba/vibing.nvim/issues/101)) ([#105](https://github.com/shabaraba/vibing.nvim/issues/105)) ([70b1643](https://github.com/shabaraba/vibing.nvim/commit/70b164346c4d0611327e0c9486a6dd5156b3ff56))
- standardize error handling and messaging across all modules ([#115](https://github.com/shabaraba/vibing.nvim/issues/115)) ([cdbd18b](https://github.com/shabaraba/vibing.nvim/commit/cdbd18b78fecc0b4461d42335d08bcfd987e57c6))

### Documentation

- enhance type annotations in actions modules ([#108](https://github.com/shabaraba/vibing.nvim/issues/108)) ([127fb58](https://github.com/shabaraba/vibing.nvim/commit/127fb58d81fe84e904bad584e8118ad990f4e8d7))
- enhance type annotations in adapters/base.lua and config.lua ([#111](https://github.com/shabaraba/vibing.nvim/issues/111)) ([522691c](https://github.com/shabaraba/vibing.nvim/commit/522691cef60e92e134a66818ccf3a61e0a10d25a))
- enhance type annotations in chat system modules ([#109](https://github.com/shabaraba/vibing.nvim/issues/109)) ([1a9855a](https://github.com/shabaraba/vibing.nvim/commit/1a9855a7e1aebc4ff9cdd98cb2e285bcc2676fa2))
- enhance type annotations in context modules (collector, formatter, migrator) ([#113](https://github.com/shabaraba/vibing.nvim/issues/113)) ([354ed0a](https://github.com/shabaraba/vibing.nvim/commit/354ed0a39d1c8ea014aa88b4696d7b97dfe9fccb))
- enhance type annotations in init.lua ([#112](https://github.com/shabaraba/vibing.nvim/issues/112)) ([0084855](https://github.com/shabaraba/vibing.nvim/commit/00848556dadebc63b0a847e6d5355d3673371ac5))
- enhance type annotations in remaining adapters (claude, claude_acp) ([#114](https://github.com/shabaraba/vibing.nvim/issues/114)) ([79d50f3](https://github.com/shabaraba/vibing.nvim/commit/79d50f365a89a8dc33ac26a4b8eb8bf4c5647904))
- enhance type annotations in utils/context/integrations/remote modules ([#110](https://github.com/shabaraba/vibing.nvim/issues/110)) ([41374db](https://github.com/shabaraba/vibing.nvim/commit/41374db820bd0804ad5bb77af8cb14f9d666bd8b))
- expand documentation with API reference and tutorials ([#116](https://github.com/shabaraba/vibing.nvim/issues/116)) ([17655e6](https://github.com/shabaraba/vibing.nvim/commit/17655e6ebddda1a4bdb1c4aa5b6593de8e07dd30))

## [1.2.0](https://github.com/shabaraba/vibing.nvim/compare/v1.1.0...v1.2.0) (2025-12-17)

### Features

- add GitHub issue and PR templates ([#55](https://github.com/shabaraba/vibing.nvim/issues/55)) ([4858f1d](https://github.com/shabaraba/vibing.nvim/commit/4858f1ddab3a0948ff0b65400a038e4303de65c8))

### Bug Fixes

- resolve config property inconsistency and add adapter/UI tests ([#73](https://github.com/shabaraba/vibing.nvim/issues/73)) ([998697b](https://github.com/shabaraba/vibing.nvim/commit/998697b392283dde7c0bbbd12ce0be43eeb3d01a)), closes [#71](https://github.com/shabaraba/vibing.nvim/issues/71)
- resolve merge conflict in agent-wrapper.mjs ([#48](https://github.com/shabaraba/vibing.nvim/issues/48)) ([4a55d02](https://github.com/shabaraba/vibing.nvim/commit/4a55d02229aa8accdf34ce25ce895729706d17a4))
- update markdownlint-cli to resolve security vulnerabilities ([#53](https://github.com/shabaraba/vibing.nvim/issues/53)) ([b650762](https://github.com/shabaraba/vibing.nvim/commit/b6507622e12793e039770e74c5d106196e7b7413))

### Tests

- add automated test infrastructure with plenary.nvim ([#66](https://github.com/shabaraba/vibing.nvim/issues/66)) ([c13f29c](https://github.com/shabaraba/vibing.nvim/commit/c13f29c33c2ab0b43eb4e067d211a18271702605))
- add comprehensive tests for chat actions module ([#77](https://github.com/shabaraba/vibing.nvim/issues/77)) ([199b036](https://github.com/shabaraba/vibing.nvim/commit/199b036a386d2c52501ac8b85db9f1679109a070))
- add comprehensive tests for chat_buffer UI component ([#75](https://github.com/shabaraba/vibing.nvim/issues/75)) ([ac6dd78](https://github.com/shabaraba/vibing.nvim/commit/ac6dd78a0a9b8eae293d6e2b173edae9cd81e7f4))
- expand test coverage for core modules ([#68](https://github.com/shabaraba/vibing.nvim/issues/68)) ([f19d040](https://github.com/shabaraba/vibing.nvim/commit/f19d0403867a17ce2b6cd2122b3ecafafeb95eae))

### Documentation

- add comprehensive contributor guidelines ([#42](https://github.com/shabaraba/vibing.nvim/issues/42)) ([f39c33b](https://github.com/shabaraba/vibing.nvim/commit/f39c33bc5f4b654939dec12f469083b7929923e9))
- add comprehensive README.md ([#31](https://github.com/shabaraba/vibing.nvim/issues/31)) ([f2f2d39](https://github.com/shabaraba/vibing.nvim/commit/f2f2d39320dce7ec90ec17e241afbfd5548b8a05))
- add MIT License file ([#34](https://github.com/shabaraba/vibing.nvim/issues/34)) ([41badfd](https://github.com/shabaraba/vibing.nvim/commit/41badfde1d1636a554d4382670cf77946099d678))
- add security policy (SECURITY.md) ([#61](https://github.com/shabaraba/vibing.nvim/issues/61)) ([a6af709](https://github.com/shabaraba/vibing.nvim/commit/a6af709ec1f0f532b7f7d2db8a6386abe930169a))
- add status badges to README ([#57](https://github.com/shabaraba/vibing.nvim/issues/57)) ([e920162](https://github.com/shabaraba/vibing.nvim/commit/e920162646fa481fb66be49b70d952ec72d6dca8))
- add table of contents to README ([#64](https://github.com/shabaraba/vibing.nvim/issues/64)) ([44a3c6a](https://github.com/shabaraba/vibing.nvim/commit/44a3c6a942a275452e1e76e616cfbe7e47fa09f9))
- add Vim help documentation ([#36](https://github.com/shabaraba/vibing.nvim/issues/36)) ([81ed879](https://github.com/shabaraba/vibing.nvim/commit/81ed8795368a094b17a1520e800257532cf35b20))

### Miscellaneous

- add .editorconfig for consistent code style ([#46](https://github.com/shabaraba/vibing.nvim/issues/46)) ([8ac8836](https://github.com/shabaraba/vibing.nvim/commit/8ac883680465efe3a07be45a55699401549ac7bc))
- add development tools and linting configuration ([#49](https://github.com/shabaraba/vibing.nvim/issues/49)) ([fce5a87](https://github.com/shabaraba/vibing.nvim/commit/fce5a872449289533e2fcce3e8af0dd4a365cfc7))
- add metadata to package.json ([#59](https://github.com/shabaraba/vibing.nvim/issues/59)) ([a48215d](https://github.com/shabaraba/vibing.nvim/commit/a48215dca9a4e2aba8e238a408fd1dcfdf88487d))
- add npm scripts for development and testing ([#40](https://github.com/shabaraba/vibing.nvim/issues/40)) ([00b05e0](https://github.com/shabaraba/vibing.nvim/commit/00b05e0d689a7006a9d6b1aa6fbea6a5d0ade512))
- add test commits to CHANGELOG via release-please ([#70](https://github.com/shabaraba/vibing.nvim/issues/70)) ([02b4d07](https://github.com/shabaraba/vibing.nvim/commit/02b4d07e9674dd46005f8b47946857d3304c2272))
- improve .gitignore with comprehensive patterns ([#38](https://github.com/shabaraba/vibing.nvim/issues/38)) ([f07dabc](https://github.com/shabaraba/vibing.nvim/commit/f07dabca86bdac51e09ce41736f172234cfee2fe))

## [1.1.0](https://github.com/shabaraba/vibing.nvim/compare/v1.0.0...v1.1.0) (2025-12-17)

### Features

- add :VibingCustom command for natural language inline instructions ([#21](https://github.com/shabaraba/vibing.nvim/issues/21)) ([cbeba3f](https://github.com/shabaraba/vibing.nvim/commit/cbeba3f28009ffb39c6fb853bc699d62386086d2))
- add configurable chat file save location ([#19](https://github.com/shabaraba/vibing.nvim/issues/19)) ([3bdb7d2](https://github.com/shabaraba/vibing.nvim/commit/3bdb7d246e82a9ee334ab3e7c31e48824fbad510))
- add default allow/deny permissions configuration ([#27](https://github.com/shabaraba/vibing.nvim/issues/27)) ([ed56c22](https://github.com/shabaraba/vibing.nvim/commit/ed56c2251d03bc48566fe65755a8836ec924b3b5))
- add default mode and model configuration for Agent SDK ([#20](https://github.com/shabaraba/vibing.nvim/issues/20)) ([933c9ad](https://github.com/shabaraba/vibing.nvim/commit/933c9add971f067fe3fbab7c5f6e3a8ce434584b))
- add individual commands for inline actions ([#18](https://github.com/shabaraba/vibing.nvim/issues/18)) ([bd3515d](https://github.com/shabaraba/vibing.nvim/commit/bd3515df654a6ae4afc041bf292232128ffa509d))
- add inline action file mention and chat auto-detection ([9c92051](https://github.com/shabaraba/vibing.nvim/commit/9c9205186d3fcc091bc8f3ea4901506a46573c9e))
- add Neovim remote control via --server socket ([#29](https://github.com/shabaraba/vibing.nvim/issues/29)) ([5ebdd43](https://github.com/shabaraba/vibing.nvim/commit/5ebdd4376107501c3ea180e5cc36df8fc7c94909))
- add oil.nvim integration for sending files to chat ([#22](https://github.com/shabaraba/vibing.nvim/issues/22)) ([5a5e6dc](https://github.com/shabaraba/vibing.nvim/commit/5a5e6dcfd2155c4a31b00ed6e5a333232fe4e3d4))
- add release-please automation and branch protection ([#1](https://github.com/shabaraba/vibing.nvim/issues/1)) ([43b2f78](https://github.com/shabaraba/vibing.nvim/commit/43b2f782e83b641c0a5f7c31e59c9e50db464ca3))
- auto-generate chat file names from first message ([#25](https://github.com/shabaraba/vibing.nvim/issues/25)) ([a7a7a92](https://github.com/shabaraba/vibing.nvim/commit/a7a7a92e724c36dd19297ad109fe08acf7379ce5))
- enable slash commands in chat ([#23](https://github.com/shabaraba/vibing.nvim/issues/23)) ([1c00545](https://github.com/shabaraba/vibing.nvim/commit/1c00545e8198c2663935386c79411ca8afb876e5))
- initial vibing.nvim implementation with Agent SDK ([dc5af8d](https://github.com/shabaraba/vibing.nvim/commit/dc5af8d3d7a487c167b7cead275440e1193df2d4))
- move context display to end of chat messages ([#17](https://github.com/shabaraba/vibing.nvim/issues/17)) ([b70a89d](https://github.com/shabaraba/vibing.nvim/commit/b70a89d56c42020e1d0af7d889eef8a405352055))
