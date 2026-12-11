local M = { name = "diffview" }

local marks = require("revoir.marks")
local notify = require("revoir.notify").notify

---Diffview is tab-scoped like codediff: `diffview.lib` owns the views, each
---view owns a tabpage, a current file entry, and a layout of windows. A pane
---window's file knows its path and revision; the entry knows the pair of
---revisions being diffed. Positions therefore reduce to the same contract as
---codediff: the window tells the side, the pane file tells the path, and the
---revision pair tells the scope.
---
---Scope follows codediff's pair rule, translated from codediff's revision
---strings to diffview's resolved revs, so the same content keeps one identity
---across surfaces: a `LOCAL` new side is the working tree (unscoped, like a
---note), a stage-0 new side is `staged`, a file-history entry names its
---commit, and any other commit pair is `rev:base..target`. Merge panes are
---the exception: each conflict stage is its own scope (`conflict:2`), while
---the main local pane stays the working tree.

---@class DiffviewRev
---@field type integer rev type: 1 local, 2 commit, 3 stage, 4 custom
---@field commit? string resolved commit hash for a commit rev
---@field stage? number stage number for a stage rev

local NULL_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
local FALLBACK_REV_TYPES = { LOCAL = 1, COMMIT = 2, STAGE = 3, CUSTOM = 4 }

---@return table
local function rev_types()
  local ok, rev = pcall(require, "diffview.vcs.rev")
  if ok and type(rev) == "table" and type(rev.RevType) == "table" then
    return rev.RevType
  end
  return FALLBACK_REV_TYPES
end

---@return table|nil
local function lib()
  local ok, mod = pcall(require, "diffview.lib")
  if not ok or type(mod) ~= "table" then
    return nil
  end
  return mod
end

---revoir is git-scoped (its store keys off git), so a Mercurial view is not a
---review surface even though its panes look the same.
---@param view any
---@return boolean
local function is_git_view(view)
  if type(view) ~= "table" or type(view.adapter) ~= "table" then
    return false
  end
  local cls = view.adapter.class
  if type(cls) == "table" and type(cls.name) == "function" then
    local ok, name = pcall(cls.name, cls)
    if ok and type(name) == "string" and name ~= "" and not name:find("Git", 1, true) then
      return false
    end
  end
  return true
end

---@param tabpage? number
---@return any|nil
local function view_for(tabpage)
  local l = lib()
  if not l then
    return nil
  end
  tabpage = tabpage or vim.api.nvim_get_current_tabpage()
  local view
  if type(l.tabpage_to_view) == "function" then
    local ok, found = pcall(l.tabpage_to_view, tabpage)
    if ok then
      view = found
    end
  end
  if not view and tabpage == vim.api.nvim_get_current_tabpage() and type(l.get_current_view) == "function" then
    local ok, found = pcall(l.get_current_view)
    if ok then
      view = found
    end
  end
  if view and is_git_view(view) then
    return view
  end
  return nil
end

M.view_for = view_for

---@return any[]
local function all_views()
  local out = {}
  local current = view_for()
  if current then
    table.insert(out, current)
  end
  local l = lib()
  if l and type(l.views) == "table" then
    for _, view in ipairs(l.views) do
      if view ~= current and is_git_view(view) then
        table.insert(out, view)
      end
    end
  end
  return out
end

---@param rev string
---@return string
local function short_rev(rev)
  if rev:match("^%x+$") and #rev > 7 then
    return rev:sub(1, 7)
  end
  return rev
end

---Scope of a revision pair, by its new (right) side, as in codediff.
---@param left DiffviewRev|nil old side revision
---@param right DiffviewRev|nil new side revision
---@param opts? { history_commit?: string, single_commit?: boolean } a file-history entry names `history_commit` when the new side is that commit; `single_commit` marks an explicit one-commit diff (`hash^!`)
---@return string|nil
function M.pair_scope(left, right, opts)
  if not right then
    return nil
  end
  local types = rev_types()
  opts = opts or {}
  if right.type == types.LOCAL or right.type == types.CUSTOM then
    return nil
  end
  if right.type == types.STAGE then
    if (right.stage or 0) > 0 then
      return "conflict:" .. tostring(right.stage)
    end
    return "staged"
  end
  if right.type == types.COMMIT and right.commit then
    local short = short_rev(right.commit)
    if opts.history_commit and right.commit == opts.history_commit then
      return "commit:" .. short
    end
    if
      left
      and left.type == types.COMMIT
      and left.commit
      and left.commit ~= NULL_TREE
      and left.commit ~= right.commit
    then
      if opts.single_commit then
        return "commit:" .. short
      end
      return string.format("rev:%s..%s", short_rev(left.commit), short)
    end
    return "commit:" .. short
  end
  return nil
