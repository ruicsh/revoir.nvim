local M = {}

local hooks = require("revoir.hooks")
local store = require("revoir.store")
local marks = require("revoir.marks")
local send = require("revoir.send")
local popup = require("revoir.popup")
local reference = require("revoir.reference")
local notify = require("revoir.notify")

local initialized = false
---Pending redraw after a window resize, coalescing the burst of events a drag
---emits.
local resize_timer
---Tabpage whose codediff session is already prepared. The BufEnter retry skips
---it so moving between panes does not re-run `_check_session` (syntax setup and
---a full marks redraw) on every switch.
---@type number|nil
local prepared_tabpage
---Tabpage whose diffview view is already entered (store keyed to its repo).
---The BufEnter retry skips re-entering it on every pane switch, refreshing
---marks only.
---@type number|nil
local prepared_diffview_tabpage

---Session checks used to fire on a fixed 100ms timer and hope codediff had
---finished building its panes; on a slow session they simply missed, leaving
---no marks and no message. Checks now retry every 50ms (bounded) until the
---session's panes exist, and warn once if the lifecycle API has changed shape
---— the failure `:checkhealth revoir` exists to name, surfaced at runtime
---instead of swallowed by `pcall`.
local session_retry_delay = 50
local session_retry_attempts = 20
local shape_warned = false

---@param msg string
local function warn_shape(msg)
  if shape_warned then
    return
  end
  shape_warned = true
  notify.notify(msg, vim.log.levels.WARN)
end

---State of the codediff session on `tabpage`: `ready` when its panes exist,
---`retry` while they are still building, `absent` when there is no session
---(or no codediff at all) to wait for.
---@param tabpage number
---@return "ready"|"retry"|"absent"
local function session_state(tabpage)
  local ok, lifecycle = pcall(require, "codediff.ui.lifecycle")
  if not ok or type(lifecycle) ~= "table" then
    return "absent"
  end
  if type(lifecycle.get_session) ~= "function" then
    warn_shape("codediff.ui.lifecycle.get_session() is missing (API changed); see :checkhealth revoir")
    return "absent"
  end
  local ok_session, session = pcall(lifecycle.get_session, tabpage)
  if not ok_session or not session then
    return "absent"
  end
  for _, name in ipairs({ "get_buffers", "get_paths", "get_windows", "get_git_context" }) do
    if type(lifecycle[name]) ~= "function" then
      warn_shape(string.format("codediff.ui.lifecycle.%s() is missing (API changed); see :checkhealth revoir", name))
      return "absent"
    end
  end
  local ok_buffers, orig_buf, mod_buf = pcall(lifecycle.get_buffers, tabpage)
  if
    ok_buffers
    and ((orig_buf and vim.api.nvim_buf_is_valid(orig_buf)) or (mod_buf and vim.api.nvim_buf_is_valid(mod_buf)))
  then
    return "ready"
  end
  return "retry"
end

---Run `run` once the session on `tabpage` is ready, retrying while its panes
---build. On budget expiry runs once anyway (best effort) after warning, so a
---session that never materializes degrades visibly instead of silently.
---@param tabpage number
---@param run fun()
local function run_when_session_ready(tabpage, run)
  local attempt = 0
  local function try()
    local state = session_state(tabpage)
    if state == "ready" then
      shape_warned = false
      run()
      return
    end
    if state == "absent" then
      return
    end
    if attempt >= session_retry_attempts then
      warn_shape("codediff session found, but its panes never became ready; see :checkhealth revoir")
      run()
      return
    end
    attempt = attempt + 1
    vim.defer_fn(function()
      if vim.api.nvim_tabpage_is_valid(tabpage) then
        try()
      end
    end, session_retry_delay)
  end
  try()
end

