local M = { name = "minigit" }

local store = require("revoir.store")

---mini.git `:Git` output buffers are the review surface here. A buffer is
---created per command, named `minigit://<bufnr>/<git command>`, and holds the
---raw CLI output: a unified diff for `:Git diff`, commit patches for
---`:Git log -p` / `:Git show <commit>`, and `git status` text for
---`:Git status`. Positions are derived from that text, like the fugitive
---source derives them from a status buffer: the `@@` header and the sigils
---give the file line and side, the `diff --git` line is the file anchor, and
---the slice is named from the command (`staged`, a rev pair, unscoped for a
---working-tree diff) or, for patches, from the `commit` header above the diff.
---
---Which buffer is which comes from the `MiniGitCommandSplit` event when
---revoir saw the command run, and from the buffer name otherwise (buffers
---mini.git opens itself, like `show_at_cursor`, fire no event). Blame, branch,
---help, and every other subcommand are not review surfaces. File-content
---buffers from `show_diff_source` (`git show <commit>:<path>`) are not
---claimed either: their names carry a colon after the commit.

---@class RevoirMiniGitCtx
---@field kind "diff"|"patch"|"status"
---@field scope? string fixed scope of a diff buffer; patches scope per commit

local SUPPORTED = { diff = true, log = true, show = true, status = true }

---Per-buffer signature of the last render, so a redraw only happens when the
---derived positions changed. See the fugitive source for the longer story.
---@type table<number, string>
local rendered = {}

---@type table<number, boolean>
local attached = {}

---@type table<number, { cwd?: string, subcommand?: string, command?: string[] }>
local meta = {}

---@type table<number, string|false>
local roots = {}

vim.api.nvim_create_autocmd({ "BufFilePost", "BufUnload", "BufWipeout" }, {
  group = vim.api.nvim_create_augroup("revoir_minigit_source", { clear = true }),
  callback = function(ev)
    roots[ev.buf] = nil
    meta[ev.buf] = nil
  end,
})

---Record what a `:Git` command ran. Called from the `MiniGitCommandSplit`
---handler in `init.lua`, whose event data names the subcommand, the full
---command, and the directory it ran in (the repository root).
---@param bufnr number
---@param data { cwd?: string, git_subcommand?: string, git_command?: string[] }
function M._register(bufnr, data)
  meta[bufnr] = { cwd = data.cwd, subcommand = data.git_subcommand, command = data.git_command }
end

---@param rev string
---@return string
local function short_rev(rev)
  if rev:match("^%x+$") and #rev > 7 then
    return rev:sub(1, 7)
  end
  return rev
end

---Options taking a separate value token, so the value is not read as a rev.
local VALUE_OPTS = {
  ["-U"] = true,
  ["--unified"] = true,
  ["-W"] = true,
  ["--function-context"] = true,
  ["--inter-hunk-context"] = true,
  ["--src-prefix"] = true,
  ["--dst-prefix"] = true,
}

---Scope of a `:Git diff` buffer from the arguments after `diff`. The new side
---decides, as in hooks: the index is `staged`, two revs are a `rev:` pair, and
---anything against the working tree (no rev, or one rev) is unscoped. A token
---naming an existing path under `root` ends rev collection: it is a pathspec,
---not a rev, even without `--` (a branch named like an existing path is
---unresolvable either way, as git itself warns).
---@param args string[]
---@param root? string repository root, for pathspec tokens
---@return string|nil
local function diff_scope(args, root)
  local cached = false
  local revs = {}
  local i = 1
  while i <= #args do
    local tok = args[i]
    if not tok then
      break
    end
    if tok == "--" then
      break
    elseif tok == "--cached" or tok == "--staged" then
      cached = true
    elseif VALUE_OPTS[tok] then
      i = i + 1
    elseif tok:sub(1, 1) ~= "-" then
      if root and vim.uv.fs_stat(vim.fs.joinpath(root, tok)) then
        break
      end
      table.insert(revs, tok)
    end
    i = i + 1
  end
  if cached then
    return "staged"
  end
  if #revs > 1 then
    return string.format("rev:%s..%s", short_rev(revs[1]), short_rev(revs[2]))
  end
  if #revs == 1 then
    local lo, sep, hi = revs[1]:match("^(.-)(%.%.%.?)(.+)$")
    if lo ~= "" and hi then
      return string.format("rev:%s%s%s", short_rev(lo), sep, short_rev(hi))
    end
  end
  return nil