end

---@param view any|nil
---@return boolean
local function is_single_commit_view(view)
  local rev_arg = view and view.rev_arg or nil
  if type(rev_arg) ~= "string" then
    return false
  end
  return rev_arg:find("%^!") ~= nil
end

---Scope of one pane of an entry. A conflict stage names itself; every other
---pane takes the scope of the entry's revision pair.
---@param entry any|nil
---@param pane_rev DiffviewRev|nil
---@param view any|nil
---@return string|nil
function M.pane_scope(entry, pane_rev, view)
  local types = rev_types()
  if pane_rev and pane_rev.type == types.STAGE and (pane_rev.stage or 0) > 0 then
    return "conflict:" .. tostring(pane_rev.stage)
  end
  local revs = entry and entry.revs or nil
  local left = revs and revs.a or (view and view.left or nil)
  local right = revs and revs.b or (view and view.right or nil)
  return M.pair_scope(left, right, {
    history_commit = entry and entry.commit and entry.commit.hash or nil,
    single_commit = is_single_commit_view(view),
  })
end

---Side of a layout window symbol. In a two-way layout `a` is the old state
---and `b` the new one; in the merge layouts `b` is the local file and the
---stage panes (`a`, `c`, `d`) are all other versions of it.
---@param symbol string|nil
---@return "old"|"new"|nil
function M.side_for_symbol(symbol)
  if symbol == "b" then
    return "new"
  end
  if symbol == "a" or symbol == "c" or symbol == "d" then
    return "old"
  end
  return nil
end

---@param view any
---@return any|nil
local function entry_of(view)
  if type(view) ~= "table" then
    return nil
  end
  if view.cur_entry then
    return view.cur_entry
  end
  if type(view.cur_file) == "function" then
    local ok, found = pcall(view.cur_file, view)
    if ok and found then
      return found
    end
  end
  local panel = view.panel
  if type(panel) == "table" then
    if type(panel.cur_file) == "function" then
      local ok, found = pcall(panel.cur_file, panel)
      if ok and found then
        return found
      end
    elseif panel.cur_file then
      return panel.cur_file
    end
    if type(panel.cur_item) == "table" then
      return panel.cur_item[2]
    end
  end
  return nil
end

---@param view any
---@return any[]
local function windows_of(view)
  local layout = type(view) == "table" and view.cur_layout or nil
  if type(layout) == "table" and type(layout.windows) == "table" then
    return layout.windows
  end
  return {}
end

---@class DiffviewPane
---@field bufnr number
---@field file string pane file path (the old path on the left of a rename)
---@field side "old"|"new"
---@field scope string|nil
---@field symbol string
---@field rev DiffviewRev|nil
---@field win any

---Position-bearing info for a layout window, or nil when the window shows
---no file content (the null buffer behind an added or deleted side).
---@param view any
---@param entry any|nil
---@param win any
---@return DiffviewPane|nil
local function pane_info(view, entry, win)
  if type(win) ~= "table" then
    return nil
  end
  local file = win.file
  local symbol
  local layout = view.cur_layout
  if type(layout) == "table" then
    for _, sym in ipairs({ "a", "b", "c", "d" }) do
      if layout[sym] == win then
        symbol = sym
        break
      end
    end
  end
  if not symbol and type(file) == "table" then
    symbol = file.symbol
  end
  local side = M.side_for_symbol(symbol)
  if not side or type(file) ~= "table" or not file.path or file.nulled then
    return nil
  end
  local bufnr = file.bufnr
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  if type(win.is_nulled) == "function" then
    local ok, nulled = pcall(win.is_nulled, win)
    if ok and nulled then
      return nil
    end
  end
  if type(win.id) == "number" and vim.api.nvim_win_is_valid(win.id) then
    if vim.api.nvim_win_get_buf(win.id) ~= bufnr then
      return nil
    end
  end
  if vim.api.nvim_buf_get_name(bufnr) == "diffview://null" then
    return nil
  end
  if type(file.is_valid) == "function" then
    local ok, valid = pcall(file.is_valid, file)
    if not ok or not valid then
      return nil
    end
  end
  return {
    bufnr = bufnr,
    file = file.path,
    side = side,
    scope = M.pane_scope(entry, file.rev, view),
    symbol = symbol,
    rev = file.rev,
    win = win,
  }
