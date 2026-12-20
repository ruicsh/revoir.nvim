-- Popup history, preview, dimming, and reference insertion.
return function(t)
  local store = require("revoir.store")
  local comments = require("revoir.comments")
  local location = require("revoir.location")
  local hooks = require("revoir.hooks")
  local eq = t.eq
  local scoped = t.scoped

  -- Visual-mode add stores the selection as a range through the popup.
  local popup = require("revoir.popup")
  local popup_open = popup.open
  popup.open = function(_, callback)
    callback("range note")
  end
  vim.fn.setpos("'<", { 0, 2, 1, 0 })
  vim.fn.setpos("'>", { 0, 5, 1, 0 })
  comments.add_range()
  popup.open = popup_open
  local ranged = store.get_at_line("bar.lua", 3, "new")
  assert(ranged, "range comment not stored")
  eq(ranged.line, 2, "range comment starts at the selection start")
  eq(ranged.end_line, 5, "range comment ends at the selection end")
  eq(location.format(ranged), "bar.lua:2-5", "range comment location")
  store.delete(ranged.id)

  -- The popup walks back through the history and returns to the draft. The
  -- draft is filled directly: a headless Neovim stays in normal mode, so typed
  -- characters would be read as normal-mode commands.
  local popup_result = "unset"
  popup.open(nil, function(text)
    popup_result = text or "cancelled"
  end, { "newest", "older" })
  local popup_buf = vim.api.nvim_get_current_buf()
  local function popup_keys(keys)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
  end
  local function popup_text()
    return table.concat(vim.api.nvim_buf_get_lines(popup_buf, 0, -1, false), "\n")
  end
  vim.api.nvim_buf_set_lines(popup_buf, 0, -1, false, { "draft text" })
  popup_keys("<C-p>")
  eq(popup_text(), "newest", "the first history step shows the latest comment")
  popup_keys("<C-p>")
  eq(popup_text(), "older", "the next step shows an older comment")
  popup_keys("<C-n>")
  eq(popup_text(), "newest", "walking forward returns through the history")
  popup_keys("<C-n>")
  eq(popup_text(), "draft text", "walking past the newest restores the draft")
  popup_keys("<Esc>")
  eq(popup_result, "cancelled", "cancelling the popup does not submit the draft")

  -- Editing a comment opens the popup on its text. That text is the draft, not
  -- a past one, so <C-p> must not land on it first and hide the rest of the
  -- history until a second press.
  popup.open("newest", function() end, { "newest", "older" })
  local edit_buf = vim.api.nvim_get_current_buf()
  popup_keys("<C-p>")
  eq(
    table.concat(vim.api.nvim_buf_get_lines(edit_buf, 0, -1, false), "\n"),
    "older",
    "editing the newest comment walks straight to the previous one"
  )
  popup_keys("<C-n>")
  eq(
    table.concat(vim.api.nvim_buf_get_lines(edit_buf, 0, -1, false), "\n"),
    "newest",
    "walking forward offers the edited text again"
  )
  popup_keys("<Esc>")

  -- A draft typed before the first <C-p> is not skipped: the comment text the
  -- popup opened on is still a real history entry.
  popup.open("newest", function() end, { "newest", "older" })
  local redraft_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(redraft_buf, 0, -1, false, { "my edit" })
  popup_keys("<C-p>")
  eq(
    table.concat(vim.api.nvim_buf_get_lines(redraft_buf, 0, -1, false), "\n"),
    "newest",
    "the entry is skipped only while it is still the draft"
  )
  popup_keys("<C-n>")
  eq(
    table.concat(vim.api.nvim_buf_get_lines(redraft_buf, 0, -1, false), "\n"),
    "my edit",
    "the typed draft is restored"
  )
  popup_keys("<Esc>")

  -- The popup history keys come from `keys`, so a user can change or disable
  -- them without touching the review-buffer keys.
  local function popup_has_map(bufnr, lhs, mode)
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr, mode or "i")) do
      if m.lhs:lower() == lhs:lower() then
        return true
      end
    end
    return false
  end
  popup.setup({ prev_history = "<C-k>", next_history = false })
  popup.open(nil, function() end, { "older" })
  local custom_buf = vim.api.nvim_get_current_buf()
  eq(popup_has_map(custom_buf, "<C-k>"), true, "prev_history honors a custom key")
  eq(popup_has_map(custom_buf, "<C-p>"), false, "a custom key replaces the default")
  eq(popup_has_map(custom_buf, "<C-n>"), false, "next_history = false disables the key")
  popup_keys("<C-k>")
  eq(
    table.concat(vim.api.nvim_buf_get_lines(custom_buf, 0, -1, false), "\n"),
    "older",
    "the custom key walks the history"
  )
  popup_keys("<Esc>")
  popup.setup({})

  -- The submit and cancel keys come from `keys` too, replacing `<C-s>` and
  -- `<Esc>`; `<CR>` and `q` stay fixed, so disabling a primary key still
  -- leaves an exit in normal mode.
  popup.setup({ submit = "<C-t>", cancel = "<C-c>" })
  local exit_result = "unset"
  popup.open("draft", function(text)
    exit_result = text or "cancelled"
  end, {})
  local exit_buf = vim.api.nvim_get_current_buf()
  eq(popup_has_map(exit_buf, "<C-t>"), true, "submit honors a custom key")
  eq(popup_has_map(exit_buf, "<C-s>"), false, "a custom submit key replaces <C-s>")
  eq(popup_has_map(exit_buf, "<C-c>", "n"), true, "cancel honors a custom key")
  eq(popup_has_map(exit_buf, "<Esc>", "n"), false, "a custom cancel key replaces <Esc>")
  popup_keys("<Esc>")
  eq(vim.api.nvim_buf_is_valid(exit_buf), true, "<Esc> no longer cancels the popup")
  popup_keys("<C-t>")
  eq(exit_result, "draft", "the custom submit key submits the draft")

  popup.open("draft", function(text)
    exit_result = text or "cancelled"
  end, {})
  popup_keys("<C-c>")
  eq(exit_result, "cancelled", "the custom cancel key cancels the popup")

  popup.setup({ submit = false, cancel = false })
  popup.open("draft", function(text)
    exit_result = text or "cancelled"
  end, {})
  local no_exit_buf = vim.api.nvim_get_current_buf()
  local disabled_win = vim.api.nvim_get_current_win()
  local disabled_config = vim.api.nvim_win_get_config(disabled_win)
  local disabled_footer = disabled_config.footer[1][1]
  assert(disabled_footer:find("<CR> submit", 1, true), "the footer falls back to the fixed <CR> submit hint")
  eq(disabled_config.title[1][1], " Comment ", "the title names only the comment type")
  eq(popup_has_map(no_exit_buf, "<C-s>"), false, "submit = false disables the submit key")
  eq(popup_has_map(no_exit_buf, "<Esc>", "n"), false, "cancel = false disables the cancel key")
  popup_keys("<CR>")
  eq(exit_result, "draft", "<CR> still submits in normal mode")

  popup.open("draft", function(text)
    exit_result = text or "cancelled"
  end, {})
  popup_keys("q")
  eq(exit_result, "cancelled", "q still cancels in normal mode")

  -- A primary key on the other action's fixed key would shadow its exit, so
  -- setup warns and keeps the default instead.
  local collision_notes = {}
  local prev_notify = vim.notify
  vim.notify = function(msg, level)
    table.insert(collision_notes, { msg = msg, level = level })
  end
  popup.setup({ submit = "q", cancel = "<CR>" })
  vim.notify = prev_notify
  eq(#collision_notes, 2, "both colliding popup keys warn")
  popup.open("draft", function(text)
    exit_result = text or "cancelled"
  end, {})
  local guarded_buf = vim.api.nvim_get_current_buf()
  eq(popup_has_map(guarded_buf, "<C-s>"), true, 'submit = "q" keeps the default submit key')
  eq(popup_has_map(guarded_buf, "<Esc>", "n"), true, 'cancel = "<CR>" keeps the default cancel key')
  popup_keys("<CR>")
  eq(exit_result, "draft", "<CR> still submits after a colliding cancel key")

  popup.open("draft", function(text)
    exit_result = text or "cancelled"
  end, {})
  popup_keys("q")
  eq(exit_result, "cancelled", "q still cancels after a colliding submit key")
  popup.setup({})

  -- <C-a> cycles change, question, context: the title names the mode, submit
  -- hands the kind back, and opening on a question or context starts in it.
  local kind_result, kind_text
  popup.open(nil, function(text, kind)
    kind_text, kind_result = text, kind
  end, {})
  local question_buf = vim.api.nvim_get_current_buf()
  local question_win = vim.api.nvim_get_current_win()
  local function question_title()
    return vim.api.nvim_win_get_config(question_win).title[1][1]
  end
  assert(question_title():find("Comment", 1, true), "the popup opens as a change comment")
  vim.api.nvim_buf_set_lines(question_buf, 0, -1, false, { "worth asking?" })
  popup_keys("<C-a>")
  assert(question_title():find("Question", 1, true), "<C-a> retitles the popup as a question")
  popup_keys("<C-a>")
  assert(question_title():find("Context", 1, true), "<C-a> again retitles the popup as context")
  popup_keys("<C-a>")
  assert(question_title():find("Comment", 1, true), "<C-a> a third time cycles back to a change")
  popup_keys("<C-a>")
  popup_keys("<C-a>")
  popup_keys("<C-s>")
  eq(kind_text, "worth asking?", "submitting a context passes its text")
  eq(kind_result, "context", "submitting a cycled popup passes the context kind")

  kind_result = nil
  popup.open("again?", function(_, kind)
    kind_result = kind
  end, {}, nil, "question")
  question_win = vim.api.nvim_get_current_win()
  assert(question_title():find("Question", 1, true), "opening on a question starts in question mode")
  popup_keys("<C-a>")
  assert(question_title():find("Context", 1, true), "cycling a question again lands on context")
  popup_keys("<C-a>")
  assert(question_title():find("Comment", 1, true), "cycling again returns to a change")
  popup_keys("<C-s>")
  eq(kind_result, "change", "a cycled-back popup submits as a change")

  kind_result = nil
  popup.open("background only", function(_, kind)
    kind_result = kind
  end, {}, nil, "context")
  question_win = vim.api.nvim_get_current_win()
  assert(question_title():find("Context", 1, true), "opening on context starts in context mode")
  popup_keys("<C-s>")
  eq(kind_result, "context", "an opened context popup submits as context")

  popup.setup({ toggle_kind = false })
  popup.open(nil, function() end, {})
  local no_toggle_buf = vim.api.nvim_get_current_buf()
  eq(popup_has_map(no_toggle_buf, "<C-a>"), false, "toggle_kind = false disables the toggle key")
  popup_keys("<Esc>")
  popup.setup({})

  -- The popup previews the whole file, opened on the commented rows with a
  -- little context, so the code under the float stays legible.
  local source_buf = vim.api.nvim_create_buf(false, true)
  local source_lines = {}
  for i = 1, 20 do
    source_lines[i] = string.format("line %02d", i)
  end
  vim.api.nvim_buf_set_lines(source_buf, 0, -1, false, source_lines)
  vim.api.nvim_set_current_buf(source_buf)

  vim.bo[source_buf].filetype = "lua"

  local rows_source = require("revoir.sources.buffer")
  local rows_first, rows_last = rows_source.rows({ file = "src/x.lua", line = 10, end_line = 12, side = "new" })
  eq(rows_first, 10, "a range maps to its first buffer row")
  eq(rows_last, 12, "a range maps to its last buffer row")

  local preview_result = "unset"
  local windows_before = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    windows_before[win] = true
  end
  popup.open(nil, function(text)
    preview_result = text or "cancelled"
  end, {}, { label = "src/x.lua:10-11", first = 10, last = 11 })

  local preview_buf
  local preview_win
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local shown = vim.api.nvim_win_get_buf(win)
    if not windows_before[win] and shown ~= vim.api.nvim_get_current_buf() then
      preview_win, preview_buf = win, shown
    end
  end
  assert(preview_win, "the popup opens a preview window")
  eq(vim.api.nvim_buf_line_count(preview_buf), 20, "the preview holds the whole file")
  eq(vim.api.nvim_win_get_config(preview_win).title[1][1], " src/x.lua:10-11 ", "the preview title names the range")
  eq(vim.bo[preview_buf].modifiable, false, "the preview is read-only")
  eq(vim.bo[preview_buf].filetype, "lua", "the preview takes the file's syntax")
  -- `18` mirrors popup.lua's `height + 8` reserved rows (input, borders, top).
  eq(
    vim.api.nvim_win_get_config(preview_win).height,
    math.max(3, math.min(16, vim.o.lines - 18)),
    "the preview window is a viewport, not the whole file"
  )
  eq(
    vim.api.nvim_win_get_config(preview_win).width,
    math.min(100, math.max(20, vim.o.columns - 4)),
    "the preview shares the wider popup width"
  )
  local view = vim.api.nvim_win_call(preview_win, function()
    return { vim.fn.line("w0"), vim.fn.line("w$") }
  end)
  eq(view[1] <= 10 and view[2] >= 11, true, "the viewport opens on the commented rows")
  local dim_ns = vim.api.nvim_create_namespace("revoir.dim")
  local dim_mark = vim.api.nvim_buf_get_extmarks(source_buf, dim_ns, 0, -1, { details = true })[1]
  assert(dim_mark, "the code behind the popup is dimmed")
  eq(dim_mark[4].hl_group, "RevoirDim", "the dim covers the file with RevoirDim")
  popup_keys("<Esc>")
  eq(#vim.api.nvim_buf_get_extmarks(source_buf, dim_ns, 0, -1, {}), 0, "closing the popup undims the code")
  eq(preview_result, "cancelled", "cancelling the popup does not submit")
  eq(vim.api.nvim_win_is_valid(preview_win), false, "the preview closes with the popup")

  -- Every pane the diff reports is dimmed, not just the one the cursor was in.
  local pane_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(pane_buf, 0, -1, false, { "other pane" })
  local real_panes = hooks.panes_for_window
  hooks.panes_for_window = function()
    return { source_buf, pane_buf }
  end
  popup.open(nil, function() end, {}, { label = "src/x.lua:10-11", first = 10, last = 11 })
  assert(vim.api.nvim_buf_get_extmarks(pane_buf, dim_ns, 0, -1, {})[1], "the other pane dims too")
  popup_keys("<Esc>")
  eq(#vim.api.nvim_buf_get_extmarks(pane_buf, dim_ns, 0, -1, {}), 0, "the other pane undims on close")
  hooks.panes_for_window = real_panes
  vim.api.nvim_buf_delete(pane_buf, { force = true })

  -- Closing the input outside the mapped keys (:q, :close, another plugin) must
  -- close the preview and finish the popup, not leave a stale float behind.
  scoped(function()
    local wipe_result = "unset"
    local wipe_before = {}
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      wipe_before[win] = true
    end
    popup.open(nil, function(text)
      wipe_result = text or "cancelled"
    end, {}, { label = "src/x.lua:10", first = 10 })
    local wipe_input = vim.api.nvim_get_current_win()
    local wipe_preview
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if not wipe_before[win] and win ~= wipe_input then
        wipe_preview = win
      end
    end
    assert(wipe_preview, "the popup opens a preview")
    assert(vim.api.nvim_buf_get_extmarks(source_buf, dim_ns, 0, -1, {})[1], "the code is dimmed")
    vim.cmd("close")
    eq(wipe_result, "cancelled", "closing the input finishes the popup")
    eq(vim.api.nvim_win_is_valid(wipe_preview), false, "closing the input closes the preview")
    eq(#vim.api.nvim_buf_get_extmarks(source_buf, dim_ns, 0, -1, {}), 0, "closing the input undims the code")

    -- Two open popups on one buffer keep their own dim; closing one must not
    -- restore the code under the other.
    local dim_source_win = vim.api.nvim_get_current_win()
    popup.open(nil, function() end, {}, { label = "src/x.lua:10", first = 10 })
    local outer_input = vim.api.nvim_get_current_win()
    eq(#vim.api.nvim_buf_get_extmarks(source_buf, dim_ns, 0, -1, {}), 1, "the first popup dims the code")
    vim.api.nvim_set_current_win(dim_source_win)
    popup.open(nil, function() end, {}, { label = "src/x.lua:10", first = 10 })
    eq(#vim.api.nvim_buf_get_extmarks(source_buf, dim_ns, 0, -1, {}), 2, "the second popup dims it too")
    popup_keys("<Esc>")
    eq(#vim.api.nvim_buf_get_extmarks(source_buf, dim_ns, 0, -1, {}), 1, "closing one popup keeps the other's dim")
    vim.api.nvim_set_current_win(outer_input)
    popup_keys("<Esc>")
    eq(#vim.api.nvim_buf_get_extmarks(source_buf, dim_ns, 0, -1, {}), 0, "the last close restores the code")

    -- A file switch in codediff while the popup is open dims the pane buffer that
    -- replaced the one dimmed at open.
    local switch_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(switch_buf, 0, -1, false, { "switched" })
    local switch_panes = { source_buf }
    hooks.panes_for_window = function()
      return switch_panes
    end
    popup.open(nil, function() end, {}, { label = "src/x.lua:10", first = 10 })
    local switch_input = vim.api.nvim_get_current_win()
    eq(#vim.api.nvim_buf_get_extmarks(switch_buf, dim_ns, 0, -1, {}), 0, "a pane that arrives later starts undimmed")
    switch_panes = { source_buf, switch_buf }
    vim.api.nvim_exec_autocmds("User", { pattern = "CodeDiffFileSelect", group = "revoir_dim_" .. switch_input })
    assert(vim.api.nvim_buf_get_extmarks(switch_buf, dim_ns, 0, -1, {})[1], "a file switch dims the new pane")
    popup_keys("<Esc>")
    eq(#vim.api.nvim_buf_get_extmarks(switch_buf, dim_ns, 0, -1, {}), 0, "the switched pane undims with the popup")
    hooks.panes_for_window = real_panes
    vim.api.nvim_buf_delete(switch_buf, { force = true })
  end)

  -- The preview takes focus so the whole file can be scrolled, and the toggle
  -- returns to insert mode in the input.
  local scroll_result = "unset"
  local scroll_before = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    scroll_before[win] = true
  end
  popup.open(nil, function(text)
    scroll_result = text or "cancelled"
  end, {}, { label = "src/x.lua:10-11", first = 10, last = 11 })

  local scroll_win
  local input_win = vim.api.nvim_get_current_win()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if not scroll_before[win] and win ~= input_win then
      scroll_win = win
    end
  end
  assert(scroll_win, "the popup opens a preview window")
  popup_keys("<C-w>")
  eq(vim.api.nvim_get_current_win(), scroll_win, "the preview key focuses the preview")
  popup_keys("G")
  eq(vim.api.nvim_win_get_cursor(scroll_win)[1], 20, "the preview scrolls to the last row of the file")
  popup_keys("<C-w>")
  eq(
    vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win()),
    vim.api.nvim_win_get_buf(input_win),
    "the preview key returns to the input"
  )
  popup_keys("<C-w>")
  popup_keys("<Esc>")
  eq(scroll_result, "cancelled", "cancelling from the preview cancels the popup")
  eq(vim.api.nvim_win_is_valid(scroll_win), false, "the preview closes from the preview window")

  -- The cancel key applies inside the preview window too, and `q` stays fixed
  -- there when the primary key is disabled.
  vim.api.nvim_set_current_buf(source_buf)
  popup.setup({ cancel = "<C-c>" })
  local preview_exit_result = "unset"
  popup.open(nil, function(text)
    preview_exit_result = text or "cancelled"
  end, {}, { label = "src/x.lua:10-11", first = 10, last = 11 })
  popup_keys("<C-w>")
  local preview_exit_win = vim.api.nvim_get_current_win()
  local preview_exit_buf = vim.api.nvim_win_get_buf(preview_exit_win)
  eq(popup_has_map(preview_exit_buf, "<C-c>", "n"), true, "cancel honors a custom key in the preview")
  eq(popup_has_map(preview_exit_buf, "<Esc>", "n"), false, "a custom cancel key replaces <Esc> in the preview")
  popup_keys("<C-c>")
  eq(preview_exit_result, "cancelled", "the custom cancel key cancels from the preview")
  eq(vim.api.nvim_win_is_valid(preview_exit_win), false, "the preview closes on the custom cancel key")

  popup.setup({ cancel = false })
  popup.open(nil, function(text)
    preview_exit_result = text or "cancelled"
  end, {}, { label = "src/x.lua:10-11", first = 10, last = 11 })
  popup_keys("<C-w>")
  preview_exit_win = vim.api.nvim_get_current_win()
  preview_exit_buf = vim.api.nvim_win_get_buf(preview_exit_win)
  preview_exit_result = "unset"
  eq(popup_has_map(preview_exit_buf, "<Esc>", "n"), false, "cancel = false disables the cancel key in the preview")
  popup_keys("<Esc>")
  eq(preview_exit_result, "unset", "<Esc> no longer cancels from the preview")
  popup_keys("q")
  eq(preview_exit_result, "cancelled", "q still cancels from the preview")
  eq(vim.api.nvim_win_is_valid(preview_exit_win), false, "the preview closes on q")
  popup.setup({})

  -- Opening a big file copies only the comment and the rows around it. The
  -- whole file is loaded the first time the preview is browsed, so opening a
  -- comment in a huge file stays cheap.
  local big_buf = vim.api.nvim_create_buf(false, true)
  local big_lines = {}
  for i = 1, 200 do
    big_lines[i] = string.format("big %03d", i)
  end
  vim.api.nvim_buf_set_lines(big_buf, 0, -1, false, big_lines)
  vim.api.nvim_set_current_buf(big_buf)

  local big_before = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    big_before[win] = true
  end
  popup.open(nil, function() end, {}, { label = "src/big.lua:100", first = 100 })
  local big_input = vim.api.nvim_get_current_win()
  local big_win
  local big_preview
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if not big_before[win] and win ~= big_input then
      big_win = win
      big_preview = vim.api.nvim_win_get_buf(win)
    end
  end
  assert(big_win, "the popup opens a preview window")
  eq(vim.api.nvim_buf_line_count(big_preview), 101, "opening copies only the rows around the comment")
  popup_keys("<C-w>")
  eq(vim.api.nvim_buf_line_count(big_preview), 200, "browsing loads the whole file")
  local big_view = vim.api.nvim_win_call(big_win, function()
    return { vim.fn.line("w0"), vim.fn.line("w$") }
  end)
  eq(big_view[1] <= 100 and big_view[2] >= 100, true, "the viewport stays on the comment")
  popup_keys("<Esc>")

  -- The reference key inserts a file path from the configured picker, so a
  -- comment can point at another file without typing the path.
  -- Opening a popup fires the deferred BufEnter attach check; the lifecycle
  -- mock below points at a fake root, so hide it while these popups run and
  -- keep the store keyed to the real test repo.
  local lifecycle_mock = package.loaded["codediff.ui.lifecycle"]
  package.loaded["codediff.ui.lifecycle"] = nil
  local reference = require("revoir.reference")

  reference.setup(function(cb)
    cb("src/x.lua")
  end)
  popup.open(nil, function() end, {})
  local ref_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(ref_buf, 0, -1, false, { "see []" })
  vim.api.nvim_win_set_cursor(0, { 1, 5 })
  popup_keys("<C-f>")
  vim.wait(200, function()
    return table.concat(vim.api.nvim_buf_get_lines(ref_buf, 0, -1, false), "\n") == "see [@src/x.lua ]"
  end, 10)
  eq(
    table.concat(vim.api.nvim_buf_get_lines(ref_buf, 0, -1, false), "\n"),
    "see [@src/x.lua ]",
    "the reference lands at the cursor with a trailing space"
  )
  eq(vim.api.nvim_win_get_cursor(0)[2], 5 + #"@src/x.lua ", "the cursor follows the inserted reference")

  -- The inserted span carries the reference highlight, so it reads as a
  -- reference and not as ordinary text.
  local highlighted
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(ref_buf, -1, 0, -1, { details = true })) do
    if mark[4].hl_group == "RevoirReference" then
      highlighted = mark
    end
  end
  assert(highlighted, "the inserted reference is highlighted")
  eq(highlighted[3], 5, "the highlight starts at the inserted reference")
  eq(highlighted[4].end_col, 5 + #"@src/x.lua", "the highlight covers the inserted reference")
  popup_keys("<Esc>")

  -- A picker that returns something other than a path inserts nothing.
  reference.setup(function(cb)
    cb({ file = "src/x.lua" })
  end)
  popup.open(nil, function() end, {})
  local bad_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(bad_buf, 0, -1, false, { "[]" })
  vim.api.nvim_win_set_cursor(0, { 1, 1 })
  popup_keys("<C-f>")
  vim.wait(100)
  eq(
    table.concat(vim.api.nvim_buf_get_lines(bad_buf, 0, -1, false), "\n"),
    "[]",
    "a non-path reference is not inserted"
  )
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bad_buf, -1, 0, -1, { details = true })) do
    assert(mark[4].hl_group ~= "RevoirReference", "a rejected reference is not highlighted")
  end
  popup_keys("<Esc>")

  -- `reference = false` turns the action off without unbinding the key.
  reference.setup(false)
  popup.open(nil, function() end, {})
  local off_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(off_buf, 0, -1, false, { "[]" })
  vim.api.nvim_win_set_cursor(0, { 1, 1 })
  popup_keys("<C-f>")
  vim.wait(100)
  eq(table.concat(vim.api.nvim_buf_get_lines(off_buf, 0, -1, false), "\n"), "[]", "reference = false inserts nothing")
  popup_keys("<Esc>")

  reference.setup(nil)
  popup.setup({ reference = false })
  popup.open(nil, function() end, {})
  local no_ref_buf = vim.api.nvim_get_current_buf()
  eq(popup_has_map(no_ref_buf, "<C-f>"), false, "reference = false disables the key")
  popup_keys("<Esc>")
  popup.setup({})
  package.loaded["codediff.ui.lifecycle"] = lifecycle_mock

  package.loaded["codediff.core.virtual_file"] = nil
  package.preload["codediff.core.virtual_file"] = nil
  package.loaded["codediff.ui.lifecycle"] = nil
end
