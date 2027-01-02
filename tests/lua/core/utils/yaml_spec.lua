-- Tests for vibing.core.utils.yaml (#717)
--
-- The subset this has to get right is exactly what a chat frontmatter contains: scalars, flat
-- lists, and lists whose elements are maps. Everything else is allowed to degrade, and a few
-- tests below pin the degradation so it stays a choice rather than a surprise.

local Yaml = require("vibing.core.utils.yaml")

describe("yaml.decode", function()
  it("reads scalars with their types", function()
    local data = Yaml.decode({
      "vibing.nvim: true",
      "enabled: false",
      "count: 42",
      "model: sonnet",
    })

    assert.equals(true, data["vibing.nvim"])
    assert.equals(false, data.enabled)
    assert.equals(42, data.count)
    assert.equals("sonnet", data.model)
  end)

  it("keeps a timestamp with colons in it as one string", function()
    assert.equals("2024-01-01T12:00:00", Yaml.decode({ "created_at: 2024-01-01T12:00:00" }).created_at)
  end)

  it("leaves ~ alone instead of reading it as null", function()
    -- A chat template writes `session_id: ~` to mean "no session yet", and the readers of that
    -- field expect a string.
    assert.equals("~", Yaml.decode({ "session_id: ~" }).session_id)
  end)

  it("reads a flat block list", function()
    assert.same({ "Read", "Edit" }, Yaml.decode({ "permissions_allow:", "  - Read", "  - Edit" }).permissions_allow)
  end)

  it("reads a valueless key and [] alike as an empty list", function()
    local data = Yaml.decode({ "orchestrated:", "permissions_deny: []" })

    assert.same({}, data.orchestrated)
    assert.same({}, data.permissions_deny)
  end)

  it("reads a list of maps", function()
    local data = Yaml.decode({
      "orchestrated:",
      "  - path: chat/a.md",
      "    task: first",
      "  - path: chat/b.md",
      "    task: second",
    })

    assert.same({
      { path = "chat/a.md", task = "first" },
      { path = "chat/b.md", task = "second" },
    }, data.orchestrated)
  end)

  it("reads a list that mixes scalars and maps", function()
    local data = Yaml.decode({
      "orchestrated:",
      "  - chat/idle.md",
      "  - path: chat/b.md",
      "    task: second",
    })

    assert.same({ "chat/idle.md", { path = "chat/b.md", task = "second" } }, data.orchestrated)
  end)

  it("ends a nested block at the next top-level key", function()
    local data = Yaml.decode({
      "orchestrated:",
      "  - path: chat/a.md",
      "    task: first",
      "model: opus",
      "language: ja",
    })

    assert.same({ { path = "chat/a.md", task = "first" } }, data.orchestrated)
    assert.equals("opus", data.model)
    assert.equals("ja", data.language)
  end)

  it("reads a nested map", function()
    local data = Yaml.decode({ "window:", "  position: right", "  width: 80" })

    assert.same({ position = "right", width = 80 }, data.window)
  end)

  it("unquotes a value that had to be quoted", function()
    local data = Yaml.decode({ 'task: "PR #688 -- merge"', "note: 'it''s fine'" })

    assert.equals("PR #688 -- merge", data.task)
    assert.equals("it's fine", data.note)
  end)

  it("skips blank lines and comments", function()
    local data = Yaml.decode({ "# a note", "", "model: opus", "  ", "language: ja" })

    assert.equals("opus", data.model)
    assert.equals("ja", data.language)
  end)

  it("drops a line it cannot read instead of losing the rest", function()
    -- Frontmatter is hand-editable, so one botched line must not cost the whole block.
    local data = Yaml.decode({ "model: opus", "this line is not yaml", "language: ja" })

    assert.equals("opus", data.model)
    assert.equals("ja", data.language)
  end)

  it("absorbs the trailing CR of a CRLF file", function()
    local data = Yaml.decode("model: opus\r\npermissions_allow:\r\n  - Read\r")

    assert.equals("opus", data.model)
    assert.same({ "Read" }, data.permissions_allow)
  end)

  it("returns an empty table for an empty block", function()
    assert.same({}, Yaml.decode({}))
    assert.same({}, Yaml.decode(""))
  end)
end)

describe("yaml.encode", function()
  it("orders keys by the given order, then alphabetically", function()
    local lines = Yaml.encode({ language = "ja", session_id = "abc", zebra = 1, alpha = 2 }, { "session_id", "language" })

    assert.same({ "session_id: abc", "language: ja", "alpha: 2", "zebra: 1" }, lines)
  end)

  it("orders a named field's keys by that field's own order", function()
    local lines = Yaml.encode({
      handoff_state = { hash = "abc", constraints = "c", purpose = "p", count = 1 },
      session_id = "s",
    }, { "session_id" }, { handoff_state = { "purpose", "constraints", "count", "hash" } })

    assert.same({
      "session_id: s",
      "handoff_state:",
      "  purpose: p",
      "  constraints: c",
      "  count: 1",
      "  hash: abc",
    }, lines)
  end)

  it("orders sequence item keys by the named field's order", function()
    local lines = Yaml.encode({
      handoff_state = { { hash = "abc", purpose = "p", done = { "d" } } },
    }, {}, { handoff_state = { "purpose", "done", "hash" } })

    assert.same({
      "handoff_state:",
      "  - purpose: p",
      "    done:",
      "      - d",
      "    hash: abc",
    }, lines)
  end)

  it("writes a flat list", function()
    assert.same({ "permissions_allow:", "  - Read", "  - Edit" }, Yaml.encode({ permissions_allow = { "Read", "Edit" } }))
  end)

  it("writes an empty list as a bare key", function()
    assert.same({ "orchestrated:" }, Yaml.encode({ orchestrated = {} }))
  end)

  it("writes a list of maps", function()
    local lines = Yaml.encode({ orchestrated = { { path = "chat/a.md", task = "first" }, "chat/b.md" } })

    assert.same({ "orchestrated:", "  - path: chat/a.md", "    task: first", "  - chat/b.md" }, lines)
  end)

  it("quotes a value that would otherwise change meaning", function()
    local lines = Yaml.encode({
      comment = "PR #688 -- merge",
      mapping = "key: value",
      trailing = "spaced ",
      dashed = "-leading",
      numeric = "42",
      boolish = "true",
      empty = "",
    })

    assert.same({
      'boolish: "true"',
      'comment: "PR #688 -- merge"',
      'dashed: "-leading"',
      'empty: ""',
      'mapping: "key: value"',
      'numeric: "42"',
      'trailing: "spaced "',
    }, lines)
  end)

  it("leaves an ordinary path or timestamp unquoted", function()
    local lines = Yaml.encode({
      created_at = "2024-01-01T12:00:00",
      home = "~/proj/chat/a.md",
      rel = ".vibing/chat/a.md",
      session_id = "~",
    })

    assert.same({
      "created_at: 2024-01-01T12:00:00",
      "home: ~/proj/chat/a.md",
      "rel: .vibing/chat/a.md",
      "session_id: ~",
    }, lines)
  end)
end)

describe("yaml literal block scalars", function()
  it("reads the clip default with exactly one trailing newline", function()
    local data = Yaml.decode({ "note: |", "  first", "  second", "model: opus" })

    assert.equals("first\nsecond\n", data.note)
    assert.equals("opus", data.model)
  end)

  it("reads strip and keep chomping", function()
    assert.equals("first\nsecond", Yaml.decode({ "note: |-", "  first", "  second" }).note)
    assert.equals(
      "first\n\n\n",
      Yaml.decode({ "note: |+", "  first", "", "", "model: opus" }).note
    )
  end)

  it("keeps structural-looking lines as literal content", function()
    local data = Yaml.decode({
      "note: |-",
      "  # not a comment",
      "  ---",
      "  key: value",
      "  - item",
      "model: opus",
    })

    assert.equals("# not a comment\n---\nkey: value\n- item", data.note)
    assert.equals("opus", data.model)
  end)

  it("preserves indentation relative to the first content line", function()
    local data = Yaml.decode({ "note: |-", "    def f():", "        return 1" })

    assert.equals("def f():\n    return 1", data.note)
  end)

  it("reads a block scalar as a sequence item and as a nested map value", function()
    local data = Yaml.decode({
      "items:",
      "  - |",
      "    alpha",
      "    beta",
      "  - gamma",
      "  - task: |-",
      "      line one",
      "      line two",
      "    path: chat/a.md",
    })

    assert.same({
      "alpha\nbeta\n",
      "gamma",
      { task = "line one\nline two", path = "chat/a.md" },
    }, data.items)
  end)

  it("writes the chomping indicator that round-trips the trailing newlines", function()
    assert.same({ "note: |-", "  first", "  second" }, Yaml.encode({ note = "first\nsecond" }))
    assert.same({ "note: |", "  first", "  second" }, Yaml.encode({ note = "first\nsecond\n" }))
    assert.same({ "note: |+", "  first", "" }, Yaml.encode({ note = "first\n\n" }))
  end)

  it("preserves leading whitespace in the content through a round trip", function()
    -- 先頭行の空白は字下げ自動判定に食べられるため、書き出しが指定子で字下げを固定する
    local lines = Yaml.encode({ note = "  alpha\nbeta" })
    assert.same({ "note: |-2", "    alpha", "  beta" }, lines)
    assert.equals("  alpha\nbeta", Yaml.decode(lines).note)

    local blank_first = { note = "   \nbeta" }
    assert.same(blank_first, Yaml.decode(Yaml.encode(blank_first)))

    local in_sequence = { items = { "  alpha\nbeta" } }
    assert.same(in_sequence, Yaml.decode(Yaml.encode(in_sequence)))
  end)

  it("reads an explicit indentation indicator in either order", function()
    assert.equals("  alpha\nbeta", Yaml.decode({ "note: |2-", "    alpha", "  beta" }).note)
    assert.equals("  alpha\nbeta", Yaml.decode({ "note: |-2", "    alpha", "  beta" }).note)
  end)

  it("round-trips a nested map of block scalars with scalar siblings", function()
    -- `handoff_state` の実形。ネストしたマップの値でもブロック化され、そのまま戻る
    local original = {
      handoff_state = {
        purpose = "- 直す\n\n---\n- 続き",
        constraints = "- commit/push/PRはしない",
        count = 12,
        hash = "abc123",
      },
    }

    assert.same(original, Yaml.decode(Yaml.encode(original)))
  end)

  it("writes multiline sequence items as block scalars", function()
    assert.same(
      { "items:", "  - |-", "    alpha", "    beta", "  - gamma" },
      Yaml.encode({ items = { "alpha\nbeta", "gamma" } })
    )
  end)
end)

describe("yaml round trip", function()
  it("returns the same table it was given", function()
    local original = {
      ["vibing.nvim"] = true,
      session_id = "abc-123",
      permissions_allow = { "Read", "Edit" },
      permissions_deny = {},
      orchestrated = {
        "chat/idle.md",
        { path = "chat/worker.md", task = 'PR #688: "review", then merge' },
      },
      window = { position = "right", width = 80 },
      handoff_state = "### 目的・完了条件\n\n- 直す\n\n---\n\n## メモ\n- 続き",
      notes = { "一行目\n二行目", "単行" },
    }

    assert.same(original, Yaml.decode(Yaml.encode(original)))
  end)
end)
