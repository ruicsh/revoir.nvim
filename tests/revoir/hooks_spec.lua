-- codediff lifecycle hooks and cursor positions.
return function(t)
  local hooks = require("revoir.hooks")
  local codediff_source = require("revoir.sources.codediff")
  local eq = t.eq
  local scoped = t.scoped

  -- Visual range is normalized whichever way the selection was made.
  local comments = require("revoir.comments")

  vim.fn.setpos("'<", { 0, 12, 1, 0 })
  vim.fn.setpos("'>", { 0, 8, 1, 0 })
  local range_start, range_end = comments._visual_range()
  eq(range_start, 8, "visual range starts at the lower line")
  eq(range_end, 12, "visual range ends at the higher line")

  -- Cursor position: window matching plus the virtual-buffer / inline fallback.
  local cur_win = vim.api.nvim_get_current_win()
  local cur_buf = vim.api.nvim_get_current_buf()
  local buf_lines = {}
  for i = 1, 10 do
    buf_lines[i] = "line " .. i
  end
  vim.api.nvim_buf_set_lines(cur_buf, 0, -1, false, buf_lines)
  vim.api.nvim_buf_set_name(cur_buf, "codediff:///repo///HEAD/foo.lua")
  vim.api.nvim_win_set_cursor(cur_win, { 7, 0 })

  local hk = {
    get_session = function()
      return { modified_win = cur_win }
    end,
    get_buffers = function()
      return cur_buf, cur_buf
    end,
    get_paths = function()
      return nil, nil
    end,
    get_windows = function()
      return nil, cur_win
    end,
    get_git_context = function()
      return { git_root = "/repo" }
    end,
  }
  package.loaded["codediff.ui.lifecycle"] = hk
  package.preload["codediff.core.virtual_file"] = function()
    return {
      parse_url = function()
        return "/repo", "HEAD", "foo.lua"
      end,
    }
  end

  -- Inline open: paths are empty, so the path comes from the buffer name.
  hooks.on_file_changed(vim.api.nvim_get_current_tabpage())
  local file, line, side = hooks.get_cursor_position()
  eq(file, "foo.lua", "virtual buffer path resolved from the buffer name")
  eq(line, 7, "cursor position reports the cursor line")
  eq(side, "new", "modified window reports the new side")

  -- Same virtual path, but the cursor sits in the original window.
  hk.get_windows = function()
    return cur_win, nil
  end
  file, line, side = hooks.get_cursor_position()
  eq(file, "foo.lua", "original pane resolves the same path")
  eq(line, 7, "cursor line holds on the original side")
  eq(side, "old", "original window reports the old side")

  -- A real path from get_paths wins over the buffer-name fallback.
  hk.get_windows = function()
    return nil, cur_win
  end
  hk.get_paths = function()
    return nil, { absolute = "/repo/bar.lua" }
  end
  file, line, side = hooks.get_cursor_position()
  eq(file, "bar.lua", "lifecycle path wins when present")
  eq(line, 7, "cursor line holds with a real path")
  eq(side, "new", "real path on the modified side")

  -- Dim targets follow the session's windows: both panes from either pane, and
  -- a window outside the session only itself. The windows, not the lifecycle's
  -- lagging buffer ids, decide.
  local saved_windows = hk.get_windows
  local function scratch_float()
    return vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
      relative = "editor",
      width = 4,
      height = 1,
      row = 0,
      col = 0,
      style = "minimal",
    })
  end
  local orig_pane = scratch_float()
  local outside_win = scratch_float()
  hk.get_windows = function()
    return orig_pane, cur_win
  end
  local panes = hooks.panes_for_window(cur_win)
  eq(#panes, 2, "the modified pane reports both panes")
  eq(panes[1], vim.api.nvim_win_get_buf(orig_pane), "the original pane reports its buffer")
  eq(panes[2], cur_buf, "the modified pane reports its buffer")
  eq(#hooks.panes_for_window(orig_pane), 2, "the original pane reports both panes too")
  local alone = hooks.panes_for_window(outside_win)
  eq(#alone, 1, "a window outside the session reports one buffer")
  eq(alone[1], vim.api.nvim_win_get_buf(outside_win), "the lone target is the window's buffer")
  vim.api.nvim_win_close(orig_pane, true)
  vim.api.nvim_win_close(outside_win, true)
  hk.get_windows = saved_windows

  -- `TabClosed` fires for every tab: only the review tab's own close may tear
  -- the session down.
  scoped(function()
    local review_tab = vim.api.nvim_get_current_tabpage()
    hooks.on_file_changed(review_tab)
    hooks.on_tab_closed()
    eq(hooks.get_buffers(), cur_buf, "closing an unrelated tab keeps the session")

    -- Real tabs fire TabEnter, whose deferred _check_session would re-key the
    -- shared store to the mock's fake root later in the suite. Stub it while
    -- the tab dance runs so this test only touches the hooks it is about.
    local revoir = require("revoir")
    local saved_check_session = revoir._check_session
    revoir._check_session = function() end
    vim.cmd("tabnew")
    local closing_tab = vim.api.nvim_get_current_tabpage()
    hooks.on_file_changed(closing_tab)
    vim.cmd("tabclose")
    revoir._check_session = saved_check_session
    eq(hooks.get_buffers(), nil, "closing the review tab tears its session down")
    hooks.on_file_changed(review_tab)
  end)

  -- The source reports the revision slice of the pane, so a commit review does
  -- not store its comments as working-tree comments.
  hk.get_git_context = function()
    return { git_root = "/repo", original_revision = "abc1234^", modified_revision = "abc1234" }
  end
  eq(codediff_source.position(0).scope, "commit:abc1234", "codediff position carries the pane's scope")
  hk.get_git_context = function()
    return { git_root = "/repo" }
  end
  eq(codediff_source.position(0).scope, nil, "working-tree panes stay unscoped")

  -- Jumping to a comment from another slice: the file can be selected, but a
  -- fixed revision cannot appear there, so the jump says what it cannot show.
  local notes = {}
  local orig_notify = vim.notify
  vim.notify = function(msg)
    table.insert(notes, msg)
  end
  local unshowable = { file = "bar.lua", line = 7, side = "new", scope = "staged", text = "x" }
  codediff_source.jump(unshowable)
  eq(#notes, 1, "a jump to another slice warns")
  assert(notes[1]:find("staged", 1, true), "the warning names the slice")

  -- An explorer re-resolves the file's group on selection, so staged/unstaged
  -- jumps need no warning there; another revision still does.
  notes = {}
  local explorer = { tree = {}, on_file_select = function() end }
  hk.get_explorer = function()
    return explorer
  end
  package.loaded["codediff.ui.explorer.tree"] = {
    get_all_files = function()
      return { { data = { path = "bar.lua" } } }
    end,
  }
  codediff_source.jump(unshowable)
  eq(#notes, 0, "an explorer resolves staged and unstaged without a warning")
  codediff_source.jump({ file = "bar.lua", line = 7, side = "new", scope = "commit:abc1234", text = "x" })
  eq(#notes, 1, "a commit comment in a working-tree review warns")
  assert(notes[1]:find("commit:abc1234", 1, true), "the warning names the commit")
  hk.get_explorer = nil
  package.loaded["codediff.ui.explorer.tree"] = nil
  vim.notify = orig_notify

  -- Focusing the modified pane on session create is opt-out: with
  -- `focus_modified_pane = false` the cursor stays where the user put it.
  scoped(function()
    local tabpage = vim.api.nvim_get_current_tabpage()
    local base_session = hk.get_session
    hk.get_session = function()
      return { modified_win = cur_win }
    end
    local orig_defer = vim.defer_fn
    local timers = {}
    vim.defer_fn = function(fn, _ms)
      table.insert(timers, fn)
      return { stop = function() end, close = function() end }
    end
    local function run_timers()
      local pending = timers
      timers = {}
      for _, fn in ipairs(pending) do
        fn()
      end
    end

    vim.cmd("vsplit")
    local split_win = vim.api.nvim_get_current_win()
    hooks.setup({ focus_modified_pane = false })
    hooks.on_session_created(tabpage)
    run_timers()
    eq(vim.api.nvim_get_current_win(), split_win, "focus_modified_pane = false keeps the cursor put")

    hooks.on_session_closed()
    hooks.setup({})
    hooks.on_session_created(tabpage)
    run_timers()
    eq(vim.api.nvim_get_current_win(), cur_win, "the modified pane takes focus by default")

    vim.defer_fn = orig_defer
    hk.get_session = base_session
    vim.api.nvim_set_current_win(split_win)
    vim.cmd("close")
  end)

  -- Focus waits for the modified pane to exist instead of giving up after one
  -- fixed delay: a session whose pane appears late still receives focus.
  scoped(function()
    local tabpage = vim.api.nvim_get_current_tabpage()
    local base_session = hk.get_session
    local pane_ready = false
    hk.get_session = function()
      return { modified_win = pane_ready and cur_win or nil }
    end
    local orig_defer = vim.defer_fn
    local timers = {}
    vim.defer_fn = function(fn, _ms)
      table.insert(timers, fn)
      return { stop = function() end, close = function() end }
    end
    vim.cmd("vsplit")
    local split_win = vim.api.nvim_get_current_win()
    hooks.on_session_closed()
    hooks.setup({})
    hooks.on_session_created(tabpage)
    local runs = 0
    while #timers > 0 and runs < 30 do
      local fn = table.remove(timers, 1)
      runs = runs + 1
      fn()
      if runs == 2 then
        pane_ready = true
      end
    end
    eq(vim.api.nvim_get_current_win(), cur_win, "focus retries until the modified pane exists")
    vim.defer_fn = orig_defer
    hk.get_session = base_session
    vim.api.nvim_set_current_win(split_win)
    vim.cmd("close")
  end)

  -- A history entry diffs a commit against its parent, but the comment is about
  -- the commit: the scope names one revision the agent can `git show`.
  local base_session = hk.get_session
  hk.get_session = function()
    return { panel = { name = "history", data = { parents = { ["abc1234"] = { "def5678" } } } } }
  end
  hk.get_git_context = function()
    return { original_revision = "def5678", modified_revision = "abc1234" }
  end
  eq(hooks.scope_for(0), "commit:abc1234", "a history entry names its commit")
  hk.get_git_context = function()
    return { original_revision = "1111111", modified_revision = "abc1234" }
  end
  eq(hooks.scope_for(0), "rev:1111111..abc1234", "a revision comparison names both sides")
  hk.get_session = base_session
  hk.get_git_context = function()
    return { git_root = "/repo" }
  end
end
