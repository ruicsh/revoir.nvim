local M = {}

local data_dir = vim.fn.stdpath("data") .. "/revoir"

---Store directories from the names this plugin used before. Newest first, so a
---migrated store is never overwritten by an older one.
local legacy_data_dirs = {
  vim.fn.stdpath("data") .. "/revue",
  vim.fn.stdpath("data") .. "/reviewer",
}

---Move comments and history written under an older name into `revoir`. Files
---already in the new directory win, so running twice is harmless and a merge
---never overwrites newer data.
---@param legacy_data_dir string
local function migrate_legacy_dir(legacy_data_dir)
  if vim.fn.isdirectory(legacy_data_dir) == 0 then
    return
  end
  if vim.fn.isdirectory(data_dir) == 0 then
    pcall(vim.uv.fs_rename, legacy_data_dir, data_dir)
    if vim.fn.isdirectory(data_dir) == 1 then
      return
    end
  end
  vim.fn.mkdir(data_dir, "p")
  for _, src in ipairs(vim.fn.glob(legacy_data_dir .. "/*", false, true)) do
    local dst = data_dir .. "/" .. vim.fn.fnamemodify(src, ":t")
    if vim.fn.filereadable(dst) == 0 then
      pcall(vim.uv.fs_rename, src, dst)
    end
  end
  pcall(vim.fn.delete, legacy_data_dir, "d")
end

---Migrate comments and history from every legacy store directory.
local function migrate_legacy_store()
  for _, dir in ipairs(legacy_data_dirs) do
    migrate_legacy_dir(dir)
  end
end

local duration_units = { s = 1, m = 60, h = 3600, d = 86400, w = 604800 }

---Seconds for a duration option, or nil when it is `false` or invalid.
---@param value number|string|false|nil
---@return number|nil
local function duration(value)
  if value == false or value == nil then
    return nil
  end
  if type(value) == "number" then
    return math.max(0, value)
  end
  local amount, unit = value:match("^%s*(%d+)%s*([smhdw])%s*$")
  if not amount then
    return nil
  end
  return tonumber(amount) * duration_units[unit]
end

---History retention for the comment popup. `max_entries = false` removes the
---count cap; `ttl = false` keeps entries forever. A `ttl` string accepts `s`,
---`m`, `h`, `d`, and `w`, or a number of seconds.
local history_defaults = {
  max_entries = 50,
  ttl = "30d",
}

---@type { max_entries: number|false, ttl: number|false|string }
local history_config = vim.deepcopy(history_defaults)

---@param opts? { max_entries?: number|false, ttl?: number|false|string }
function M.setup(opts)
  migrate_legacy_store()
  history_config = vim.tbl_extend("force", vim.deepcopy(history_defaults), opts or {})
  local ttl = history_config.ttl
  -- A typo'd ttl falls back to keeping entries forever, so say so rather than
  -- let the value fail silently.
  if ttl ~= false and ttl ~= nil and type(ttl) ~= "number" and duration(ttl) == nil then
    require("revoir.notify").notify(
      string.format(
        'history.ttl %q is not a duration (use "30d", "12h", or seconds); keeping entries forever',
        tostring(ttl)
      ),
      vim.log.levels.WARN
    )
  end
end

---@class RevoirComment
---@field id string
---@field file string repository-relative path
---@field line number start line; 0 for a file-level comment
---@field end_line? number last line of a multi-line comment; nil for a single line
---@field side "old"|"new"
---@field scope? string source-defined slice the comment belongs to (`staged`,
---  `unstaged`, ...). The same file and line can exist in two scopes with
---  different content, so scope is part of a comment's identity.
---@field text string
---@field kind? "question"|"context" nil is a change the agent must apply;
---  "question" asks for the agent's opinion and must not be applied as a
---  change; "context" is background to use while applying the rest, neither
---  applied as a change nor answered
---@field excerpt? string text of the comment's first line when it was written;
---  nil for a file comment, an old-side line, and a scope with no file to read.
---  `send` compares it against the same slice before sending to catch a line
---  that moved, so the agent never applies a comment to different code.
---@field block? string[] a range's lines when it was written, capped at
---  `quote_limit`; `send` quotes them so the agent can match the whole block.
---@field last_excerpt? string text of a range's last line when it was written;
---  `send` compares it too, so drift at either end is noticed.
---@field head? string short HEAD the comment was written against