end

---@param bufnr number
---@return boolean
function M.matches(bufnr)
  if bufnr == nil or bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  if vim.api.nvim_buf_get_name(bufnr) == "diffview://null" then
    return false
  end
  local view = view_for()
  if not view then
    return false
  end
  local entry = entry_of(view)
  for _, win in ipairs(windows_of(view)) do
    if
      type(win.id) == "number"
      and vim.api.nvim_win_is_valid(win.id)
      and vim.api.nvim_win_get_buf(win.id) == bufnr
      and pane_info(view, entry, win)
    then
      return true
    end
  end
  return false
end

---@param _? number unused: the view is tab-scoped, like codediff
---@return RevoirPosition|nil
function M.position(_)
  local view = view_for()
  if not view then
    return nil
  end
  local entry = entry_of(view)
  if not entry then
    return nil
  end
  local cur_win = vim.api.nvim_get_current_win()
  local cur_buf = vim.api.nvim_get_current_buf()
  local info
  for _, win in ipairs(windows_of(view)) do
    if win.id == cur_win then
      info = pane_info(view, entry, win)
      break
    end
  end
  if not info then
    for _, win in ipairs(windows_of(view)) do
      local candidate = pane_info(view, entry, win)
      if candidate and candidate.bufnr == cur_buf then
        info = candidate
        break
      end
    end
  end
  if not info then
    return nil
  end
  local line = vim.api.nvim_win_get_cursor(cur_win)[1]
  -- In a diffview pane the first buffer row is both file line 1 and the
  -- anchor a file-level comment hangs off, so line 1 is an anchor too.
  return { file = info.file, line = line, side = info.side, scope = info.scope, at_file_anchor = line == 1 }
end

---@param _? number unused: marks are rendered for every pane of the view
function M.refresh(_)
  local view = view_for()
  if not view then
    return
  end
  local entry = entry_of(view)
  for _, win in ipairs(windows_of(view)) do
    local info = pane_info(view, entry, win)
    if info then
      marks.render_for_buffer(info.bufnr, info.side, info.file, info.scope)
    end
  end
end

---@param bufnr? number
---@param tabpage? number
---@return string|nil
function M.repo_root(bufnr, tabpage)
  local view
  if tabpage then
    view = view_for(tabpage)
  elseif bufnr and bufnr ~= 0 then
    for _, candidate in ipairs(all_views()) do
      for _, win in ipairs(windows_of(candidate)) do
        if type(win.file) == "table" and win.file.bufnr == bufnr then
          view = candidate
          break
        end
      end
      if view then
        break
      end
    end
    view = view or view_for()
  else
    view = view_for()
  end
  local ctx = view and view.adapter and view.adapter.ctx or nil
  return ctx and ctx.toplevel or nil
end

---Buffer row (1-based) of a comment in a pane. Diffview buffers hold the file
---content, so a file line is a buffer row.
---@param comment RevoirComment
---@return number|nil
function M.row(comment)
  return comment.line == 0 and 1 or comment.line
end

---First and last buffer rows of a comment. A pane holds the file content, so a
---file line is a buffer row and a range maps row for row.
---@param comment RevoirComment
---@return number|nil
---@return number|nil
function M.rows(comment)
  local first = M.row(comment)
  if not first then
    return nil
  end
  if comment.end_line and comment.end_line > comment.line then
    return first, first + (comment.end_line - comment.line)
  end
  return first, first
end

---@param view any
---@param path string
---@return any[]
local function entries_for_path(view, path)
  local out, seen = {}, {}
  ---@param entry any
  local function add(entry)
    if type(entry) == "table" and entry.path == path and not seen[entry] then
      seen[entry] = true
      table.insert(out, entry)
    end
  end
  add(entry_of(view))
  local panel = view.panel
  if type(panel) == "table" and type(panel.entries) == "table" then
    for _, log_entry in ipairs(panel.entries) do
      if type(log_entry) == "table" and type(log_entry.files) == "table" then
        for _, entry in ipairs(log_entry.files) do
          add(entry)
        end
      end
    end
  end
  local files = view.files
  if type(files) == "table" then
    for _, set_name in ipairs({ "conflicting", "working", "staged" }) do
      local set = files[set_name]
      if type(set) == "table" then
        for _, entry in ipairs(set) do
          add(entry)
        end
      end
    end
  end
  return out
