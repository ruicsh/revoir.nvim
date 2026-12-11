-- Run with `make test-minigit`. Needs mini.nvim (module `mini.git`) on the
-- runtimepath; skips when it is not installed.
--
-- This is the end-to-end check for the mini.git source: real `:Git` output
-- buffers, real event registration, real commands. The pure derivation is
-- covered by tests/test_revoir.lua; here the buffer mechanics are.
vim.opt.rtp:append(vim.fn.getcwd())

local function find_minigit()
  local candidates = {}
  if vim.env.REVOIR_TEST_DEPS then
    table.insert(candidates, vim.env.REVOIR_TEST_DEPS .. "/mini.nvim")
    table.insert(candidates, vim.env.REVOIR_TEST_DEPS .. "/mini.git")
  end
  table.insert(candidates, vim.fn.stdpath("data") .. "/lazy/mini.nvim")
  table.insert(candidates, vim.fn.stdpath("data") .. "/lazy/mini.git")
  table.insert(candidates, vim.fn.expand("~/.local/share/nvim/lazy/mini.nvim"))
  table.insert(candidates, vim.fn.expand("~/.local/share/nvim/lazy/mini.git"))
  for _, dir in ipairs(candidates) do
    if vim.fn.isdirectory(dir) == 1 and vim.fn.filereadable(dir .. "/lua/mini/git.lua") == 1 then
      return dir
    end
  end
  for _, dir in ipairs(vim.api.nvim_list_runtime_paths()) do
    if vim.fn.filereadable(dir .. "/lua/mini/git.lua") == 1 then
      return dir
    end
  end
  return nil
end

local function eq(actual, expected, msg)
  assert(actual == expected, string.format("%s: expected %s, got %s", msg, tostring(expected), tostring(actual)))
end

---Line containing `text`, optionally after `after` (1-based).
local function find_line(lines, text, after)
  for i = (after or 0) + 1, #lines do
    if lines[i] == text then
      return i
    end
  end
end

---Extmarks of the revoir namespace at `row`.
local function marks_at(bufnr, row)
  local ns = vim.api.nvim_create_namespace("revoir")
  local out = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })) do
    if mark[2] == row then
      table.insert(out, mark[4])
    end
  end
  return out
end

local function has_box(bufnr, row)
  for _, details in ipairs(marks_at(bufnr, row)) do
    if details.virt_lines then
      return true
    end
  end
  return false
end