end

---Context for a subcommand and the arguments after it, or nil when the
---subcommand is not a review surface.
---@param subcommand string
---@param args string[]
---@param root? string repository root, only read by `diff` scopes
---@return RevoirMiniGitCtx|nil
function M._ctx_for(subcommand, args, root)
  args = args or {}
  if subcommand == "diff" then
    return { kind = "diff", scope = diff_scope(args, root) }
  elseif subcommand == "log" or subcommand == "show" then
    return { kind = "patch" }
  elseif subcommand == "status" then
    return { kind = "status" }
  end
  return nil
end

---@param command string[]|nil full executed command, executable first
---@param subcommand string|nil
---@return string[]
local function args_after(command, subcommand)
  if not command or #command == 0 then
    return {}
  end
  if subcommand then
    for i, tok in ipairs(command) do
      if tok == subcommand then
        local args = {}
        for j = i + 1, #command do
          table.insert(args, command[j])
        end
        return args
      end
    end
  end
  -- An alias was resolved to its subcommand but does not appear in the
  -- command itself: skip the executable and any global options.
  local i = 2
  while i <= #command do
    local tok = command[i]
    if not tok then
      break
    end
    if tok == "-C" or tok == "-c" or tok == "--git-dir" or tok == "--work-tree" or tok == "--namespace" then
      i = i + 2
    elseif tok:sub(1, 1) == "-" then
      i = i + 1
    else
      break
    end
  end
  local args = {}
  for j = i + 1, #command do
    table.insert(args, command[j])
  end
  return args
end