---Collect names in `tbl` that `allowed` does not list, dotted with `prefix`,
---so a typo'd option warns by name instead of being silently ignored.
---@param tbl any
---@param allowed table<string, boolean>
---@param prefix string
---@param out string[]
local function collect_unknown(tbl, allowed, prefix, out)
  if type(tbl) ~= "table" then
    return
  end
  for key in pairs(tbl) do
    if not allowed[key] then
      table.insert(out, prefix .. tostring(key))
    end
  end
end

---Attach revoir to codediff sessions, diffview views, fugitive status buffers, and mini.git output buffers.
---@param opts? { sidekick?: { tool?: string }, send?: RevoirSendOpts, keys?: RevoirPopupKeysOpt, history?: { max_entries?: number|false, ttl?: number|false|string }, reference?: fun(cb: fun(file: string|nil))|false, silent?: boolean, focus_modified_pane?: boolean } `sidekick.tool` is the sidekick tool that receives sent comments; nil keeps sidekick's current tool. `send.extra` adds to the payload header, and `send.sink` replaces sidekick with a function that receives the markdown. `keys` overrides the comment popup keys. `history` sets how many past comment texts the popup keeps and for how long. `reference` replaces the `vim.ui.select` file picker used by the popup's reference key; it calls `cb` with a repository-relative file path, or nil when cancelled. Set it to `false` to turn the action off. `silent` mutes info and warning messages; errors still show.
function M.setup(opts)
  -- plugin/revoir.lua calls setup() with no opts after the user's config has
  -- already called setup(opts); skip it so the user's config is not reset.
  if opts == nil and initialized then
    return
  end

  notify.setup(opts)

  if opts then
    local unknown = {}
    collect_unknown(opts, {
      sidekick = true,
      send = true,
      keys = true,
      history = true,
      reference = true,
      silent = true,
      focus_modified_pane = true,
    }, "", unknown)
    collect_unknown(opts.sidekick, { tool = true }, "sidekick.", unknown)
    collect_unknown(opts.send, { extra = true, sink = true }, "send.", unknown)
    collect_unknown(opts.history, { max_entries = true, ttl = true }, "history.", unknown)
    table.sort(unknown)
    if #unknown > 0 then
      notify.notify("Unknown revoir option(s): " .. table.concat(unknown, ", "), vim.log.levels.WARN)
    end
    if opts.focus_modified_pane ~= nil and type(opts.focus_modified_pane) ~= "boolean" then
      notify.notify(
        string.format("revoir option focus_modified_pane must be a boolean, got %s", type(opts.focus_modified_pane)),
        vim.log.levels.WARN
      )
    end
  end

  hooks.setup({ focus_modified_pane = opts and opts.focus_modified_pane })
  send.setup({
    tool = opts and opts.sidekick and opts.sidekick.tool,
    extra = opts and opts.send and opts.send.extra,
    sink = opts and opts.send and opts.send.sink,
  })
  popup.setup(opts and opts.keys)
  reference.setup(opts and opts.reference)
  store.setup(opts and opts.history)

  if initialized then
    return
  end

  vim.api.nvim_set_hl(0, "RevoirComment", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "RevoirQuestion", { link = "Question", default = true })
  vim.api.nvim_set_hl(0, "RevoirContext", { link = "Identifier", default = true })
  vim.api.nvim_set_hl(0, "RevoirRange", { link = "Visual", default = true })
  vim.api.nvim_set_hl(0, "RevoirReference", { link = "Identifier", default = true })
  vim.api.nvim_set_hl(0, "RevoirDim", { link = "Comment", default = true })

  local augroup = vim.api.nvim_create_augroup("revoir", { clear = true })

  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "CodeDiffOpen",
    callback = function()
      local tabpage = vim.api.nvim_get_current_tabpage()
      run_when_session_ready(tabpage, function()
        M._check_session(tabpage)
      end)
    end,
  })

  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "CodeDiffFileSelect",
    callback = function()
      local tabpage = vim.api.nvim_get_current_tabpage()
      run_when_session_ready(tabpage, function()
        M._on_file_select(tabpage)
      end)
    end,
  })

  vim.api.nvim_create_autocmd("TabEnter", {
    group = augroup,
    callback = function()
      local tabpage = vim.api.nvim_get_current_tabpage()
      run_when_session_ready(tabpage, function()
        M._check_session(tabpage)
      end)
    end,
  })

  -- Entering a session pane before it is prepared retries the check, but
  -- only until the session is prepared: a pane switch must not redo it. The
  -- runner stops silently on tabs with no session.
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWinEnter" }, {
    group = augroup,
    callback = function()
      local tabpage = vim.api.nvim_get_current_tabpage()
      if prepared_tabpage == tabpage then
        return
      end
      vim.schedule(function()
        run_when_session_ready(tabpage, function()
          M._check_session(tabpage)
        end)
      end)
    end,
  })

  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "CodeDiffVirtualFileLoaded",
    callback = function()
      local tabpage = vim.api.nvim_get_current_tabpage()
      vim.schedule(function()
        run_when_session_ready(tabpage, function()
          M._check_session(tabpage)
        end)
      end)
    end,
  })

  -- Diffview views are tab-scoped like codediff sessions. `DiffviewViewOpened`
  -- and `DiffviewViewEnter` key the store to the view's repository and draw
  -- marks; a pane buffer entering a window redraws them for the file now on
  -- show, which is how cycling files in the panel reaches revoir (there is no
  -- file-change event of its own).
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = { "DiffviewViewOpened", "DiffviewViewEnter" },
    callback = function()
      local tabpage = vim.api.nvim_get_current_tabpage()
      vim.schedule(function()
        M._check_diffview(tabpage)
      end)
    end,
  })

  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = { "DiffviewDiffBufWinEnter", "DiffviewDiffBufRead" },
    callback = function()
      vim.schedule(function()
        local ok, diffview = pcall(require, "revoir.sources.diffview")
        if ok then
          diffview.refresh(0)
        end
      end)
    end,
  })

  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "DiffviewViewClosed",
    callback = function()
      prepared_diffview_tabpage = nil
    end,
  })

  -- A pane buffer can start showing a new file without diffview emitting
  -- either event above while the layout is reused, so BufEnter retries the
  -- check for the tab until its view is entered.
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWinEnter" }, {
    group = augroup,
    callback = function(ev)
      vim.schedule(function()
        local ok, diffview = pcall(require, "revoir.sources.diffview")
        if ok and diffview.matches(ev.buf) then
          M._check_diffview(vim.api.nvim_get_current_tabpage())
        end
      end)
    end,
  })

  vim.api.nvim_create_autocmd("TabClosed", {
    group = augroup,
    callback = function()
      prepared_tabpage = nil
      prepared_diffview_tabpage = nil
      shape_warned = false
      hooks.on_tab_closed()
    end,
  })

  -- A comment box fixes its line breaks when it is drawn, so a pane that gets
  -- narrower (terminal resize, split, explorer toggled) must redraw to re-wrap.
  vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = augroup,
    callback = function()
      if resize_timer then
        resize_timer:stop()
        resize_timer:close()
      end
      resize_timer = vim.defer_fn(function()
        resize_timer = nil
        -- Only the session's own tab knows the pane widths; redrawing from
        -- another tab would wrap a shared file to that window instead.
        local ok, lifecycle = pcall(require, "codediff.ui.lifecycle")
        if ok and lifecycle.get_session(vim.api.nvim_get_current_tabpage()) then
          marks.refresh(hooks.current_scope())
        end
        local ok_fugitive, fugitive = pcall(require, "revoir.sources.fugitive")
        local ok_minigit, minigit = pcall(require, "revoir.sources.minigit")
        -- Only status buffers visible in this tab: a background one would be
        -- wrapped to this tab's width and then corrected on BufWinEnter.
        local seen = {}
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local bufnr = vim.api.nvim_win_get_buf(win)
          if not seen[bufnr] and ok_fugitive and fugitive.matches(bufnr) then
            seen[bufnr] = true
            fugitive.refresh(bufnr)
          elseif not seen[bufnr] and ok_minigit and minigit.matches(bufnr) then
            seen[bufnr] = true
            minigit.refresh(bufnr)
          end
        end
        -- Diffview panes likewise re-wrap to this tab's pane widths, and only
        -- from the view's own tab.
        local ok_diffview, diffview = pcall(require, "revoir.sources.diffview")
        if ok_diffview then
          for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            if diffview.matches(vim.api.nvim_win_get_buf(win)) then
              diffview.refresh(0)
              break
            end
          end
        end
      end, 50)
    end,
  })

  -- A status buffer re-wrapped while it sat in another tab needs its own pane
  -- width again when it is shown.
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = augroup,
    callback = function(ev)
      local ok, fugitive = pcall(require, "revoir.sources.fugitive")
      if ok and fugitive.matches(ev.buf) then
        fugitive.refresh(ev.buf)
      end
      local ok_mg, minigit = pcall(require, "revoir.sources.minigit")
      if ok_mg and minigit.matches(ev.buf) then
        minigit.refresh(ev.buf)
      end
    end,
  })

  -- Any normal file in the repository is a note surface: `:Revoir note` records a
  -- comment on its cursor line, and a buffer that already has notes draws them.
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile", "BufWinEnter" }, {
    group = augroup,
    callback = function(ev)
      vim.schedule(function()
        M._attach_buffer(ev.buf)
      end)
    end,
  })

  -- fugitive's status buffer (`:Git`) is a review surface of its own: it lists
  -- the changed files and expands their real diff in place.
  vim.api.nvim_create_autocmd("FileType", {
    group = augroup,
    pattern = "fugitive",
    callback = function(ev)
      vim.schedule(function()
        M._attach_fugitive(ev.buf)
      end)
    end,
  })

  -- Fugitive rebuilds the status buffer when the index changes and after a
  -- write; re-derive positions afterwards.
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = { "FugitiveIndex", "FugitiveChanged" },
    callback = function()
      local bufnr = vim.api.nvim_get_current_buf()
      vim.schedule(function()
        M._attach_fugitive(bufnr)
      end)
    end,
  })

  -- mini.git shows each `:Git` command's raw output in its own split buffer
  -- and reports which command ran on `MiniGitCommandSplit`. A buffer mini.git
  -- opens without that event (its history helpers) is caught by name on
  -- entry instead.
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "MiniGitCommandSplit",
    callback = function(ev)
      local data = ev.data or {}
      if data.win_stdout and vim.api.nvim_win_is_valid(data.win_stdout) then
        local bufnr = vim.api.nvim_win_get_buf(data.win_stdout)
        vim.schedule(function()
          M._attach_minigit(bufnr, data)
        end)
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "BufEnter", "BufWinEnter" }, {
    group = augroup,
    callback = function(ev)
      local ok, minigit = pcall(require, "revoir.sources.minigit")
      if ok and minigit.matches(ev.buf) then
        vim.schedule(function()
          M._attach_minigit(ev.buf)
        end)
      end
    end,
  })

  vim.api.nvim_create_user_command("Revoir", function(args)
    local range = args.range > 0 and { args.line1, args.line2 } or nil
    M._command(args.fargs, range)
  end, {
    nargs = "+",
    range = true,
    desc = "Add, edit, delete, list, navigate, preview, send, close, or clear review comments",
    complete = function(arglead)
      return vim.tbl_filter(function(name)
        return name:find("^" .. vim.pesc(arglead)) ~= nil
      end, {
        "note",
        "ask",
        "file",
        "edit",
        "delete",
        "list",
        "next",
        "prev",
        "preview",
        "send",
        "prune",
        "close",
        "clear",
      })
    end,
  })

  initialized = true