local function main()
  local mini_dir = find_minigit()
  if not mini_dir then
    print("mini.git tests: SKIP (mini.nvim not found)")
    return
  end
  vim.opt.rtp:append(mini_dir)
  require("mini.git").setup({})

  -- A repo with one staged change, one unstaged change, and an untracked file.
  local repo = vim.fn.tempname()
  vim.fn.mkdir(repo .. "/src", "p")
  local function git(...)
    local args = { "git", "-C", repo, ... }
    local out = vim.fn.systemlist(args)
    assert(vim.v.shell_error == 0, "git failed: " .. table.concat(args, " "):gsub("\n", " "))
    return out
  end
  git("init", "-q")
  git("config", "user.email", "test@example.com")
  git("config", "user.name", "test")
  vim.fn.writefile({ "a", "b", "c" }, repo .. "/src/a.lua")
  git("add", ".")
  git("commit", "-qm", "init")
  local head = git("rev-parse", "HEAD")[1]

  vim.fn.writefile({ "a", "B2", "c", "d" }, repo .. "/src/a.lua")
  vim.fn.writefile({ "new" }, repo .. "/src/untracked.lua")
  git("add", "src/a.lua")
  vim.fn.writefile({ "a", "B2", "c", "d", "e" }, repo .. "/src/a.lua")
  vim.fn.chdir(repo)
  vim.cmd("edit src/a.lua")

  require("revoir").setup({})

  local minigit = require("revoir.sources.minigit")
  local store = require("revoir.store")
  local position = require("revoir.position")

  local function wait_attached()
    vim.wait(2000, function()
      return minigit.matches(vim.api.nvim_get_current_buf()) and minigit.is_attached(vim.api.nvim_get_current_buf())
    end)
    return vim.api.nvim_get_current_buf()
  end

  -- `:Git diff --cached` opens the staged diff as a raw unified diff.
  vim.cmd("Git diff --cached")
  local bufnr = wait_attached()
  eq(minigit.is_attached(bufnr), true, "the diff buffer attached")
  eq(vim.bo[bufnr].filetype, "diff", "mini.git marks the diff buffer")

  local function lines()
    return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  end
  assert(find_line(lines(), "diff --git a/src/a.lua b/src/a.lua"), "diff header present")
  local added = find_line(lines(), "+B2")
  assert(added, "staged hunk present")

  -- The cursor on `+B2` maps to file line 2 on the new side, staged.
  vim.api.nvim_win_set_cursor(0, { added, 0 })
  local pos = position.get()
  eq(pos.file, "src/a.lua", "file from the diff buffer")
  eq(pos.line, 2, "file line from the hunk header")
  eq(pos.side, "new", "new side from the added line")
  eq(pos.scope, "staged", "scope from --cached")

  -- The `:Revoir` commands use the same source contract as the keys.
  local popup = require("revoir.popup")
  local popup_open = popup.open
  popup.open = function(_, callback)
    callback("from a command")
  end
  require("revoir")._command({ "note" })
  popup.open = popup_open

  local note = store.get_at_line("src/a.lua", 2, "new", "staged")
  assert(note, ":Revoir note stores the derived location")
  eq(note.scope, "staged", "command note keeps the scope")

  popup.open = function(initial, callback)
    eq(initial, "from a command", ":Revoir edit opens the stored note")
    callback("edited from a command")
  end
  require("revoir")._command({ "edit" })
  popup.open = popup_open
  eq(store.get_at_line("src/a.lua", 2, "new", "staged").text, "edited from a command", ":Revoir edit updates it")

  local select = vim.ui.select
  vim.ui.select = function(_, _, callback)
    callback("Yes")
  end
  require("revoir")._command({ "delete" })
  vim.ui.select = select
  eq(store.get_at_line("src/a.lua", 2, "new", "staged"), nil, ":Revoir delete removes it")

  -- next/prev map stored file lines back to the derived rows.
  local first = store.add("src/a.lua", 2, "first", "new", nil, "staged")
  local second = store.add("src/a.lua", 3, "second", "new", nil, "staged")
  vim.api.nvim_win_set_cursor(0, { added, 0 })
  require("revoir")._command({ "next" })
  eq(vim.api.nvim_win_get_cursor(0)[1], added + 1, ":Revoir next moves to the next derived row")
  require("revoir")._command({ "prev" })
  eq(vim.api.nvim_win_get_cursor(0)[1], added, ":Revoir prev moves back")

  -- A stored comment renders on the derived row, and jump finds it.
  minigit.refresh(bufnr)
  eq(has_box(bufnr, added - 1), true, "box on the added line")
  vim.cmd("edit src/a.lua")
  eq(minigit.jump(first), true, "jump handles a staged comment")
  eq(vim.api.nvim_get_current_buf(), bufnr, "jump lands in the diff buffer")
  eq(vim.api.nvim_win_get_cursor(0)[1], added, "jump lands on the comment row")
  store.delete(first.id)
  store.delete(second.id)

  -- A plain `:Git diff` is the working-tree diff: unscoped like notes.
  vim.cmd("Git diff")
  local plain_bufnr = wait_attached()
  assert(plain_bufnr ~= bufnr, "plain diff opens its own buffer")
  local plain_lines = vim.api.nvim_buf_get_lines(plain_bufnr, 0, -1, false)
  local unstaged = find_line(plain_lines, "+e")
  assert(unstaged, "unstaged hunk present")
  vim.api.nvim_win_set_cursor(0, { unstaged, 0 })
  local plain_pos = position.get()
  eq(plain_pos.line, 5, "unstaged line number")
  eq(plain_pos.scope, nil, "a working-tree diff is unscoped")

  -- `:Git status` entries are file-level positions in their section scope.
  vim.cmd("Git status")
  local status_bufnr = wait_attached()
  local status_lines = vim.api.nvim_buf_get_lines(status_bufnr, 0, -1, false)
  -- Long and short (`--short` config or alias) status formats both list the
  -- staged entry first; find it by content, not by derivation.
  local staged_entry
  for i, line in ipairs(status_lines) do
    if line:find("src/a%.lua") and not line:find("^%s*%(use") then
      staged_entry = i
      break
    end
  end
  assert(staged_entry, "status shows the staged entry: " .. table.concat(status_lines, " | "))
  vim.api.nvim_win_set_cursor(0, { staged_entry, 0 })
  local status_pos = position.get()
  eq(status_pos.file, "src/a.lua", "status entry file")
  eq(status_pos.line, 0, "a status entry is file-level")
  eq(status_pos.scope, "staged", "status entry scope from its section")

  popup.open = function(_, callback)
    callback("about the file")
  end
  require("revoir")._command({ "file" })
  popup.open = popup_open
  local file_note = store.get_file_comment("src/a.lua", "staged")
  assert(file_note, ":Revoir file stores a file-level comment from status")
  eq(file_note.line, 0, "a file comment has no line")
  store.delete(file_note.id)

  -- `:Git log -p` patches are scoped to the commit that carries them.
  vim.cmd("Git log -p -1")
  local log_bufnr = wait_attached()
  local log_lines = vim.api.nvim_buf_get_lines(log_bufnr, 0, -1, false)
  local logged = find_line(log_lines, "+b")
  assert(logged, "log patch present")
  vim.api.nvim_win_set_cursor(0, { logged, 0 })
  local log_pos = position.get()
  eq(log_pos.file, "src/a.lua", "log patch file")
  eq(log_pos.line, 2, "log patch line")
  eq(log_pos.scope, "commit:" .. head:sub(1, 7), "log patch scope is its commit")

  vim.fn.delete(repo, "rf")
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  io.stderr:write("mini.git tests failed: " .. tostring(err) .. "\n")
  os.exit(1)
end
print("mini.git tests: OK")
os.exit(0)
