local shell_command = require("vibing.infrastructure.permissions.shell_command")
local job_command = require("vibing.infrastructure.permissions.job_command")
local matchers = require("vibing.infrastructure.permissions.matchers")

describe("shell_command.from_ex", function()
  it("extracts the command line of a literal shell form", function()
    for command, expected in pairs({
      [":!ls -la"] = "ls -la",
      ["silent !ls"] = "ls",
      [":%!sort"] = "sort",
      ["0r !ls"] = "ls",
      ["w! !cmd"] = "cmd",
      ["write ++ff=unix !wc"] = "wc",
      ["terminal npm run dev"] = "npm run dev",
      ["tab terminal ls"] = "ls",
      ["0tab terminal ls"] = "ls",
      ["1tab terminal ls"] = "ls",
      ["debug !ls"] = "ls",
      ["write | !ls"] = "ls",
      ["execute '!ls'"] = "ls",
      ["windo !ls"] = "ls",
      ["g/x/!ls"] = "ls",
      ["autocmd vibing BufEnter * ++once !ls"] = "ls",
      ["command! -nargs=1 X !ls"] = "ls",
      ["lua print(1)\n!ls"] = "ls",
      ["make test"] = "make test",
      ["lgrep foo"] = "lgrep foo",
      ["lua vim.fn.system('ls')"] = "ls",
      ["lua vim.fn.system({'ls', '-a'})"] = "ls -a",
      ["call systemlist(\"ls\")"] = "ls",
      ["lua vim.fn.jobstart('ls', { on_exit = f })"] = "ls",
      ["lua vim.cmd('!ls')"] = "ls",
      ["1,$!sort -u"] = "sort -u",
      ["echo system('ls')"] = "ls",
      ["let x = system('ls')"] = "ls",
      ["lua io.popen('ls')"] = "ls",
      ["lua os.execute('ls')"] = "ls",
      ["lua vim.system({'ls'})"] = "ls",
      ["lua << EOF\nlocal x = 1\nos.execute('ls')\nEOF"] = "ls",
    }) do
      assert.equals(expected, shell_command.from_ex(command), command)
    end
  end)

  -- Whether nvim_parse_cmd accepts a tab count past the last tab differs between Neovim versions
  -- (0.12 parses "3tab terminal ls" with one tab open, nightly refuses it), so the spec only pins
  -- the case both agree on: a count that names an existing tab.
  it("extracts the command after an existing numbered tab", function()
    local original_tab = vim.api.nvim_get_current_tabpage()
    local tabs = {}
    for _ = 1, 2 do
      vim.cmd("tab split")
      table.insert(tabs, vim.api.nvim_get_current_tabpage())
    end

    local ok, found = pcall(shell_command.from_ex, "3tab terminal ls")
    for _, tab in ipairs(tabs) do
      vim.api.nvim_set_current_tabpage(tab)
      vim.cmd("tabclose")
    end
    vim.api.nvim_set_current_tabpage(original_tab)

    assert.is_true(ok, found)
    assert.equals("ls", found)
  end)

  it("judges the whole text when the command is not one literal", function()
    for _, command in ipairs({
      "Nonexistent foo",
      "exe g:cmd",
      "exe \"!\" . \"ls\"",
      "normal :!ls\r",
      "py3 os.system('ls')",
      "set shell=/bin/zsh",
      "set makeprg=rm",
      "e term://ls",
      "lua vim.cmd.terminal('ls')",
      "lua vim.cmd [[!ls]]",
      "lua vim.fn['system']('ls')",
      "lua local s = vim.fn.system; s('ls')",
      "lua _G['os']['execute']('ls')",
      "call call('system', ['ls'])",
      "echo execute('!ls')",
      "lua vim.uv.spawn('rm', { args = { '-rf', '/' } })",
      "call system('npm ' . 'test')",
      "lua vim.fn.system('ls') os.execute(cmd)",
      "lua vim.fn.system({'ls', extra})",
      "lua vim.api.nvim_cmd({ cmd = '!', args = { 'ls' } }, {})",
    }) do
      local found = shell_command.from_ex(command)
      assert.is_not_nil(found, command)
      for _, prefix in ipairs({ "ls:*", "npm:*", "rm:*" }) do
        assert.is_false(matchers.matches_bash_pattern(found, prefix, "bash_wildcard"), command .. " as " .. found)
      end
    end
  end)

  it("recognizes nothing in ordinary Ex commands", function()
    for _, command in ipairs({
      "write",
      "w! file.txt",
      "edit file.txt",
      "split",
      "wincmd l",
      "set number",
      "lua print(1)",
      "lua vim.lsp.buf.format()",
      "lua << EOF\nlocal x = 1\nprint(x)\nEOF",
      "normal! j",
      "%s/!foo/bar/",
      "g/foo/d",
      "exe \"normal gg\"",
      "help system()",
      "autocmd BufWritePost * lua print(1)",
      "\" a comment",
    }) do
      assert.is_nil(shell_command.from_ex(command), command)
    end
  end)
end)

describe("job_command.from_job", function()
  it("joins the argv and writes the environment in front", function()
    assert.equals("npm test", job_command.from_job({ command = { "npm", "test" } }))
    assert.equals(
      "A=1 PATH=/x npm test",
      job_command.from_job({ command = { "npm", "test" }, env = { PATH = "/x", A = "1" } })
    )
    assert.equals("nvim_job_start", job_command.from_job({ command = {} }))
    assert.equals("nvim_job_start", job_command.from_job({ command = { "npm", "" } }))
  end)
end)