end

---Subcommand table: adding one does not grow another conditional in the
---dispatcher. Handlers run at call time so `M.clear` and `comments` can be
---defined after this table.
---@type table<string, fun(range?: number[])>
local subcommands = {
  note = function(range)
    require("revoir.comments").note(range and range[1], range and range[2])
  end,
  ask = function(range)
    require("revoir.comments").ask(range and range[1], range and range[2])
  end,
  file = function()
    require("revoir.comments").file_comment()
  end,
  edit = function()
    require("revoir.comments").edit_at_cursor()
  end,
  delete = function()
    require("revoir.comments").delete_at_cursor()
  end,
  list = function()
    require("revoir.comments").list()
  end,
  next = function()
    require("revoir.comments").goto_next()
  end,
  prev = function()
    require("revoir.comments").goto_prev()
  end,
  preview = function()
    require("revoir.preview").open()
  end,
  send = function()
    send.to_sidekick()
  end,
  prune = function()
    local removed = store.prune()
    if removed > 0 then
      notify.notify(string.format("Pruned %d stale revoir store(s)", removed), vim.log.levels.INFO)
    else
      notify.notify("No stale revoir stores to prune", vim.log.levels.INFO)
    end
  end,
  close = function()
    M.close()
  end,
  clear = function()
    M.clear()
  end,
}

