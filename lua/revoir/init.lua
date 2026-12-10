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

---Attach revoir to codediff sessions and fugitive status buffers.
---@param opts? { sidekick?: { tool?: string }, send?: RevoirSendOpts, keys?: RevoirPopupKeysOpt, history?: { max_entries?: number|false, ttl?: number|false|string }, reference?: fun(cb: fun(file: string|nil))|false, silent?: boolean } `sidekick.tool` is the sidekick tool that receives sent comments; nil keeps sidekick's current tool. `send.extra` adds to the payload header, and `send.sink` replaces sidekick with a function that receives the markdown. `keys` overrides the comment popup keys. `history` sets how many past comment texts the popup keeps and for how long. `reference` replaces the `vim.ui.select` file picker used by the popup's reference key; it calls `cb` with a repository-relative file path, or nil when cancelled. Set it to `false` to turn the action off. `silent` mutes info and warning messages; errors still show.
function M.setup(opts)
  -- plugin/revoir.lua calls setup() with no opts after the user's config has
  -- already called setup(opts); skip it so the user's config is not reset.
  if opts == nil and initialized then
    return
  end

  notify.setup(opts)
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
  vim.api.nvim_set_hl(0, "RevoirRange", { link = "Visual", default = true })
  vim.api.nvim_set_hl(0, "RevoirReference", { link = "Identifier", default = true })
  vim.api.nvim_set_hl(0, "RevoirDim", { link = "Comment", default = true })

  local augroup = vim.api.nvim_create_augroup("revoir", { clear = true })

  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "CodeDiffOpen",
    callback = function()
      vim.defer_fn(M._check_session, 100)
    end,
  })

  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "CodeDiffFileSelect",
    callback = function()
      vim.defer_fn(M._on_file_select, 100)
    end,
  })

  vim.api.nvim_create_autocmd("TabEnter", {
    group = augroup,
    callback = function()
      vim.defer_fn(M._check_session, 100)
    end,
  })

  -- The deferred checks above can run before codediff finishes building or
  -- swapping its panes. Entering a session pane retries the check, but only
  -- until the session is prepared: a pane switch must not redo it.
  -- Guarded to codediff tabs so it does not schedule work for every buffer.
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWinEnter" }, {
    group = augroup,
    callback = function()
      local tabpage = vim.api.nvim_get_current_tabpage()
      if prepared_tabpage == tabpage then
        return
      end
      local ok, lifecycle = pcall(require, "codediff.ui.lifecycle")
      if not ok or not lifecycle.get_session(tabpage) then
        return
      end
      vim.schedule(M._check_session)
    end,
  })

  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "CodeDiffVirtualFileLoaded",
    callback = function()
      vim.schedule(M._check_session)
    end,
  })

  vim.api.nvim_create_autocmd("TabClosed", {
    group = augroup,
    callback = function()
      prepared_tabpage = nil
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
        if not ok_fugitive then
          return
        end
        -- Only status buffers visible in this tab: a background one would be
        -- wrapped to this tab's width and then corrected on BufWinEnter.
        local seen = {}
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local bufnr = vim.api.nvim_win_get_buf(win)
          if not seen[bufnr] and fugitive.matches(bufnr) then
            seen[bufnr] = true
            fugitive.refresh(bufnr)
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
      end, { "note", "file", "edit", "delete", "list", "next", "prev", "preview", "send", "close", "clear" })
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
      "Unknown :Revoir subcommand %q; use :Revoir note, file, edit, delete, list, next, prev, preview, send, close, or clear",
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

---Enter the codediff session in the current tab, keying the store to its repo
---and preparing its panes.
function M._check_session()
  local ok, lifecycle = pcall(require, "codediff.ui.lifecycle")
  if not ok then
    return
  end
  local tabpage = vim.api.nvim_get_current_tabpage()
  if not lifecycle.get_session(tabpage) then
    return
  end
  local git_ctx = lifecycle.get_git_context(tabpage)
  store.enter(git_ctx and git_ctx.git_root, { reset = true })
  hooks.on_session_created(tabpage)
  prepared_tabpage = tabpage
end

---Handle codediff switching files: re-key the store and refresh marks for
---the new file.
function M._on_file_select()
  local ok, lifecycle = pcall(require, "codediff.ui.lifecycle")
  if not ok then
    return
  end
  local tabpage = vim.api.nvim_get_current_tabpage()
  if not lifecycle.get_session(tabpage) then
    return
  end
  local git_ctx = lifecycle.get_git_context(tabpage)
  store.enter(git_ctx and git_ctx.git_root, { reset = true })
  hooks.on_file_changed(tabpage)
end

---Discard every comment for the current branch without sending. The review
---surface stays open; `:Revoir close` also closes a codediff tab.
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
  end
end

---@return number
function M.count()
  return store.count()
end

return M