end

---Whether an entry has a pane showing the comment's side and scope. A view
---can list one path twice (working and staged in the default view), and only
---the pane whose revision pair matches the comment can show it.
---@param view any
---@param entry any
---@param comment RevoirComment
---@return boolean
local function entry_shows_comment(view, entry, comment)
  local layout = entry.layout
  if type(layout) ~= "table" then
    return false
  end
  local side = comment.side or "new"
  for _, sym in ipairs({ "a", "b", "c", "d" }) do
    local win = layout[sym]
    local file = type(win) == "table" and win.file or nil
    if type(file) == "table" and M.pane_scope(entry, file.rev, view) == comment.scope then
      if comment.line == 0 or M.side_for_symbol(sym) == side then
        return true
      end
    end
  end
  return false
end

---Scope a view shows on `side` for an entry, for the unshowable warning.
---@param view any
---@param entry any
---@param side string
---@return string|nil
local function shown_scope(view, entry, side)
  local layout = entry.layout
  if type(layout) ~= "table" then
    return nil
  end
  for _, sym in ipairs({ "a", "b", "c", "d" }) do
    local win = layout[sym]
    local file = type(win) == "table" and win.file or nil
    if type(file) == "table" and M.side_for_symbol(sym) == side then
      return M.pane_scope(entry, file.rev, view)
    end
  end
  return nil
end

---Jump to a comment: switch to the view that can show it, select its file,
---then move to the line in the matching pane. Selecting a file is async in
---diffview, so placement polls until the pane buffer is displayed.
---@param comment RevoirComment
---@return boolean
function M.jump(comment)
  local root = require("revoir.store").root()
  local fallback_view, fallback_entry
  local target_view, target_entry
  for _, view in ipairs(all_views()) do
    local view_root = M.repo_root(nil, view.tabpage)
    if not root or not view_root or view_root == root then
      for _, entry in ipairs(entries_for_path(view, comment.file)) do
        if not fallback_entry then
          fallback_view, fallback_entry = view, entry
        end
        if entry_shows_comment(view, entry, comment) then
          target_view, target_entry = view, entry
          break
        end
      end
    end
    if target_entry then
      break
    end
  end

  local view = target_view or fallback_view
  local entry = target_entry or fallback_entry
  if not view or not entry then
    return false
  end

  if not target_entry then
    local shown = shown_scope(view, entry, comment.side or "new")
    notify(
      string.format(
        "Comment is in %s; this review shows %s",
        comment.scope or "the working tree",
        shown or "the working tree"
      ),
      vim.log.levels.WARN
    )
  end

  if
    view.tabpage
    and view.tabpage ~= vim.api.nvim_get_current_tabpage()
    and vim.api.nvim_tabpage_is_valid(view.tabpage)
  then
    vim.api.nvim_set_current_tabpage(view.tabpage)
  end

  local selected = false
  if type(view.set_file) == "function" then
    local ok = pcall(view.set_file, view, entry, false, false)
    selected = ok
  end
  if not selected and type(view.set_file_by_path) == "function" then
    pcall(view.set_file_by_path, view, comment.file, false, false)
  end

  local function place(attempt)
    if view.tabpage and not vim.api.nvim_tabpage_is_valid(view.tabpage) then
      return
    end
    local current_entry = entry_of(view)
    local best_win, best_info
    for _, win in ipairs(windows_of(view)) do
      local info = pane_info(view, current_entry, win)
      if info and info.side == (comment.side or "new") then
        if info.scope == comment.scope then
          best_win, best_info = win, info
          break
        end
        if not best_info then
          best_win, best_info = win, info
        end
      end
    end
    if best_win and type(best_win.id) == "number" and vim.api.nvim_win_is_valid(best_win.id) then
      vim.api.nvim_set_current_win(best_win.id)
      local line = math.min(comment.line == 0 and 1 or comment.line, vim.api.nvim_buf_line_count(best_info.bufnr))
      pcall(vim.api.nvim_win_set_cursor, best_win.id, { line, 0 })
      return
    end
    if attempt < 20 then
      vim.defer_fn(function()
        place(attempt + 1)
      end, 25)
    end
  end
  vim.defer_fn(function()
    place(0)
  end, 10)
  return true
end

return M