---Run a `:Revoir` subcommand. The user command forwards its args here, so the
---dispatch is callable without registering the command.
---@param fargs string[]
---@param range? number[] explicit `:Revoir note` line range as `{ first, last }`
function M._command(fargs, range)
  local run = subcommands[fargs[1]]
  if run then
    run(range)
    return
  end
  notify.notify(
    string.format(
      "Unknown :Revoir subcommand %q; use :Revoir note, ask, file, edit, delete, list, next, prev, preview, send, prune, close, or clear",
      fargs[1] or ""
    ),
    vim.log.levels.WARN
  )
end

---Attach revoir to a fugitive status buffer and key the store to its repo.
---@param bufnr number
function M._attach_fugitive(bufnr)
  local ok, fugitive = pcall(require, "revoir.sources.fugitive")
  if not ok or not bufnr or not fugitive.matches(bufnr) then
    return
  end
  store.enter(fugitive.repo_root(bufnr))
  fugitive.attach(bufnr)
  fugitive.refresh(bufnr)
end

---Attach revoir to a mini.git output buffer and key the store to its repo.
---@param bufnr number
---@param data? { cwd?: string, git_subcommand?: string, git_command?: string[] } event data when the buffer came from `:Git`
function M._attach_minigit(bufnr, data)
  local ok, minigit = pcall(require, "revoir.sources.minigit")
  if not ok or not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if data then
    minigit._register(bufnr, data)
  end
  if not minigit.matches(bufnr) then
    return
  end
  -- The BufEnter fallback reaches here on every entry into the buffer;
  -- re-entering the store (reload plus HEAD refresh) is only for the first
  -- attach, as with the prepared diffview guard.
  if not minigit.is_attached(bufnr) then
    store.enter(minigit.repo_root(bufnr))
  end
  minigit.attach(bufnr)
  minigit.refresh(bufnr)
