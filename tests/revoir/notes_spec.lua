-- Notes on ordinary buffers and the :Revoir commands.
return function(t)
  local store = require("revoir.store")
  local send = require("revoir.send")
  local location = require("revoir.location")
  local popup = require("revoir.popup")
  local ns = vim.api.nvim_create_namespace("revoir")
  local eq = t.eq
  local scoped = t.scoped
  local repo = t.repo

  -- A note outside a diff: any file in the repository is a note surface. The
  -- command records it on the cursor line, a write carries its line along with
  -- the text, and the send payload treats it like any other comment.
  local note_path = repo .. "/note.lua"
  vim.fn.writefile({ "one", "two", "three" }, note_path)
  vim.cmd("edit " .. vim.fn.fnameescape(note_path))
  vim.wait(100)
  vim.api.nvim_win_set_cursor(0, { 2, 0 })

  local buffer_source = require("revoir.sources.buffer")
  eq(buffer_source.matches(0), true, "a normal file in the repo is a note surface")
  local note_position = buffer_source.position(0)
  eq(note_position.file, "note.lua", "note path is repository-relative")
  eq(note_position.line, 2, "note line is the cursor line")
  eq(note_position.scope, nil, "a note is a working-tree comment")

  -- A note uses the cursor of the window it was invoked from, even when the
  -- same file is open in another split.
  scoped(function()
    vim.cmd("split")
    local split_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_cursor(split_win, { 3, 0 })
    vim.cmd("wincmd p")
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    eq(buffer_source.position(0).line, 2, "the current split decides the note line")
    vim.api.nvim_win_close(split_win, true)
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
  end)

  eq(buffer_source.matches(vim.api.nvim_create_buf(false, true)), false, "a scratch buffer is not a note surface")

  local outside_path = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({ "x" }, outside_path)
  local outside_buf = vim.fn.bufadd(outside_path)
  vim.fn.bufload(outside_buf)
  eq(buffer_source.matches(outside_buf), false, "a file outside the repo is not a note surface")
  vim.api.nvim_buf_delete(outside_buf, { force = true })

  local note_popup = popup.open
  popup.open = function(_, callback)
    callback("this helper is wrong")
  end
  vim.cmd("Revoir note")
  popup.open = note_popup
  vim.wait(100)

  local note = store.get_at_line("note.lua", 2, "new")
  assert(note, "the command adds a note at the cursor line")
  eq(note.text, "this helper is wrong", "note text")
  eq(location.format(note), "note.lua:2", "note location")
  assert(send.generate_markdown():find("note.lua:2", 1, true), "a note is exported in the send payload")

  local note_marked = false
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
    if mark[2] == 1 and mark[4].sign_text then
      note_marked = true
    end
  end
  eq(note_marked, true, "a note draws its mark in a normal buffer")

  -- A line inserted above the note is not a new line number until the write.
  vim.api.nvim_buf_set_lines(0, 0, 0, false, { "-- header" })
  eq(store.get_at_line("note.lua", 2, "new").text, "this helper is wrong", "the stored line holds until the write")
  vim.cmd.write()
  eq(store.get_at_line("note.lua", 3, "new").text, "this helper is wrong", "a write moves the note with its line")
  eq(store.get_at_line("note.lua", 2, "new"), nil, "the old line no longer holds the note")
  assert(send.generate_markdown():find("note.lua:3", 1, true), "the moved note is exported at its new line")

  -- Running the command on an existing note edits it instead of refusing it:
  -- a normal buffer has no add/edit keys.
  popup.open = function(initial_text, callback)
    eq(initial_text, "this helper is wrong", "the command reopens the note under the cursor")
    callback("still wrong")
  end
  vim.cmd("Revoir note")
  popup.open = note_popup
  eq(store.get_at_line("note.lua", 3, "new").text, "still wrong", "the command updates an existing note")

  -- A range keeps its span when its anchor moves.
  local span = store.add("span.lua", 10, "range note", "new", 12)
  store.update_lines({ [span.id] = 14 })
  eq(span.line, 14, "an updated line moves the range start")
  eq(span.end_line, 16, "an updated line keeps the range length")
  store.delete(span.id)

  -- Both ends of a range are anchored, so an insert inside it grows the range
  -- instead of only moving its first line.
  local range_comment = store.add("note.lua", 2, "spans the file", "new", 4)
  buffer_source.refresh(vim.api.nvim_get_current_buf())
  vim.api.nvim_buf_set_lines(0, 2, 2, false, { "inserted" })
  buffer_source.sync(vim.api.nvim_get_current_buf())
  eq(range_comment.line, 2, "a range start follows an insert below it")
  eq(range_comment.end_line, 5, "a range end follows an insert inside it")
  store.delete(range_comment.id)

  -- Opening a file in another repository must not clear a review in flight.
  local other_repo = vim.fn.tempname()
  vim.fn.mkdir(other_repo, "p")
  vim.fn.system({ "git", "-C", other_repo, "init", "-q" })
  assert(vim.v.shell_error == 0, "second repo init")
  vim.fn.writefile({ "other" }, other_repo .. "/other.lua")
  local second_buf = vim.fn.bufadd(other_repo .. "/other.lua")
  vim.fn.bufload(second_buf)
  local review_root = store.root()
  require("revoir")._attach_buffer(second_buf)
  eq(store.root(), review_root, "another repository's file keeps the in-flight review")
  eq(store.count(), 1, "the in-flight review keeps its comments")

  -- `:Revoir note` must not re-key the store away from an in-flight review in
  -- another repository; the note would land in the wrong store.
  scoped(function()
    local note_refused = false
    local saved_note_popup = popup.open
    popup.open = function()
      note_refused = true
    end
    local review_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_set_current_buf(second_buf)
    vim.cmd("Revoir note")
    vim.api.nvim_set_current_buf(review_buf)
    popup.open = saved_note_popup
    eq(note_refused, false, "a note in another repository is refused while a review is in flight")
    eq(store.root(), review_root, "the refused note keeps the review's repository")
    eq(store.count(), 1, "the refused note keeps the review's comments")
  end)

  vim.api.nvim_buf_delete(second_buf, { force = true })
  vim.fn.delete(other_repo, "rf")

  store.delete(note.id)
  vim.cmd("bwipeout!")

  -- `:'<,'>Revoir note` notes a selection. A normal buffer maps its rows
  -- straight to file lines, so the command range becomes the note's range.
  scoped(function()
    local range_note_path = repo .. "/range-note.lua"
    vim.fn.writefile({ "one", "two", "three", "four" }, range_note_path)
    vim.cmd("edit " .. vim.fn.fnameescape(range_note_path))
    vim.wait(100)
    popup.open = function(_, callback)
      callback("these lines are wrong")
    end
    vim.cmd("2,4Revoir note")
    popup.open = note_popup
    local range_note = store.get_at_line("range-note.lua", 2, "new")
    assert(range_note, "a command range adds a range note")
    eq(range_note.end_line, 4, "the note spans the command range")
    eq(location.format(range_note), "range-note.lua:2-4", "range note location")
    store.delete(range_note.id)
    vim.cmd("bwipeout!")
  end)

  -- A visual-mode mapping that runs `<cmd>Revoir note<cr>` passes no command
  -- range, so the handler must read the live selection instead of the cursor.
  scoped(function()
    local visual_path = repo .. "/visual-note.lua"
    vim.fn.writefile({ "one", "two", "three", "four" }, visual_path)
    vim.cmd("edit " .. vim.fn.fnameescape(visual_path))
    vim.wait(100)
    popup.open = function(_, callback)
      callback("from visual")
    end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("V2j", true, false, true), "x", false)
    require("revoir")._command({ "note" })
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "x", false)
    popup.open = note_popup
    local visual_note = store.get_at_line("visual-note.lua", 1, "new")
    assert(visual_note, "a visual mapping adds a range note")
    eq(visual_note.end_line, 3, "the note spans the visual selection")
    store.delete(visual_note.id)
    vim.cmd("bwipeout!")
  end)

  -- `:Revoir ask` is `:Revoir note` opening in question mode: one line, a
  -- range, and an existing change note (which it edits starting as a question).
  scoped(function()
    local ask_path = repo .. "/ask-note.lua"
    vim.fn.writefile({ "one", "two", "three", "four" }, ask_path)
    vim.cmd("edit " .. vim.fn.fnameescape(ask_path))
    vim.wait(100)
    local opened_kind
    popup.open = function(_, callback, _, _, kind)
      opened_kind = kind
      callback("is this right?", kind)
    end
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    vim.cmd("Revoir ask")
    popup.open = note_popup
    eq(opened_kind, "question", "ask opens the popup in question mode")
    local asked = store.get_at_line("ask-note.lua", 2, "new")
    assert(asked, "ask adds a note at the cursor line")
    eq(asked.kind, "question", "the asked note is stored as a question")

    popup.open = function(_, callback, _, _, kind)
      opened_kind = kind
      callback("both lines?", kind)
    end
    vim.cmd("3,4Revoir ask")
    popup.open = note_popup
    eq(opened_kind, "question", "a range ask opens in question mode")
    local asked_range = store.get_at_line("ask-note.lua", 3, "new")
    assert(asked_range, "a range ask adds a range note")
    eq(asked_range.kind, "question", "the range ask is stored as a question")
    eq(asked_range.end_line, 4, "the range ask spans the command range")
    store.delete(asked_range.id)

    assert(store.add("ask-note.lua", 1, "apply this"), "seeded a change note")
    popup.open = function(_, callback, _, _, kind)
      opened_kind = kind
      callback("is this right?", kind)
    end
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd("Revoir ask")
    popup.open = note_popup
    eq(opened_kind, "question", "ask on an existing note starts as a question")
    local converted = store.get_at_line("ask-note.lua", 1, "new")
    assert(converted, "ask edits the note under the cursor")
    eq(converted.kind, "question", "the edited note becomes a question")
    store.delete(converted.id)
    store.delete(asked.id)
    vim.cmd("bwipeout!")
  end)

  -- A range that overlaps an existing note edits it and covers the union of
  -- both ranges: a note surface has no delete key, so a selection must never be
  -- refused with no way out.
  scoped(function()
    local overlap_path = repo .. "/overlap-note.lua"
    vim.fn.writefile({ "one", "two", "three", "four", "five" }, overlap_path)
    vim.cmd("edit " .. vim.fn.fnameescape(overlap_path))
    vim.wait(100)
    assert(store.add("overlap-note.lua", 3, "old text", "new", 4), "seeded the overlapping note")
    local initial
    popup.open = function(text, callback)
      initial = text
      callback("new text")
    end
    vim.cmd("2,5Revoir note")
    popup.open = note_popup
    eq(initial, "old text", "the popup shows the note the selection overlaps")
    eq(store.get_at_line("overlap-note.lua", 1, "new"), nil, "the old note is gone")
    local merged = store.get_at_line("overlap-note.lua", 2, "new")
    assert(merged, "the overlapping note is replaced")
    eq(merged.end_line, 5, "the note covers the union of both ranges")
    eq(merged.text, "new text", "the edited text is stored")
    eq(store.count(), 1, "the replaced note is not duplicated")
    store.delete(merged.id)
    vim.cmd("bwipeout!")
  end)

  -- `:Revoir clear` discards this branch's notes without sending and leaves the
  -- buffer open.
  scoped(function()
    local clear_path = repo .. "/clear-note.lua"
    vim.fn.writefile({ "one", "two" }, clear_path)
    vim.cmd("edit " .. vim.fn.fnameescape(clear_path))
    vim.wait(100)
    assert(store.add("clear-note.lua", 2, "discard me"), "seeded a note to clear")
    vim.cmd("Revoir clear")
    eq(store.count(), 0, "clear drops every stored comment")
    eq(store.get_at_line("clear-note.lua", 2, "new"), nil, "clear removes the note")

    -- `:Revoir close` clears and leaves a normal buffer open.
    assert(store.add("clear-note.lua", 2, "close me"), "seeded a note to close")
    vim.cmd("Revoir close")
    eq(store.count(), 0, "close drops every stored comment")
    eq(vim.api.nvim_buf_is_valid(vim.api.nvim_get_current_buf()), true, "close keeps a normal buffer open")
    vim.cmd("bwipeout!")
  end)

  -- `:Revoir file` adds a file-level comment and reopens it for editing on the
  -- next call.
  scoped(function()
    local file_path = repo .. "/file-note.lua"
    vim.fn.writefile({ "one", "two" }, file_path)
    vim.cmd("edit " .. vim.fn.fnameescape(file_path))
    vim.wait(100)
    popup.open = function(_, callback)
      callback("about the whole file")
    end
    vim.cmd("Revoir file")
    local file_note = store.get_file_comment("file-note.lua", nil)
    assert(file_note, "the command adds a file-level note")
    eq(file_note.line, 0, "a file-level note has line 0")
    eq(file_note.text, "about the whole file", "file note text")
    popup.open = function(initial, callback)
      eq(initial, "about the whole file", "the command reopens the file note")
      callback("still about the file")
    end
    vim.cmd("Revoir file")
    popup.open = note_popup
    eq(store.get_file_comment("file-note.lua", nil).text, "still about the file", "the file note is updated")
    store.delete(store.get_file_comment("file-note.lua", nil).id)
    vim.cmd("bwipeout!")
  end)

  -- The commands degrade safely with no review surface: clear drops the loaded
  -- store, and file warns instead of writing.
  scoped(function()
    local scratch = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(scratch)
    assert(store.add("scratch-note.lua", 1, "orphan"), "seeded a note")
    vim.cmd("Revoir clear")
    eq(store.count(), 0, "clear drops the loaded store with no source")

    local file_warnings = {}
    local saved_notify = vim.notify
    vim.notify = function(msg)
      table.insert(file_warnings, msg)
    end
    vim.cmd("Revoir file")
    vim.notify = saved_notify
    eq(#file_warnings, 1, "file warns outside a review surface")
    assert(file_warnings[1]:find("Could not determine file", 1, true), "the warning names the failure")
    eq(store.count(), 0, "file writes nothing outside a review surface")
    vim.api.nvim_buf_delete(scratch, { force = true })
  end)

  -- `:Revoir edit`, `:Revoir delete`, and `:Revoir list` work in an ordinary
  -- file buffer.
  scoped(function()
    local command_path = repo .. "/command-note.lua"
    vim.fn.writefile({ "one", "two", "three", "four" }, command_path)
    vim.cmd("edit " .. vim.fn.fnameescape(command_path))
    vim.wait(100)

    popup.open = function(_, callback)
      callback("first draft")
    end
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    vim.cmd("Revoir note")

    popup.open = function(initial, callback)
      eq(initial, "first draft", "edit reopens the note under the cursor")
      callback("second draft")
    end
    vim.cmd("Revoir edit")
    popup.open = note_popup
    eq(store.get_at_line("command-note.lua", 2, "new").text, "second draft", "edit updates the note")

    local saved_select = vim.ui.select
    vim.ui.select = function(_, _, on_choice)
      on_choice("Yes")
    end
    vim.cmd("Revoir delete")
    eq(store.get_at_line("command-note.lua", 2, "new"), nil, "delete removes the note")

    store.add("command-note.lua", 1, "top")
    store.add("command-note.lua", 3, "bottom")
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    vim.ui.select = function(items, _, on_choice)
      local chosen
      for _, item in ipairs(items) do
        if item.comment.line == 1 then
          chosen = item
        end
      end
      on_choice(chosen)
    end
    vim.cmd("Revoir list")
    vim.ui.select = saved_select
    eq(vim.api.nvim_win_get_cursor(0)[1], 1, "list jumps to the chosen comment")

    vim.cmd("Revoir next")
    eq(vim.api.nvim_win_get_cursor(0)[1], 3, "next moves to the following comment")
    vim.cmd("Revoir prev")
    eq(vim.api.nvim_win_get_cursor(0)[1], 1, "prev moves to the preceding comment")

    for _, comment in ipairs(store.get_all()) do
      store.delete(comment.id)
    end
    vim.cmd("bwipeout!")
  end)
end
