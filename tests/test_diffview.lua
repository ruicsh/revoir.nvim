-- Run with `make test-diffview`. Needs diffview.nvim on the runtimepath;
-- skips when it is not installed.
--
-- This is the end-to-end check for the diffview source: a real
-- :DiffviewOpen session (working and staged entries), a revision pair, and
-- a file-history view. The scope mapping itself is covered by
-- tests/test_revoir.lua; here the diffview contract it reads is: which
-- entry and revision each pane shows.
vim.opt.rtp:append(vim.fn.getcwd())

local function find_diffview()
  local candidates = {
    vim.fn.stdpath("data") .. "/lazy/diffview.nvim",
    vim.fn.expand("~/.local/share/nvim/lazy/diffview.nvim"),
  }
  if vim.env.REVOIR_TEST_DEPS then
    table.insert(candidates, 1, vim.env.REVOIR_TEST_DEPS .. "/diffview.nvim")
  end
  for _, dir in ipairs(candidates) do
    if vim.fn.isdirectory(dir) == 1 and vim.fn.filereadable(dir .. "/lua/diffview/init.lua") == 1 then
      return dir
    end
  end
  for _, dir in ipairs(vim.api.nvim_list_runtime_paths()) do
    if vim.fn.filereadable(dir .. "/lua/diffview/init.lua") == 1 then
      return dir
    end
  end
  return nil
end

local diffview_dir = find_diffview()
if not diffview_dir then
  print("diffview tests: skipped (diffview.nvim not installed)")
  os.exit(0)
end

vim.opt.rtp:append(diffview_dir)
vim.cmd("runtime plugin/diffview.lua")

local lib = require("diffview.lib")
local store = require("revoir.store")
local position = require("revoir.position")
local marks = require("revoir.marks")
local popup = require("revoir.popup")

require("diffview").setup({})
require("revoir").setup({})

local ns = vim.api.nvim_create_namespace("revoir")

local function eq(actual, expected, msg)
  assert(actual == expected, string.format("%s: expected %s, got %s", msg, tostring(expected), tostring(actual)))
end

local function wait_for(predicate, msg)
  if not vim.wait(10000, predicate, 25) then
    error("timed out: " .. msg .. "; errmsg=" .. vim.v.errmsg)
  end
end

local function short(hash)
  return #hash > 7 and hash:sub(1, 7) or hash
end

---Text of the comment box drawn at `row` (0-based), if any.
local function box_text(bufnr, row)
  local out = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })) do
    if mark[2] == row and mark[4].virt_lines then
      for _, line in ipairs(mark[4].virt_lines) do
        for _, chunk in ipairs(line) do
          table.insert(out, chunk[1])
        end
      end
    end
  end
  return table.concat(out, "\n")
end