end

---Attach note tracking to a normal file buffer and key the store to its repo.
---@param bufnr number
function M._attach_buffer(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local ok, sources = pcall(require, "revoir.sources")
  if not ok then
    return
  end
  local source = sources.resolve(bufnr)
  if not source or not source.note_surface then
    return
  end
  local root = source.repo_root(bufnr)
  if not root then
    return
  end
  -- Opening a file in another repository must not clear a review in flight.
  -- When that review is sent or closed its comments are gone, and the next
  -- visit attaches this buffer normally.
  if not store.enter(root, { keep_review = true }) then
    return
  end
  source.attach(bufnr)
end

---Enter the codediff session on `tabpage` (default: the current tab), keying
---the store to its repo and preparing its panes.
---@param tabpage? number
function M._check_session(tabpage)
  local ok, lifecycle = pcall(require, "codediff.ui.lifecycle")
  if not ok then
    return
  end
  ---@type number
  local id = tabpage or vim.api.nvim_get_current_tabpage()
  if not lifecycle.get_session(id) then
    return
  end
  local git_ctx = lifecycle.get_git_context(id)
  store.enter(git_ctx and git_ctx.git_root, { reset = true })
  hooks.on_session_created(id)
  prepared_tabpage = id
end

---Handle codediff switching files: re-key the store and refresh marks for
---the new file.
---@param tabpage? number
function M._on_file_select(tabpage)
  local ok, lifecycle = pcall(require, "codediff.ui.lifecycle")
  if not ok then
    return
  end
  ---@type number
  local id = tabpage or vim.api.nvim_get_current_tabpage()
  if not lifecycle.get_session(id) then
    return
  end
  local git_ctx = lifecycle.get_git_context(id)
  store.enter(git_ctx and git_ctx.git_root, { reset = true })
  hooks.on_file_changed(id)
end

---Enter the diffview view on `tabpage` (default: the current tab), keying the
---store to its repository and drawing its panes' marks. Re-entering an
---already entered tab only redraws, so a pane switch does not reload the
---store on every file change.
---@param tabpage? number
function M._check_diffview(tabpage)
  local ok, diffview = pcall(require, "revoir.sources.diffview")
  if not ok then
    return
  end
  ---@type number
  local id = tabpage or vim.api.nvim_get_current_tabpage()
  if prepared_diffview_tabpage == id then
    diffview.refresh(0)
    return
  end
  local root = diffview.repo_root(nil, id)
  if not root then
    return
  end
  store.enter(root, { reset = true })
  prepared_diffview_tabpage = id
  diffview.refresh(0)
end

---Discard every comment for the current branch without sending. The review
---surface stays open; `:Revoir close` also closes a codediff or diffview tab.
function M.clear()
  local ok, sources = pcall(require, "revoir.sources")
  local source = ok and sources.resolve() or nil
  if source and source.repo_root then
    local root = source.repo_root(vim.api.nvim_get_current_buf())
    if root then
      -- Clear the repository of the buffer in view, not whichever review was
      -- loaded last. An in-flight review in another repository stays on disk
      -- until its own buffer runs clear.
      store.enter(root)
    end
  end
  local count = store.count()
  store.clear()
  marks.clear_all()
  if count > 0 then
    local noun = count == 1 and "comment" or "comments"
    notify.notify(string.format("Cleared %d %s", count, noun), vim.log.levels.INFO)
  else
    notify.notify("No comments to clear", vim.log.levels.INFO)
  end
end

---Close the review: drop every comment for this branch and close the tab. A
---fugitive status buffer is not a tab of its own, so only its marks are cleared.
function M.close()
  local bufnr = vim.api.nvim_get_current_buf()
  local codediff = require("revoir.sources.codediff")
  store.clear()
  marks.clear_all()
  if codediff.matches(bufnr) then
    prepared_tabpage = nil
    hooks.on_session_closed()
    pcall(vim.cmd, "tabclose")
    return
  end
  local ok_diffview, diffview = pcall(require, "revoir.sources.diffview")
  if ok_diffview and diffview.matches(bufnr) then
    prepared_diffview_tabpage = nil
    pcall(vim.cmd, "tabclose")
    return
  end
  local ok_minigit, minigit = pcall(require, "revoir.sources.minigit")
  if ok_minigit and minigit.matches(bufnr) then
    -- mini.git closes the buffer with its window on cleanup; closing here
    -- hands it that cleanup instead of wiping the buffer under it. A buffer
    -- that is its tab's only window needs the tab close to go at all.
    local wins = vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(0))
    pcall(vim.cmd, #wins > 1 and "close" or "tabclose")
  end
end

---@return number
function M.count()
  return store.count()
end

return M