---@type table<string, RevoirComment[]>
M.comments = {}

---Tag a question comment carries in lists and payloads, trailing space
---included so callers can interpolate it directly.
M.question_tag = "[question] "

---Tag a context comment carries in lists and payloads, trailing space
---included so callers can interpolate it directly.
M.context_tag = "[context] "

---True when `comment` asks for an opinion instead of directing a change.
---@param comment? RevoirComment
---@return boolean
function M.is_question(comment)
  return comment ~= nil and comment.kind == "question"
end

---True when `comment` is background to use, neither a change nor a question.
---@param comment? RevoirComment
---@return boolean
function M.is_context(comment)
  return comment ~= nil and comment.kind == "context"
end

---The payload tag for a comment's kind, or an empty string for a change.
---@param comment RevoirComment
---@return string
function M.tag(comment)
  if M.is_question(comment) then
    return M.question_tag
  end
  if M.is_context(comment) then
    return M.context_tag
  end
  return ""
end

---Gutter sign for a kind: a change directs, a question asks, and context
---informs. A nil kind is a change.
---@param kind? string
---@return string
function M.kind_sign(kind)
  if kind == "question" then
    return "?"
  end
  if kind == "context" then
    return "i"
  end
  return "●"
end

---Gutter sign for a comment's kind.
---@param comment RevoirComment
---@return string
function M.sign(comment)
  return M.kind_sign(comment.kind)
end

---Highlight group for a kind's sign. A nil kind is a change.
---@param kind? string
---@return string
function M.kind_sign_hl(kind)
  if kind == "question" then
    return "RevoirQuestion"
  end
  if kind == "context" then
    return "RevoirContext"
  end
  return "RevoirComment"
end

---Highlight group for a comment's kind sign.
---@param comment RevoirComment
---@return string
function M.sign_hl(comment)
  return M.kind_sign_hl(comment.kind)
end

---The kind worth storing for `kind`, or nil for a change (the default), so
---stores written before a kind existed stay valid.
---@param kind? string
---@return "question"|"context"|nil
local function stored_kind(kind)
  if kind == "question" or kind == "context" then
    return kind
  end
  return nil
end

local id_counter = 0 ---@type number
local loaded = false
local path_cache = nil ---@type string|false|nil
local repo_root = nil ---@type string|nil git root of the reviewed repository
local repo_branch = nil ---@type string|nil branch the store is currently keyed to
local repo_store_key = nil ---@type string|nil branch, or `detached-<short head>` when detached

---@param args string[]
---@return string|nil
local function git_line(args)
  local out = vim.fn.systemlist(args)
  if vim.v.shell_error ~= 0 then
    return nil
  end
  return out[1]
end

---Current branch of `root`, or nil when detached (git reports `HEAD`) or on
---error. A detached HEAD names no branch; the store keys to the commit instead
---of sharing one `HEAD` store across unrelated detached states.
---@param root string
---@return string|nil
local function branch_of(root)
  local branch = git_line({ "git", "-C", root, "rev-parse", "--abbrev-ref", "HEAD" })
  if not branch or branch == "" or branch == "HEAD" then
    return nil
  end
  return branch
end

---Store filename hash: truncated sha256 of the identity key, so two
---repositories cannot collide into one store the way a short polynomial hash
---eventually would.
---@param str string
---@return string
local function hash(str)
  return vim.fn.sha256(str):sub(1, 16)
end

---The pre-sha256 filename hash, kept only to find and migrate stores written
---under it. Never used for new files.
---@param str string
---@return string
local function legacy_hash(str)
  local h = 0
  for i = 1, #str do
    h = ((h * 31) + string.byte(str, i)) % 2147483647
  end
  return string.format("%x", h)