local function main()
  local repo = vim.fn.tempname()
  vim.fn.mkdir(repo, "p")

  local function git(...)
    local args = { "git", "-C", repo, ... }
    local out = vim.fn.systemlist(args)
    assert(vim.v.shell_error == 0, "git failed: " .. table.concat(args, " ") .. "\n" .. table.concat(out, "\n"))
    return out
  end
  local function write(name, lines)
    vim.fn.writefile(lines, repo .. "/" .. name)
  end

  git("init", "-q")
  git("config", "user.email", "test@example.com")
  git("config", "user.name", "test")
  write("a.txt", { "a1", "a2", "a3" })
  write("b.txt", { "b1", "b2" })
  git("add", "-A")
  git("commit", "-qm", "one")
  local rev1 = git("rev-parse", "HEAD")[1]
  write("c.txt", { "second c" })
  write("a.txt", { "a1", "second a2", "a3" })
  git("add", "-A")
  git("commit", "-qm", "two")
  local rev2 = git("rev-parse", "HEAD")[1]

  -- Index differs from HEAD at line 2; the working tree appends a line and
  -- differs from the index. b.txt differs from the index, so it is unstaged.
  write("a.txt", { "a1", "index a2", "a3" })
  git("add", "a.txt")
  write("a.txt", { "a1", "index a2", "a3", "a4" })
  write("b.txt", { "b1", "work b2" })

  local function open(command)
    vim.cmd("cd " .. vim.fn.fnameescape(repo))
    vim.cmd("edit " .. vim.fn.fnameescape(repo .. "/a.txt"))
    local ok_cmd, err_cmd = pcall(vim.cmd, command)
    if not ok_cmd then
      error("command failed: " .. tostring(err_cmd) .. " / " .. vim.v.errmsg)
    end
    local view
    wait_for(function()
      view = lib.get_current_view()
      if not view or not view.cur_layout then
        return false
      end
      local layout = view.cur_layout
      return layout.a
        and layout.b
        and layout.a.id
        and layout.b.id
        and vim.api.nvim_win_is_valid(layout.a.id)
        and vim.api.nvim_win_is_valid(layout.b.id)
        and view.cur_entry ~= nil
    end, command .. " panes")
    return view
  end

  local function find_entry(view, set_name, path)
    for _, entry in ipairs(view.files[set_name]) do
      if entry.path == path then
        return entry
      end
    end
  end

  local function pane_win(view, symbol)
    local win = view.cur_layout[symbol]
    assert(win and win.id and vim.api.nvim_win_is_valid(win.id), "session has a " .. symbol .. " pane")
    return win.id
  end

  local function wait_entry(view, entry)
    wait_for(function()
      return view.cur_entry == entry
    end, "entry selected")
  end

  -- `cur_entry` changes before the pane buffers finish loading; the window
  -- still shows the null buffer until they do.
  local function wait_pane_loaded(view, symbol)
    wait_for(function()
      local win = view.cur_layout[symbol]
      if not win or not win.id or not vim.api.nvim_win_is_valid(win.id) then
        return false
      end
      local bufnr = vim.api.nvim_win_get_buf(win.id)
      return vim.api.nvim_buf_is_loaded(bufnr)
        and vim.api.nvim_buf_get_name(bufnr) ~= "diffview://null"
        and vim.api.nvim_buf_line_count(bufnr) > 1
    end, symbol .. " pane loaded")
  end

  -- Default view: the working entry pairs the index with the working tree,
  -- and the staged entry pairs HEAD with the index.
  local view = open("DiffviewOpen")
  wait_for(function()
    return find_entry(view, "working", "a.txt") ~= nil and find_entry(view, "staged", "a.txt") ~= nil
  end, "working and staged entries")

  local working = find_entry(view, "working", "a.txt")
  view:set_file(working, false, false)
  wait_entry(view, working)
  wait_pane_loaded(view, "b")

  local mod_win = pane_win(view, "b")
  local orig_win = pane_win(view, "a")
  vim.api.nvim_set_current_win(mod_win)
  vim.api.nvim_win_set_cursor(mod_win, { 2, 0 })
  local pos = position.get()
  eq(pos and pos.file, "a.txt", "position resolves the working file")
  eq(pos and pos.side, "new", "the main pane is the new side")
  eq(pos and pos.scope, nil, "a working-tree pane is unscoped")

  vim.api.nvim_set_current_win(orig_win)
  vim.api.nvim_win_set_cursor(orig_win, { 2, 0 })
  pos = position.get()
  eq(pos and pos.side, "old", "the left pane is the old side")
  eq(pos and pos.scope, nil, "the index pane of a working diff stays unscoped")

  -- A command resolves the pane the same way: `note` in the working pane
  -- stores an unscoped comment, drawn on the local buffer.
  vim.api.nvim_set_current_win(mod_win)
  vim.api.nvim_win_set_cursor(mod_win, { 2, 0 })
  local popup_open = popup.open
  popup.open = function(_, callback)
    callback("working note")
  end
  require("revoir")._command({ "note" })
  popup.open = popup_open

  local working_note = store.get_at_line("a.txt", 2, "new", nil)
  assert(working_note, ":Revoir note stores the working pane position")
  eq(working_note.scope, nil, "command note keeps the working-tree scope")
  require("revoir.sources.diffview").refresh(0)
  assert(
    box_text(vim.api.nvim_win_get_buf(mod_win), 1):find("working note", 1, true),
    "a working comment is drawn in the working pane"
  )

  -- The staged entry's new side is the index buffer.
  local staged = find_entry(view, "staged", "a.txt")
  view:set_file(staged, false, false)
  wait_entry(view, staged)
  mod_win = pane_win(view, "b")
  wait_for(function()
    return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(mod_win)):find(":0:", 1, true) ~= nil
  end, "index buffer in the new pane")
  vim.api.nvim_set_current_win(mod_win)
  vim.api.nvim_win_set_cursor(mod_win, { 2, 0 })
  pos = position.get()
  eq(pos and pos.scope, "staged", "position carries the index scope")

  popup.open = function(_, callback)
    callback("staged note")
  end
  vim.api.nvim_win_set_cursor(mod_win, { 3, 0 })
  require("revoir")._command({ "note" })
  popup.open = popup_open
  local staged_note = store.get_at_line("a.txt", 3, "new", "staged")
  assert(staged_note, ":Revoir note stores the staged pane position")
  eq(staged_note.scope, "staged", "command note keeps the staged scope")
  require("revoir.sources.diffview").refresh(0)
  assert(
    box_text(vim.api.nvim_win_get_buf(mod_win), 2):find("staged note", 1, true),
    "a staged comment is drawn in the staged pane"
  )

  popup.open = function(initial, callback)
    eq(initial, "staged note", ":Revoir edit opens the staged note")
    callback("edited staged note")
  end
  require("revoir")._command({ "edit" })
  popup.open = popup_open
  eq(staged_note.text, "edited staged note", ":Revoir edit updates the staged note")

  -- next/prev map stored file lines back to pane rows.
  local second = store.add("a.txt", 2, "staged second", "new", nil, "staged")
  vim.api.nvim_win_set_cursor(mod_win, { 2, 0 })
  require("revoir")._command({ "next" })
  eq(vim.api.nvim_win_get_cursor(mod_win)[1], 3, ":Revoir next moves down the pane")
  require("revoir")._command({ "prev" })
  eq(vim.api.nvim_win_get_cursor(mod_win)[1], 2, ":Revoir prev moves back up the pane")

  local select = vim.ui.select
  vim.ui.select = function(_, _, callback)
    callback("Yes")
  end
  vim.api.nvim_win_set_cursor(mod_win, { 3, 0 })
  require("revoir")._command({ "delete" })
  vim.ui.select = select
  eq(store.get_at_line("a.txt", 3, "new", "staged"), nil, ":Revoir delete removes the staged note")
  store.delete(second.id)

  -- A file comment anchors at the pane's first row, in the pane's scope.
  popup.open = function(_, callback)
    callback("about the staged file")
  end
  vim.api.nvim_win_set_cursor(mod_win, { 1, 0 })
  require("revoir")._command({ "file" })
  popup.open = popup_open
  local file_note = store.get_file_comment("a.txt", "staged")
  assert(file_note, ":Revoir file stores a file-level comment")
  eq(file_note.line, 0, "a file comment has no line")
  eq(file_note.scope, "staged", "a file comment keeps the pane scope")
  store.delete(file_note.id)

  -- Jumping selects the staged entry even while the working one is on show.
  local jump_target = store.add("a.txt", 3, "jump to me", "new", nil, "staged")
  view:set_file(working, false, false)
  wait_entry(view, working)
  require("revoir.sources.diffview").jump(jump_target)
  wait_for(function()
    return view.cur_entry == staged
      and vim.api.nvim_get_current_win() == pane_win(view, "b")
      and vim.api.nvim_win_get_cursor(pane_win(view, "b"))[1] == 3
  end, "jump lands in the staged pane")
  store.delete(jump_target.id)

  -- `:Revoir close` from a pane clears the review and closes the view tab.
  local view_tabpage = view.tabpage
  vim.api.nvim_set_current_win(pane_win(view, "b"))
  require("revoir")._command({ "close" })
  wait_for(function()
    return not vim.api.nvim_tabpage_is_valid(view_tabpage)
  end, "close closes the diffview tab")
  eq(store.count(), 0, "close clears every comment")

  -- A two-revision diff is scoped to the pair.
  local rev_view = open("DiffviewOpen " .. rev1 .. ".." .. rev2)
  local rev_entry = find_entry(rev_view, "working", "a.txt")
  assert(rev_entry, "revision pair lists a.txt")
  rev_view:set_file(rev_entry, false, false)
  wait_entry(rev_view, rev_entry)
  wait_pane_loaded(rev_view, "b")
  local rev_mod = pane_win(rev_view, "b")
  vim.api.nvim_set_current_win(rev_mod)
  vim.api.nvim_win_set_cursor(rev_mod, { 2, 0 })
  pos = position.get()
  eq(pos and pos.scope, "rev:" .. short(rev1) .. ".." .. short(rev2), "a two-revision diff names both sides")
  pcall(vim.cmd, "tabclose")

  -- A file-history entry diffs a commit against its parent, but the review
  -- is about the commit itself.
  local hist_view = open("DiffviewFileHistory")
  wait_for(function()
    return hist_view.panel.entries and hist_view.panel.entries[1] and hist_view.panel.entries[1].files[1] ~= nil
  end, "history entries")
  local hist_entry = hist_view.panel.entries[1].files[1]
  hist_view:set_file(hist_entry, false)
  wait_entry(hist_view, hist_entry)
  wait_pane_loaded(hist_view, "b")
  local hist_mod = pane_win(hist_view, "b")
  vim.api.nvim_set_current_win(hist_mod)
  vim.api.nvim_win_set_cursor(hist_mod, { 1, 0 })
  pos = position.get()
  eq(pos and pos.scope, "commit:" .. short(hist_entry.commit.hash), "a history entry is scoped to its commit")
  pcall(vim.cmd, "tabclose")

  -- The merge tool: each stage pane is scoped to its conflict stage, and
  -- the local pane between them stays the working tree.
  local repo2 = vim.fn.tempname()
  vim.fn.mkdir(repo2, "p")
  local function git2(...)
    local args = { "git", "-C", repo2, ... }
    local out = vim.fn.systemlist(args)
    assert(vim.v.shell_error == 0, "git failed: " .. table.concat(args, " ") .. "\n" .. table.concat(out, "\n"))
    return out
  end
  git2("init", "-q")
  git2("config", "user.email", "test@example.com")
  git2("config", "user.name", "test")
  vim.fn.writefile({ "base1", "base2", "base3" }, repo2 .. "/f.txt")
  git2("add", "-A")
  git2("commit", "-qm", "base")
  git2("checkout", "-qb", "feature")
  vim.fn.writefile({ "base1", "feature2", "base3" }, repo2 .. "/f.txt")
  git2("commit", "-qam", "feature")
  git2("checkout", "-")
  vim.fn.writefile({ "base1", "master2", "base3" }, repo2 .. "/f.txt")
  git2("commit", "-qam", "master")
  -- The merge stops on the conflicted file; a nonzero exit is the setup.
  vim.fn.systemlist({ "git", "-C", repo2, "-c", "core.editor=true", "merge", "feature" })

  vim.cmd("cd " .. vim.fn.fnameescape(repo2))
  vim.cmd("edit " .. vim.fn.fnameescape(repo2 .. "/f.txt"))
  local ok_cmd, err_cmd = pcall(vim.cmd, "DiffviewOpen")
  assert(ok_cmd, "DiffviewOpen during a merge failed: " .. tostring(err_cmd))
  local merge_view
  wait_for(function()
    merge_view = lib.get_current_view()
    return merge_view and find_entry(merge_view, "conflicting", "f.txt") ~= nil
  end, "conflicting entry")
  local conflict_entry = find_entry(merge_view, "conflicting", "f.txt")
  merge_view:set_file(conflict_entry, false, false)
  wait_entry(merge_view, conflict_entry)
  wait_pane_loaded(merge_view, "a")
  wait_pane_loaded(merge_view, "b")
  wait_pane_loaded(merge_view, "c")

  vim.api.nvim_set_current_win(pane_win(merge_view, "a"))
  vim.api.nvim_win_set_cursor(pane_win(merge_view, "a"), { 2, 0 })
  pos = position.get()
  eq(pos and pos.file, "f.txt", "position resolves the conflicted file")
  eq(pos and pos.side, "old", "the ours pane is an old side")
  eq(pos and pos.scope, "conflict:2", "the ours pane is scoped to stage 2")

  vim.api.nvim_set_current_win(pane_win(merge_view, "c"))
  vim.api.nvim_win_set_cursor(pane_win(merge_view, "c"), { 2, 0 })
  pos = position.get()
  eq(pos and pos.side, "old", "the theirs pane is an old side")
  eq(pos and pos.scope, "conflict:3", "the theirs pane is scoped to stage 3")

  vim.api.nvim_set_current_win(pane_win(merge_view, "b"))
  vim.api.nvim_win_set_cursor(pane_win(merge_view, "b"), { 2, 0 })
  pos = position.get()
  eq(pos and pos.side, "new", "the local pane is the new side")
  eq(pos and pos.scope, nil, "the local pane stays unscoped")

  pcall(vim.cmd, "tabclose")
  vim.fn.delete(repo2, "rf")

  store.clear()
  marks.clear_all()
  vim.fn.delete(repo, "rf")
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  io.stderr:write("diffview tests failed: " .. tostring(err) .. "\n")
  os.exit(1)
end
print("diffview tests: OK")
os.exit(0)