---Subcommand and arguments parsed from a mini.git buffer name, or nil when
---the name is not a supported output buffer.
---@param bufnr number
---@return { subcommand: string, args: string[] }|nil
local function parse_name(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  -- `git show <commit>:<path>` file-content buffers: deferred surface.
  if name:match("^minigit://%d+/.*show %x+~?:") then
    return nil
  end
  local rest = name:match("^minigit://%d+/(.*)$")
  if not rest then
    return nil
  end
  local tokens = {}
  for tok in rest:gmatch("%S+") do
    table.insert(tokens, tok)
  end
  -- The subcommand is the first token, or the second after the executable;
  -- a supported word later in the arguments (a grep pattern, a path) is data.
  for i = 1, math.min(2, #tokens) do
    local tok = tokens[i]
    if tok and SUPPORTED[tok] then
      local args = {}
      for j = i + 1, #tokens do
        table.insert(args, tokens[j])
      end
      return { subcommand = tok, args = args }
    end
  end
  return nil
end

---@param bufnr number
---@return RevoirMiniGitCtx|nil
local function ctx_of(bufnr)
  local root = M.repo_root(bufnr)
  local m = meta[bufnr]
  if m then
    local ctx = M._ctx_for(m.subcommand or "", args_after(m.command, m.subcommand), root)
    if ctx then
      return ctx
    end
  end
  local parsed = parse_name(bufnr)
  if parsed then
    return M._ctx_for(parsed.subcommand, parsed.args, root)
  end
  return nil
end

---A mini.git output buffer for `diff`, `log`, `show`, or `status`.
---@param bufnr number
---@return boolean
function M.matches(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  -- A registered buffer answers from its command alone; the name scan is
  -- the fallback for buffers mini.git opened without an event.
  local m = meta[bufnr]
  if m and m.subcommand then
    return SUPPORTED[m.subcommand] == true
  end
  return parse_name(bufnr) ~= nil
end

---Repository root of a mini.git buffer, resolved once per buffer from the
---directory its command ran in (or the cwd for name-matched buffers).
---@param bufnr? number
---@return string|nil
function M.repo_root(bufnr)
  bufnr = bufnr or 0
  if bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  local cached = roots[bufnr]
  if cached ~= nil then
    return cached or nil
  end
  local cwd = (meta[bufnr] and meta[bufnr].cwd) or vim.fn.getcwd()
  local out = vim.fn.systemlist({ "git", "-C", cwd, "rev-parse", "--show-toplevel" })
  if vim.v.shell_error ~= 0 or not out[1] or out[1] == "" then
    roots[bufnr] = false
    return nil
  end
  roots[bufnr] = out[1]
  return out[1]
end

---Strip a leading `a/`/`b/` and surrounding quotes from a diff path.
---`/dev/null` becomes nil. C-quoted paths lose their quotes and each escape
---drops to the bare character, so non-ASCII names mangle rather than fail.
---@param path string
---@param prefix string `a/` or `b/`
---@return string|nil
local function diff_path(path, prefix)
  if path:sub(1, 1) == '"' and path:sub(#path, #path) == '"' then
    path = path:sub(2, -2):gsub("\\(.)", "%1")
  end
  if path == "/dev/null" then
    return nil
  end
  if path:sub(1, #prefix) == prefix then
    return path:sub(#prefix + 1)
  end
  return path
end

---@param line string a `diff --git` line
---@return string|nil old_path
---@return string|nil new_path
local function parse_diff_git(line)
  local old, new = line:match('^diff %-%-git "(.*)" "(.*)"$')
  if old and new then
    return diff_path(old, "a/"), diff_path(new, "b/")
  end
  old, new = line:match("^diff %-%-git a/(.*) b/(.*)$")
  if old then
    return old, new
  end
  return nil, nil
end

local HUNK_HEADER = "^@@ %-(%d+),?%d* %+(%d+),?%d* @@"

---Walk a unified diff (a `diff` buffer, or the patches inside a `log`/`show`
---buffer). `fn(lnum, pos)` is called for every line; `pos` is nil for lines
---that are not comment targets. Header lines (`index`, `---`, `+++`) are only
---read outside a hunk, so a removed line whose content starts with `-- ` is
---never mistaken for a `---` header; the `diff --git`, `commit`, and `@@`
---checks are safe anywhere because hunk content always carries a sigil.
---@param lines string[]
---@param ctx RevoirMiniGitCtx
---@param fn fun(lnum: number, pos: RevoirPosition|nil)
local function walk_diff(lines, ctx, fn)
  local scope = ctx.scope
  local cur_old, cur_new
  local old, new
  local in_hunk = false

  for i = 1, #lines do
    local line = lines[i]
    local commit_hash = ctx.kind == "patch" and line:match("^commit (%x+)") or nil

    if commit_hash then
      scope, cur_old, cur_new, in_hunk = "commit:" .. short_rev(commit_hash), nil, nil, false
      fn(i, nil)
    elseif line:sub(1, 11) == "diff --git " then
      local git_old, git_new = parse_diff_git(line)
      cur_old, cur_new, in_hunk = git_old, git_new, false
      local anchor ---@type RevoirPosition|nil
      local file = cur_new or cur_old
      if file then
        anchor = { file = file, line = 0, side = "new", scope = scope, at_file_anchor = true }
      end
      fn(i, anchor)
    elseif line:match(HUNK_HEADER) then
      local old_start, new_start = line:match(HUNK_HEADER)
      old, new = tonumber(old_start), tonumber(new_start)
      in_hunk = true
      fn(i, nil)
    elseif in_hunk then
      local sigil = line:sub(1, 1)
      local pos ---@type RevoirPosition|nil
      if sigil == " " then
        local file = cur_new or cur_old
        if file and new then
          pos = { file = file, line = new, side = "new" }
        end
        old, new = old + 1, new + 1
      elseif sigil == "+" then
        local file = cur_new or cur_old
        if file and new then
          pos = { file = file, line = new, side = "new" }
        end
        new = new + 1
      elseif sigil == "-" then
        local file = cur_old or cur_new
        if file and old then
          pos = { file = file, line = old, side = "old" }
        end
        old = old + 1
      elseif sigil == "\\" then
        pos = nil
      else
        in_hunk = false
      end
      if pos and pos.file and pos.line then
        pos.scope = scope
      else
        pos = nil
      end
      fn(i, pos)
    elseif not in_hunk and line:sub(1, 4) == "--- " then
      cur_old = diff_path(line:sub(5), "a/") or cur_old
      fn(i, nil)
    elseif not in_hunk and line:sub(1, 4) == "+++ " then
      cur_new = diff_path(line:sub(5), "b/") or cur_new
      fn(i, nil)
    else
      fn(i, nil)
    end
  end
end

---Walk `git status` output, long and short formats. Long entries sit under
---`Changes to be committed:` / `Changes not staged for commit:` / `Untracked
---files:` headings and are file-level positions in that section's scope;
---short entries carry the scope in their XY codes (both changed keeps the
---staged side, as a short line cannot name two scopes at once).
---@param lines string[]
---@param fn fun(lnum: number, pos: RevoirPosition|nil)
local function walk_status(lines, fn)
  local scope ---@type string|nil

  local long_entry = function(line)
    -- `\tmodified:   src/a.lua`, `\tnew file:   src/a.lua`; hints start `(`.
    local path = line:match("^%s+[%a ]+:%s+(.+)$")
    if not path then
      return nil
    end
    return path:match(" %-> (.+)$") or path
  end

  for i = 1, #lines do
    local line = lines[i]
    local pos ---@type RevoirPosition|nil

    if line:sub(1, 24) == "Changes to be committed:" then
      scope = "staged"
    elseif line:sub(1, 30) == "Changes not staged for commit:" then
      scope = "unstaged"
    elseif line:sub(1, 17) == "Untracked files:" then
      scope = "untracked"
    else
      local x, y, path = line:match("^([MADRCU?! ])([MADRCU?! ]) (.+)$")
      if x and path and (x ~= " " or y ~= " ") then
        local short_scope = (x .. y == "??") and "untracked" or (x ~= " " and "staged" or "unstaged")
        pos = {
          file = path:match(" %-> (.+)$") or path,
          line = 0,
          side = "new",
          scope = short_scope,
          at_file_anchor = true,
        }
      elseif scope then
        local file
        if scope == "untracked" then
          file = line:match("^%s+(%S.*)$")
          if file and file:sub(1, 1) == "(" then
            file = nil
          end
        else
          file = long_entry(line)
        end
        if file then
          pos = { file = file, line = 0, side = "new", scope = scope, at_file_anchor = true }
        end
      end
      if line:sub(1, 1):match("%S") and not x then
        scope = nil
      end
    end

    fn(i, pos)
  end
end

---@param lines string[]
---@param ctx RevoirMiniGitCtx
---@param fn fun(lnum: number, pos: RevoirPosition|nil)
local function walk(lines, ctx, fn)
  if ctx.kind == "status" then
    walk_status(lines, fn)
  else
    walk_diff(lines, ctx, fn)
  end
end

---Derive the file position a mini.git buffer line stands for.
---@param lines string[] buffer lines, 1-indexed
---@param lnum number cursor line
---@param ctx RevoirMiniGitCtx
---@return RevoirPosition|nil
function M.derive(lines, lnum, ctx)
  local found
  walk(lines, ctx, function(i, pos)
    if i == lnum then
      found = pos or false
    end
  end)
  return found or nil
end

---@param bufnr number
---@return RevoirPosition|nil
function M.position(bufnr)
  bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
  local ctx = ctx_of(bufnr)
  if not ctx then
    return nil
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  return M.derive(lines, vim.api.nvim_win_get_cursor(0)[1], ctx)
end

---Map a visual selection to file lines. Every selected row must belong to the
---same file, scope, and side, as in the fugitive source.
---@param start_row number first selected buffer line
---@param end_row number last selected buffer line
---@return { file: string, line: number, end_line: number|nil, side: "old"|"new", scope: string|nil }|nil
function M.range(start_row, end_row)
  local ctx = ctx_of(vim.api.nvim_get_current_buf())
  if not ctx then
    return nil
  end
  local first, last = math.min(start_row, end_row), math.max(start_row, end_row)
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local picked = {}
  walk(lines, ctx, function(lnum, pos)
    if lnum >= first and lnum <= last then
      picked[lnum] = pos or false
    end
  end)

  local file ---@type string|nil
  local scope ---@type string|nil
  local side ---@type "old"|"new"
  local lo ---@type number
  local hi ---@type number
  for lnum = first, last do
    local pos = picked[lnum]
    if not pos or pos.line == 0 then
      return nil
    end
    if not file then
      file, scope, side = pos.file, pos.scope, pos.side
    elseif pos.file ~= file or pos.scope ~= scope or pos.side ~= side then
      return nil
    end
    lo = math.min(lo or pos.line, pos.line)
    hi = math.max(hi or pos.line, pos.line)
  end

  if not file then
    return nil
  end
  return { file = file, line = lo, end_line = hi, side = side, scope = scope }
end

---Comment positions in a mini.git buffer, derived from the buffer text. Same
---run and hidden-count shape as the fugitive source renders.
---@param lines string[]
---@param comments RevoirComment[]
---@param ctx RevoirMiniGitCtx
---@return { comment: RevoirComment, row: number, last_row: number }[] runs
---@return table<number, number> hidden line comments per anchor row (0-based)
---@return table<number, string> anchor rows whose hidden comments are all one
---  non-change kind, mapped to that kind ("question" or "context")
function M.positions(lines, comments, ctx)
  ---@param file string
  ---@param scope string|nil
  ---@return string
  local function key(file, scope)
    return (scope or "") .. "\0" .. file
  end

  local index = {}
  for _, comment in ipairs(comments) do
    local k = key(comment.file, comment.scope)
    index[k] = index[k] or {}
    table.insert(index[k], comment)
  end

  local runs = {}
  local out = {}
  local drawn = {}
  local entry_rows = {}
  local file_rows = {}

  walk(lines, ctx, function(lnum, pos)
    if not pos then
      return
    end
    local row = lnum - 1
    if pos.line == 0 then
      entry_rows[key(pos.file, pos.scope)] = row
      file_rows[pos.file] = file_rows[pos.file] or row
    end

    for _, comment in ipairs(index[key(pos.file, pos.scope)] or {}) do
      if comment.line == 0 then
        if pos.line == 0 then
          table.insert(out, { comment = comment, row = row, last_row = row })
          drawn[comment.id] = true
        end
      elseif
        (comment.side or "new") == pos.side
        and pos.line >= comment.line
        and pos.line <= (comment.end_line or comment.line)
      then
        local spans = runs[comment.id]
        if not spans then
          spans = {}
          runs[comment.id] = spans
        end
        local span = spans[#spans]
        if span and row == span.last_row + 1 then
          span.last_row = row
        else
          span = { comment = comment, row = row, last_row = row }
          table.insert(spans, span)
          table.insert(out, span)
        end
        drawn[comment.id] = true
      end
    end
  end)

  local hidden = {}
  local row_kinds = {}
  local mixed_rows = {}
  for _, comment in ipairs(comments) do
    if comment.line > 0 and not drawn[comment.id] then
      local row = entry_rows[key(comment.file, comment.scope)] or file_rows[comment.file]
      if row then
        hidden[row] = (hidden[row] or 0) + 1
        local kind = comment.kind or "change"
        if row_kinds[row] == nil then
          row_kinds[row] = kind
        elseif row_kinds[row] ~= kind then
          mixed_rows[row] = true
        end
      end
    end
  end
  local hidden_kinds = {}
  for row, kind in pairs(row_kinds) do
    if not mixed_rows[row] and kind ~= "change" then
      hidden_kinds[row] = kind
    end
  end

  return out, hidden, hidden_kinds
end

---@param runs { comment: RevoirComment, row: number, last_row: number }[]
---@param hidden table<number, number>
---@param hidden_kinds? table<number, string>
---@return string
local function signature(runs, hidden, hidden_kinds)
  local parts = {}
  for _, run in ipairs(runs) do
    local kind = store.sign(run.comment)
    table.insert(parts, string.format("%s%s@%d-%d:%s", run.comment.id, kind, run.row, run.last_row, run.comment.text))
  end
  for row, count in pairs(hidden) do
    table.insert(parts, string.format("h%d=%d", row, count))
  end
  for row, kind in pairs(hidden_kinds or {}) do
    table.insert(parts, string.format("k%d=%s", row, kind))
  end
  table.sort(parts)
  return table.concat(parts, ",")
end

---Draw a mini.git buffer's marks.
---@param bufnr number
function M.refresh(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local ctx = ctx_of(bufnr)
  if not ctx then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local runs, hidden, hidden_kinds = M.positions(lines, store.get_all(), ctx)
  rendered[bufnr] = signature(runs, hidden, hidden_kinds)
  require("revoir.marks").render_runs(bufnr, lines, runs, hidden, hidden_kinds)
end

---Redraw only when the derived positions changed.
---@param bufnr number
function M.refresh_if_changed(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local ctx = ctx_of(bufnr)
  if not ctx then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local runs, hidden, hidden_kinds = M.positions(lines, store.get_all(), ctx)
  local key = signature(runs, hidden, hidden_kinds)
  if rendered[bufnr] == key then
    return
  end
  rendered[bufnr] = key
  require("revoir.marks").render_runs(bufnr, lines, runs, hidden, hidden_kinds)
end

---Row (1-based) showing a comment, exact line preferred over the file anchor.
---@param lines string[]
---@param comment RevoirComment
---@param ctx RevoirMiniGitCtx
---@return number|nil
function M.find_row(lines, comment, ctx)
  local entry, any_entry, exact
  walk(lines, ctx, function(lnum, pos)
    if not pos or pos.file ~= comment.file then
      return
    end
    if pos.line == 0 then
      any_entry = any_entry or lnum
      if pos.scope == comment.scope then
        entry = entry or lnum
      end
    elseif
      pos.scope == comment.scope
      and comment.line > 0
      and pos.side == (comment.side or "new")
      and pos.line >= comment.line
      and pos.line <= (comment.end_line or comment.line)
    then
      exact = exact or lnum
    end
  end)
  return exact or entry or any_entry
end

---@param comment RevoirComment
---@return number|nil
function M.row(comment)
  local ctx = ctx_of(vim.api.nvim_get_current_buf())
  if not ctx then
    return nil
  end
  return M.find_row(vim.api.nvim_buf_get_lines(0, 0, -1, false), comment, ctx)
end

---Jump to a comment in a mini.git buffer of the same repository.
---@param comment RevoirComment
---@return boolean
function M.jump(comment)
  local root = require("revoir.store").root()
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and M.matches(bufnr) then
      local same_repo = not root or M.repo_root(bufnr) == root
      if same_repo then
        local ctx = ctx_of(bufnr)
        if ctx then
          local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
          local row = M.find_row(lines, comment, ctx)
          if row then
            local win = vim.fn.bufwinid(bufnr)
            if win ~= -1 then
              vim.api.nvim_set_current_win(win)
            else
              vim.api.nvim_win_set_buf(0, bufnr)
            end
            pcall(vim.api.nvim_win_set_cursor, 0, { row, 0 })
            local pos = M.derive(lines, row, ctx)
            if pos and pos.line == 0 and comment.line > 0 then
              require("revoir.notify").notify("That line is not shown in this mini.git buffer", vim.log.levels.INFO)
            end
            return true
          end
        end
      end
    end
  end
  return false
end

---Keep a mini.git buffer's marks in sync. Output buffers are snapshots, so
---this only matters if the text is rewritten in place; attaching also marks
---the buffer as tracked for tests and health checks.
---@param bufnr number
function M.attach(bufnr)
  if attached[bufnr] then
    return
  end
  attached[bufnr] = true
  rendered[bufnr] = nil

  vim.api.nvim_buf_attach(bufnr, false, {
    on_lines = function()
      vim.schedule(function()
        M.refresh_if_changed(bufnr)
      end)
      return false
    end,
    on_detach = function()
      attached[bufnr] = nil
      rendered[bufnr] = nil
      meta[bufnr] = nil
      roots[bufnr] = nil
    end,
  })
end

---@param bufnr number
---@return boolean
function M.is_attached(bufnr)
  return attached[bufnr] == true
end

return M