end

---@param path string
---@return string
local function strip_trailing(path)
  return (path:gsub("/+$", ""))
end

---Root commits already looked up this session, keyed by repository root.
---@type table<string, string>
local project_ids = {}

---Identity that survives a clone or a move: the repository's first commit.
---Two checkouts of one project then share a store instead of keeping one each.
---A repository with no commit yet (or a git error) falls back to its path; the
---fallback is not cached, so the first commit is picked up without a restart.
---@param root string
---@return string
local function project_id(root)
  local cached = project_ids[root]
  if cached then
    return cached
  end
  local id = git_line({ "git", "-C", root, "rev-list", "--max-parents=0", "HEAD" })
  if not id then
    return root
  end
  project_ids[root] = id
  return id
end

---Short HEADs already looked up this session, keyed by repository root.
---`M.head` runs on every comment added; without the cache each one forks git.
---A cached value is trusted only while the on-disk HEAD stamp is unchanged
---(see `head_stamp`), so a commit made outside Neovim is still picked up.
---@type table<string, { head: string|false, stamp: string }>
local head_cache = {}

---Identity of the commit HEAD names, read from `.git` without forking git:
---the HEAD file content plus the mtime of the ref it points at (and of
---`packed-refs`, for packed branches). A commit rewrites the loose ref (or
---HEAD itself when detached), a checkout rewrites HEAD — both change the
---stamp. Nil when the layout is not readable, in which case callers do not
---cache.
---@param root string
---@return string|nil
local function head_stamp(root)
  local dir = root .. "/.git"
  local dotgit_stat = vim.uv.fs_stat(dir)
  if not dotgit_stat then
    return nil
  end
  if dotgit_stat.type == "file" then
    -- A worktree or submodule: `.git` is a file naming the real git dir.
    local dotgit = io.open(dir, "r")
    if not dotgit then
      return nil
    end
    local line = dotgit:read("*l")
    dotgit:close()
    local target = line and line:match("^gitdir:%s*(.+)$")
    if not target then
      return nil
    end
    local absolute = target:sub(1, 1) == "/" or target:match("^%a:[/\\]") ~= nil
    dir = absolute and target or (root .. "/" .. target)
  end
  local head_file = io.open(dir .. "/HEAD", "r")
  if not head_file then
    return nil
  end
  local head_ref = head_file:read("*l") or ""
  head_file:close()
  local parts = { head_ref }
  local ref = head_ref:match("^ref:%s*(.+)$")
  if ref then
    local function stamp_of(path)
      local stat = vim.uv.fs_stat(path)
      return stat and (stat.mtime.sec .. ":" .. stat.mtime.nsec) or "-"
    end
    parts[#parts + 1] = stamp_of(dir .. "/" .. ref)
    parts[#parts + 1] = stamp_of(dir .. "/packed-refs")
  end
  return table.concat(parts, "|")
end

---@param root string
---@return string|nil
local function head_of(root)
  local stamp = head_stamp(root)
  local cached = stamp and head_cache[root]
  if cached and cached.stamp == stamp then
    return cached.head or nil
  end
  local head = git_line({ "git", "-C", root, "rev-parse", "--short", "HEAD" })
  if stamp then
    head_cache[root] = { head = head or false, stamp = stamp }
  end
  return head
end

---Forget cached HEADs. The next lookup re-reads git.
function M.invalidate_git_cache()
  head_cache = {}
end

---Store key segment for `branch`: the branch itself, or `detached-<short
---head>` when detached, so two detached states never share a store. Nil when
---there is no branch and no HEAD to name (a repository with no commits).
---@param root string
---@param branch string|nil
---@return string|nil
local function store_branch(root, branch)
  if branch then
    return branch
  end
  local head = head_of(root)
  return head and ("detached-" .. head) or nil
end

---Point the store at the reviewed repository. The codediff session knows its
---git root even when Neovim's cwd is elsewhere; without this the store would
---key off the cwd's repository and comments would not reload there.
---The branch is part of the store key, so a branch switch in the same repo
---resets the cache instead of leaking comments across branches.
---@param root string|nil
function M.set_repo(root)
  root = root and strip_trailing(root) or nil
  local branch = root and branch_of(root) or nil
  local key = root and store_branch(root, branch) or nil
  if root == repo_root and key == repo_store_key then
    return
  end
  repo_root = root
  repo_branch = branch
  repo_store_key = key
  path_cache = nil
  loaded = false
  M.comments = {}
  id_counter = 0
  -- A rebased root or a new first commit changes the identity; drop the cache
  -- so the next lookup re-derives it instead of keeping a stale one.
  project_ids = {}
  head_cache = {}
end

---Repository root the store is keyed to, resolved from the cwd when the caller
---never set one. `send` needs it to build editor file references.
---@return string|nil
function M.root()
  return repo_root or git_line({ "git", "rev-parse", "--show-toplevel" })
end

---Point the store at `root` and load its comments. The one place a review
---surface keys the store, so the guard against leaving a review in flight is
---not reimplemented per caller.
---@param root string|nil nil keeps the current keying and only loads
---@param opts? { keep_review?: boolean, reset?: boolean } `keep_review` leaves a
---  review already loaded for another repository untouched; `reset` clears the
---  keying when `root` is nil
---@return boolean ready false when `keep_review` kept another repository's review
function M.enter(root, opts)
  opts = opts or {}
  if not root then
    if opts.reset then
      M.set_repo(nil)
    end
    M.load()
    return true
  end
  if opts.keep_review and M.count() > 0 and M.root() ~= root then
    return false
  end
  -- Re-entering a surface is the natural refresh point for HEAD: a commit
  -- made through fugitive or codediff since the last entry must not leave
  -- new comments stamped with the old short HEAD.
  head_cache = {}
  M.set_repo(root)
  M.load()
  return true
end

---Short HEAD of the reviewed repository, or nil outside one. Comments record it
---so the payload names the state the line numbers refer to.
---@return string|nil
function M.head()
  local root = M.root()
  if not root then
    return nil
  end
  return head_of(root)
end

---Branch the store is keyed to, or the current branch of the resolved root.
---@return string|nil
function M.branch()
  local root = M.root()
  if not root then
    return nil
  end
  if root == repo_root and repo_branch then
    return repo_branch
  end
  return branch_of(root)
end

---Most lines of a range kept as its quoted block. A longer range still records
---its last line, so drift is caught at both ends, but the payload quotes only
---the start instead of pasting the whole block.
local quote_limit = 12

---Scopes whose line text can be read back: the working tree, and the index when
---it is a diff's new side. A commit, revision range, conflict stage, and every
---old-side line name content that has no file at this path now, so they carry no
---excerpt and are never checked for drift.
---@param scope string|nil
---@return boolean
function M.readable_scope(scope)
  return scope == nil or scope == "" or scope == "unstaged" or scope == "untracked" or scope == "staged"
end

---All lines of the slice `scope` refers to, or nil when it cannot be read: no
---repository or a file missing from that slice. Line endings are normalized, so
---a CRLF index and a CRLF working tree compare equal.
---@param file string
---@param scope? string
---@return string[]|nil
function M.lines(file, scope)
  local root = M.root()
  if not root then
    return nil
  end
  local out ---@type string[]
  if scope == "staged" then
    out = vim.fn.systemlist({ "git", "-C", root, "show", ":" .. file })
    if vim.v.shell_error ~= 0 then
      return nil
    end
  else
    local handle = io.open(vim.fs.joinpath(root, file), "r")
    if not handle then
      return nil
    end
    out = {}
    for text_line in handle:lines() do
      table.insert(out, text_line)
    end
    handle:close()
  end
  for i, text_line in ipairs(out) do
    out[i] = text_line:gsub("\r$", "")
  end
  return out
end

---Repository root the store is keyed to, resolving the cwd when the caller set
---none. `identity` builds on this; history paths need only the root.
---@return string|nil
local function root_of()
  return repo_root or git_line({ "git", "rev-parse", "--show-toplevel" })
end

---Repository root and branch the store is keyed to, resolving the cwd when the
---caller never set one. The third value is the filename key segment: the
---branch, or `detached-<short head>` when detached.
---@return string|nil root
---@return string|nil branch
---@return string|nil key
local function identity()
  local root = root_of()
  if not root then
    return nil
  end
  local branch, key
  if root == repo_root then
    branch, key = repo_branch, repo_store_key
  else
    branch = branch_of(root)
    key = store_branch(root, branch)
  end
  if not key then
    return nil
  end
  return root, branch, key
end

---@param key string the value the filename hashes: project id or legacy path
---@param branch string
---@return string
local function store_file(key, branch)
  local safe_branch = branch:gsub("[^%w%-_]", "_")
  return string.format("%s/%s-%s.json", data_dir, hash(key), safe_branch)
end

---@param key string
---@param branch string
---@return string
local function legacy_store_file(key, branch)
  local safe_branch = branch:gsub("[^%w%-_]", "_")
  return string.format("%s/%s-%s.json", data_dir, legacy_hash(key), safe_branch)
end

---One store per (repository, branch): comments never leak across branches.
---@return string|nil
local function storage_path()
  if path_cache ~= nil then
    return path_cache or nil
  end
  local root, _, key = identity()
  if not root or not key then
    path_cache = false
    return nil
  end
  pcall(vim.fn.mkdir, data_dir, "p")
  path_cache = store_file(project_id(root), key)
  return path_cache
end

---Store files written under older naming hashes: first the polynomial hash of
---the root commit, then of the repository path (the era before identity moved
---to the root commit). Imported once on load so an upgrade keeps comments.
---@return string[]
local function legacy_storage_paths()
  local root, _, key = identity()
  if not root or not key then
    return {}
  end
  return { legacy_store_file(project_id(root), key), legacy_store_file(root, key) }
end

---Path of the repository-wide history of comment texts. It is not keyed by
---branch: feedback written on one branch is worth reusing on another. The file
---outlives `clear`, so sending or closing a review keeps the history.
---@return string|nil
local function history_path()
  local root = root_of()
  if not root then
    return nil
  end
  return string.format("%s/history-%s.json", data_dir, hash(project_id(root)))
end

---Repository-wide history under older naming hashes, read once on upgrade.
---@return string[]
local function legacy_history_paths()
  local root = root_of()
  if not root then
    return {}
  end
  return {
    string.format("%s/history-%s.json", data_dir, legacy_hash(project_id(root))),
    string.format("%s/history-%s.json", data_dir, legacy_hash(root)),
  }
end

---@param path string
---@param value table
---@return boolean written
local function write_json(path, value)
  pcall(vim.fn.mkdir, vim.fn.fnamemodify(path, ":h"), "p")
  -- Write to a temp file then rename so a crash mid-write cannot corrupt the store.
  local tmp = path .. ".tmp"
  local file = io.open(tmp, "w")
  if not file then
    return false
  end
  local ok = file:write(vim.fn.json_encode(value))
  file:close()
  -- vim.uv rename replaces an existing destination; os.rename refuses to on Windows.
  local renamed = ok and vim.uv.fs_rename(tmp, path)
  if not ok or not renamed then
    pcall(vim.uv.fs_unlink, tmp)
    return false
  end
  return true
end

---@return boolean written
local function persist()
  local path = storage_path()
  if path then
    return write_json(path, M.comments)
  end
  return false
end

---History entries with the time each text was last written. Legacy files kept
---plain strings; those are treated as written now so an upgrade keeps them.
---@return { text: string, at: number }[]
local function load_history()
  local path = history_path()
  if not path then
    return {}
  end
  local imported = false
  if vim.fn.filereadable(path) == 0 then
    for _, legacy in ipairs(legacy_history_paths()) do
      if vim.fn.filereadable(legacy) == 1 then
        path, imported = legacy, true
        break
      end
    end
  end
  if vim.fn.filereadable(path) == 0 then
    return {}
  end
  local file = io.open(path, "r")
  if not file then
    return {}
  end
  local content = file:read("*a")
  file:close()
  local ok, data = pcall(vim.fn.json_decode, content)
  if not ok or type(data) ~= "table" then
    return {}
  end
  local now = os.time()
  local out = {}
  for _, entry in ipairs(data) do
    if type(entry) == "string" and entry ~= "" then
      table.insert(out, { text = entry, at = now })
    elseif type(entry) == "table" and type(entry.text) == "string" and entry.text ~= "" then
      table.insert(out, { text = entry.text, at = tonumber(entry.at) or now })
    end
  end
  local new_path = history_path()
  if imported and new_path then
    if write_json(new_path, out) then
      pcall(vim.uv.fs_rename, path, path .. ".bak")
    end
  end
  return out
end

---True when `entry` is inside the configured time window. A nil `ttl` (the
---`false` option) keeps every entry.
---@param entry { text: string, at: number }
---@param ttl number|nil seconds
---@param now number
---@return boolean
local function fresh(entry, ttl, now)
  return ttl == nil or now - entry.at < ttl
end

---Entries inside the configured `ttl`, newest first and deduplicated. Both the
---read and write paths start here so they can never disagree on what is kept.
---@param now number
---@return { text: string, at: number }[]
local function fresh_entries(now)
  local ttl = duration(history_config.ttl)
  local list, seen = {}, {}
  for _, entry in ipairs(load_history()) do
    if fresh(entry, ttl, now) and not seen[entry.text] then
      seen[entry.text] = true
      table.insert(list, entry)
    end
  end
  return list
end

---Drop the oldest entries (the tail) until `list` fits `max_entries`. A nil or
---non-positive cap keeps the whole list.
---@param list { text: string, at: number }[]
---@return { text: string, at: number }[]
local function capped(list)
  local max_entries = history_config.max_entries
  if type(max_entries) == "number" and max_entries > 0 then
    while #list > max_entries do
      table.remove(list)
    end
  end
  return list
end

---Past comment texts, newest first and deduplicated, with expired entries and
---anything past the count cap dropped. Uses the repository the store is keyed
---to, so a review surface opened outside a repo has no history.
---@return string[]
function M.history()
  local out = {}
  for _, entry in ipairs(capped(fresh_entries(os.time()))) do
    table.insert(out, entry.text)
  end
  return out
end

---Move `text` to the front of the history, dropping an older copy, expired
---entries, and anything past the configured cap. Called for every new and
---edited comment, not only on send, so the history is ready next popup.
---@param text string
local function remember(text)
  local trimmed = text:gsub("%s+$", "")
  if trimmed == "" then
    return
  end
  local now = os.time()
  local list = {}
  for _, entry in ipairs(fresh_entries(now)) do
    if entry.text ~= trimmed then
      table.insert(list, entry)
    end
  end
  table.insert(list, 1, { text = trimmed, at = now })

  local path = history_path()
  if path then
    write_json(path, capped(list))
  end
end

---Load comments from disk, once per store lifetime.
function M.load()
  if loaded then
    return
  end
  loaded = true

  local path = storage_path()
  if not path then
    return
  end
  local imported = false
  if vim.fn.filereadable(path) == 0 then
    for _, legacy in ipairs(legacy_storage_paths()) do
      if vim.fn.filereadable(legacy) == 1 then
        path, imported = legacy, true
        break
      end
    end
  end
  if vim.fn.filereadable(path) == 0 then
    return
  end
  local file = io.open(path, "r")
  if not file then
    return
  end
  local content = file:read("*a")
  file:close()
  if not content or content == "" then
    return
  end

  local ok, data = pcall(vim.fn.json_decode, content)
  if not ok or type(data) ~= "table" then
    return
  end
  M.comments = data

  for _, list in pairs(M.comments) do
    for _, comment in ipairs(list) do
      local n = tonumber(comment.id and comment.id:match("_(%d+)$") or "")
      if n and n > id_counter then
        id_counter = n
      end
    end
  end
  if imported then
    if persist() then
      pcall(vim.uv.fs_rename, path, path .. ".bak")
    end
  end
end

---@param file string
---@param line number
---@param text string
---@param side? "old"|"new"
---@param end_line? number last line of a multi-line comment; nil for a single line
---@param scope? string source-defined slice the comment belongs to
---@param kind? "question"|"context"|"change" "question" asks for an opinion
---  and "context" is background only; anything else is a change. Only a
---  question or context kind is stored, so existing stores stay valid.
---@return RevoirComment
function M.add(file, line, text, side, end_line, scope, kind)
  M.comments[file] = M.comments[file] or {}
  id_counter = id_counter + 1
  local comment = {
    id = string.format("c_%d_%d", os.time(), id_counter),
    file = file,
    line = line,
    end_line = end_line and end_line > line and end_line or nil,
    side = side or "new",
    scope = scope,
    text = text,
    kind = stored_kind(kind),
  }
  -- Capture the anchor now: only a new-side line over the working tree or the
  -- index can be read back later. A range records its first and last line, so
  -- drift at either end is noticed, and the lines the payload quotes.
  if line > 0 and comment.side == "new" and M.readable_scope(scope) then
    local lines = M.lines(file, scope)
    if lines then
      comment.excerpt = lines[line]
      if comment.end_line then
        comment.last_excerpt = lines[comment.end_line]
        comment.block = {}
        for i = line, math.min(comment.end_line, line + quote_limit - 1) do
          table.insert(comment.block, lines[i] or "")
        end
      end
    end
  end
  comment.head = M.head()
  table.insert(M.comments[file], comment)
  remember(text)
  persist()
  return comment
end

---@param file string
---@param side? "old"|"new"
---@param scope? string source-defined slice; nil matches only unscoped comments
---@return RevoirComment[]
function M.get_for_file(file, side, scope)
  side = side or "new"
  local out = {}
  for _, comment in ipairs(M.comments[file] or {}) do
    if (comment.line == 0 or (comment.side or "new") == side) and comment.scope == scope then
      table.insert(out, comment)
    end
  end
  return out
end

---@param file string
---@param scope? string source-defined slice; nil matches only unscoped comments
---@return RevoirComment|nil
function M.get_file_comment(file, scope)
  for _, comment in ipairs(M.comments[file] or {}) do
    if comment.line == 0 and comment.scope == scope then
      return comment
    end
  end
  return nil
end

---Comment covering `line`, a multi-line comment included. That makes edit and
---delete work on any line of the range. `scope` is part of the identity: the
---same file line staged and unstaged are two different comments.
---@param file string
---@param line number
---@param side? "old"|"new"
---@param scope? string source-defined slice; nil matches only unscoped comments
---@return RevoirComment|nil
function M.get_at_line(file, line, side, scope)
  for _, comment in ipairs(M.comments[file] or {}) do
    if
      (comment.side or "new") == (side or "new")
      and comment.scope == scope
      and line >= comment.line
      and line <= (comment.end_line or comment.line)
    then
      return comment
    end
  end
  return nil
end

---Move comments to new line numbers. A normal-buffer anchor report is one
---batch, so the store is written once. A range can report both ends; when only
---the start is given its span is kept.
---@param positions table<string, number|{ line: number, end_line?: number }>
---@return boolean changed
function M.update_lines(positions)
  local changed = false
  for _, list in pairs(M.comments) do
    for _, comment in ipairs(list) do
      local pos = positions[comment.id]
      if pos ~= nil then
        local line ---@type number|nil
        if type(pos) == "table" then
          line = pos.line
        else
          line = pos
        end
        local last = type(pos) == "table" and pos.end_line or nil
        if type(line) ~= "number" then
          line = nil
        end
        if line and line ~= comment.line then
          local span = comment.end_line and (comment.end_line - comment.line) or 0
          comment.line = line
          if last and last > line then
            comment.end_line = last
          elseif span > 0 then
            comment.end_line = line + span
          end
          changed = true
        elseif last and last > comment.line and last ~= comment.end_line then
          comment.end_line = last
          changed = true
        end
      end
    end
  end
  if changed then
    persist()
  end
  return changed
end

---@param id string
---@param text string
---@param kind? "question"|"context"|"change" nil keeps the comment's kind;
---  "question" or "context" sets that kind, anything else makes it a change again
---@return boolean
function M.update(id, text, kind)
  for _, list in pairs(M.comments) do
    for _, comment in ipairs(list) do
      if comment.id == id then
        comment.text = text
        if kind ~= nil then
          comment.kind = stored_kind(kind)
        end
        remember(text)
        persist()
        return true
      end
    end
  end
  return false
end

---@param id string
---@return boolean
function M.delete(id)
  for file, list in pairs(M.comments) do
    for i, comment in ipairs(list) do
      if comment.id == id then
        table.remove(list, i)
        if #list == 0 then
          M.comments[file] = nil
        end
        persist()
        return true
      end
    end
  end
  return false
end

---Delete several comments in one pass. A send is a snapshot, so its completion
---removes exactly the ids it sent and keeps anything written in the meantime.
---Writes once, or removes the store file when nothing is left, as `clear` does.
---@param ids table<string, boolean>
---@return number removed
function M.delete_many(ids)
  local removed = 0
  for file, list in pairs(M.comments) do
    for i = #list, 1, -1 do
      if ids[list[i].id] then
        table.remove(list, i)
        removed = removed + 1
      end
    end
    if #list == 0 then
      M.comments[file] = nil
    end
  end
  if removed == 0 then
    return 0
  end
  if next(M.comments) == nil then
    M.clear()
  else
    persist()
  end
  return removed
end

---@return RevoirComment[]
function M.get_all()
  local all = {}
  for _, list in pairs(M.comments) do
    for _, comment in ipairs(list) do
      table.insert(all, comment)
    end
  end
  table.sort(all, function(a, b)
    if a.file ~= b.file then
      return a.file < b.file
    end
    return a.line < b.line
  end)
  return all
end

---@return number
function M.count()
  local count = 0
  for _, list in pairs(M.comments) do
    count = count + #list
  end
  return count
end

---Remove this repository's store files for branches that no longer exist
---(deleted or renamed), and detached stores whose commit is gone. Stores of
---other repositories and of live branches are never touched: the filename
---hash identifies the repository, and only hashes naming this one are
---considered. The current store is always kept.
---@return number removed
function M.prune()
  local root, _, key = identity()
  if not root then
    return 0
  end
  local branches = {}
  local out = vim.fn.systemlist({ "git", "-C", root, "for-each-ref", "--format=%(refname:short)", "refs/heads" })
  if vim.v.shell_error ~= 0 then
    return 0
  end
  for _, branch in ipairs(out) do
    branches[branch] = true
  end
  local project = project_id(root)
  local prefixes = { hash(project), legacy_hash(project), legacy_hash(root) }
  local removed = 0
  for _, prefix in ipairs(prefixes) do
    for _, path in ipairs(vim.fn.glob(string.format("%s/%s-*.json", data_dir, prefix), false, true)) do
      local branch = vim.fn.fnamemodify(path, ":t"):match("^" .. vim.pesc(prefix) .. "%-(.*)%.json$")
      if branch and branch ~= key and not branches[branch] then
        -- A detached store names a commit; keep it while the commit resolves.
        local short = branch:match("^detached%-(%x+)$")
        local keep = short ~= nil
          and git_line({ "git", "-C", root, "rev-parse", "--verify", "--quiet", short .. "^{commit}" }) ~= nil
        if not keep and vim.fn.delete(path) == 0 then
          removed = removed + 1
        end
      end
    end
  end
  return removed
end

---Clear all stored comments, removing the store file.
function M.clear()
  local path = storage_path()
  if path then
    os.remove(path)
  end
  M.comments = {}
  id_counter = 0
  loaded = false
end

return M
