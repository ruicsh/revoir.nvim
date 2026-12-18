local M = {}

local store = require("revoir.store")
local position = require("revoir.position")
local sources = require("revoir.sources")
local popup = require("revoir.popup")
local location = require("revoir.location")

local notify = require("revoir.notify").notify

---The code preview shown above the popup: the commented buffer rows with their
---location as the title, so the code stays readable while the popup covers it.
---@param label string
---@param first number 1-based buffer row of the first commented line
---@param last? number 1-based buffer row of the last commented line
---@param mark? boolean defaults to true
---@return { label: string, first: number, last: number|nil, mark: boolean|nil }
local function preview(label, first, last, mark)
  return { label = label, first = first, last = last, mark = mark }
end

---Buffer rows of a comment, for the preview. A source that holds the file
---content maps a range row for row; the others only know the start row.
---@param source RevoirSource|nil
---@param comment RevoirComment
---@return number first
---@return number last
local function comment_rows(source, comment)
  if source and source.rows then
    local first, last = source.rows(comment)
    if first then
      return first, last or first
    end
  end
  local row = source and source.row and source.row(comment)
  row = row or (comment.line == 0 and 1 or comment.line)
  return row, row
end

---The location of a not-yet-stored comment at `pos`.
---@param pos RevoirPosition
---@param line? number
---@param last? number
---@return string
local function label_at(pos, line, last)
  return location.format({
    file = pos.file,
    line = line or pos.line,
    end_line = last,
    side = pos.side,
    scope = pos.scope,
  })
end

---Refresh the marks of the source the comment was created in. The popup closes
---before the callback runs, so resolve the source and its buffer up front.
---@param source RevoirSource|nil
---@param bufnr number
local function refresh_marks(source, bufnr)
  vim.schedule(function()
    if source then
      source.refresh(bufnr)
    end
  end)
end

---Comment at the cursor, or the file-level comment when the cursor is on the
---file's anchor: line 1 in codediff, the file entry in a fugitive buffer.
---@return table|nil
local function comment_at_cursor()
  local pos = position.get()
  if not pos then
    return nil
  end
  local comment = store.get_at_line(pos.file, pos.line, pos.side, pos.scope)
  if not comment and pos.at_file_anchor then
    comment = store.get_file_comment(pos.file, pos.scope)
  end
  return comment
end

---Add a comment on the cursor line.
---@param kind? "question"|"change" kind the popup opens in; nil is a change
function M.add_at_cursor(kind)
  local source = sources.resolve()
  local bufnr = vim.api.nvim_get_current_buf()
  local pos = position.get()
  if not pos then
    notify("Could not determine cursor position", vim.log.levels.WARN)
    return
  end

  if pos.line > 0 and store.get_at_line(pos.file, pos.line, pos.side, pos.scope) then
    notify("Comment already exists at this line; edit it with :Revoir edit", vim.log.levels.WARN)
    return
  end
  if pos.at_file_anchor and store.get_file_comment(pos.file, pos.scope) then
    notify("File comment already exists; edit it with :Revoir file", vim.log.levels.WARN)
    return
  end

  popup.open(nil, function(text, submitted_kind)
    if text then
      store.add(pos.file, pos.line, text, pos.side, nil, pos.scope, submitted_kind)
      refresh_marks(source, bufnr)
      notify("Comment added", vim.log.levels.INFO)
    end
  end, store.history(), preview(label_at(pos), vim.api.nvim_win_get_cursor(0)[1]), kind)
end

---Key the store to the buffer's repository before a note-surface command writes.
---A review in another repository must not be re-keyed; same guard as
---`_attach_buffer`. Returns false when the write must be refused.
---@param source RevoirSource
---@param bufnr number
---@return boolean
local function prepare_note_surface(source, bufnr)
  if not source.note_surface then
    return true
  end
  local root = source.repo_root and source.repo_root(bufnr)
  if not root then
    return true
  end
  -- The command can run before the buffer's attach: key the store to this
  -- file's repository so the note is not written to the cwd's one. `keep_review`
  -- refuses to switch away from a review already in flight elsewhere.
  if not store.enter(root, { keep_review = true }) then
    notify("A review is in progress in another repository", vim.log.levels.WARN)
    return false
  end
  return true
end

---Add a note on the cursor line or a line range, or edit the note on the cursor
---line. The command entry point for files outside a diff. A command range or a
---live visual selection notes those lines; otherwise it edits the note under the
---cursor.
---@param first? number 1-based first line of the range
---@param last? number 1-based last line of the range
---@param kind? "question"|"change" kind the popup opens in; nil keeps a new
---  note a change and reopens an existing note in its own kind
function M.note(first, last, kind)
  local source = sources.resolve()
  if not source then
    notify("Open a file in the repository first", vim.log.levels.WARN)
    return
  end

  local bufnr = vim.api.nvim_get_current_buf()

  -- A visual-mode `<cmd>` mapping runs the command with no range, so read the
  -- active selection here. Only a live selection counts: a stale `'<`/`'>`
  -- must not turn a plain `:Revoir note` into a range note.
  if not first and vim.fn.mode():find("^[vV\22]") then
    local start_row, end_row = M._visual_range()
    if start_row and end_row and end_row > start_row then
      first, last = start_row, end_row
    end
  end

  if not prepare_note_surface(source, bufnr) then
    return
  end

  if first then
    M.add_range(first, last, kind)
    return
  end
  if not source.note_surface then
    M.add_at_cursor(kind)
    return
  end

  local pos = position.get()
  if not pos or pos.line < 1 then
    notify("Could not determine cursor position", vim.log.levels.WARN)
    return
  end

  local existing = store.get_at_line(pos.file, pos.line, pos.side, pos.scope)
  if existing then
    popup.open(existing.text, function(text, submitted_kind)
      if text then
        store.update(existing.id, text, submitted_kind)
        refresh_marks(source, bufnr)
        notify("Note updated", vim.log.levels.INFO)
      end
    end, store.history(), preview(location.format(existing), vim.api.nvim_win_get_cursor(0)[1]), kind or existing.kind)
    return
  end

  popup.open(nil, function(text, submitted_kind)
    if text then
      store.add(pos.file, pos.line, text, pos.side, nil, pos.scope, submitted_kind)
      refresh_marks(source, bufnr)
      notify("Note added", vim.log.levels.INFO)
    end
  end, store.history(), preview(label_at(pos), vim.api.nvim_win_get_cursor(0)[1]), kind)
end

---`:Revoir ask`: `:Revoir note` opening the popup in question mode, so the
---comment asks for an opinion instead of directing a change. On a line that
---already has a note it edits that note, starting as a question.
---@param first? number 1-based first line of the range
---@param last? number 1-based last line of the range
function M.ask(first, last)
  M.note(first, last, "question")
end

---First and last line of the visual selection. A Lua mapping in visual mode
---runs before `'<`/`'>` are set, so read the selection marks instead.
---@return number|nil start_line
---@return number|nil end_line
function M._visual_range()
  if vim.fn.mode():find("^[vV\22]") then
    local anchor, cursor = vim.fn.line("v"), vim.fn.line(".")
    return math.min(anchor, cursor), math.max(anchor, cursor)
  end
  local start_line = vim.api.nvim_buf_get_mark(0, "<")[1]
  local end_line = vim.api.nvim_buf_get_mark(0, ">")[1]
  if start_line == 0 or end_line == 0 then
    return nil, nil
  end
  return math.min(start_line, end_line), math.max(start_line, end_line)
end

---Comment on the visual selection, stored as its first and last line. A source
---that can map the selection to file lines (a fugitive hunk) reports them, so
---buffer rows never leak into the store.
---@param first? number explicit first line; defaults to the visual selection
---@param last? number explicit last line
---@param kind? "question"|"change" kind the popup opens in; nil keeps a new
---  comment a change and reopens an overlapped note in its own kind
function M.add_range(first, last, kind)
  local source = sources.resolve()
  local bufnr = vim.api.nvim_get_current_buf()

  local start_row, end_row
  if first and last then
    start_row, end_row = math.min(first, last), math.max(first, last)
  else
    start_row, end_row = M._visual_range()
  end
  if not start_row or not end_row then
    notify("No line range selected", vim.log.levels.WARN)
    return
  end

  local file, line, end_line, side, scope
  local resolved = position.range(start_row, end_row)
  if resolved then
    file, line, end_line, side, scope = resolved.file, resolved.line, resolved.end_line, resolved.side, resolved.scope
  elseif source and source.range then
    -- The source knows how to map selections and refused this one: a selection
    -- spanning both sides of a diff has no single file range, and buffer rows
    -- would be stored as file lines if we fell back here.
    notify("Selection does not map to one file range", vim.log.levels.WARN)
    return
  else
    local pos = position.get()
    if not pos then
      notify("Could not determine cursor position", vim.log.levels.WARN)
      return
    end
    file, line, end_line, side, scope = pos.file, start_row, end_row, pos.side, pos.scope
  end

  local existing
  for lnum = line, end_line do
    local comment = store.get_at_line(file, lnum, side, scope)
    if comment then
      if existing and existing.id ~= comment.id then
        if source and source.note_surface then
          notify("Several notes cover this selection; edit them one at a time", vim.log.levels.ERROR)
        else
          notify("Comment already exists in this range", vim.log.levels.WARN)
        end
        return
      end
      existing = comment
    end
  end

  -- A note surface has no delete key, and `:Revoir note` edits the note under
  -- the cursor. A selection that overlaps one note edits it too, covering the
  -- union of both ranges, so a note is never blocked without a way out.
  if existing and source and source.note_surface then
    local merged_line = math.min(line, existing.line)
    local merged_end = math.max(end_line or line, existing.end_line or existing.line)
    local merged_label = location.format({
      file = file,
      line = merged_line,
      end_line = merged_end,
      side = side,
      scope = scope,
    })
    popup.open(existing.text, function(text, submitted_kind)
      if text then
        store.delete(existing.id)
        store.add(file, merged_line, text, side, merged_end, scope, submitted_kind)
        refresh_marks(source, bufnr)
        notify("Note updated", vim.log.levels.INFO)
      end
    end, store.history(), preview(merged_label, merged_line, merged_end), kind or existing.kind)
    return
  end

  if existing then
    notify("Comment already exists in this range", vim.log.levels.WARN)
    return
  end

  local label = location.format({ file = file, line = line, end_line = end_line, side = side, scope = scope })

  popup.open(nil, function(text, submitted_kind)
    if text then
      store.add(file, line, text, side, end_line, scope, submitted_kind)
      refresh_marks(source, bufnr)
      if end_line > line then
        notify(string.format("Comment added on lines %d-%d", line, end_line), vim.log.levels.INFO)
      else
        notify("Comment added", vim.log.levels.INFO)
      end
    end
  end, store.history(), preview(label, start_row, end_row), kind)
end

---Add or edit the file-level comment for the current file.
function M.file_comment()
  local source = sources.resolve()
  local bufnr = vim.api.nvim_get_current_buf()
  if source and not prepare_note_surface(source, bufnr) then
    return
  end
  local pos = position.get()
  if not pos then
    notify("Could not determine file", vim.log.levels.WARN)
    return
  end

  local existing = store.get_file_comment(pos.file, pos.scope)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  if existing then
    popup.open(existing.text, function(text, kind)
      if text then
        store.update(existing.id, text, kind)
        refresh_marks(source, bufnr)
        notify("File comment updated", vim.log.levels.INFO)
      end
    end, store.history(), preview(location.format(existing), row, row, false), existing.kind)
  else
    popup.open(nil, function(text, kind)
      if text then
        store.add(pos.file, 0, text, nil, nil, pos.scope, kind)
        refresh_marks(source, bufnr)
        notify("File comment added", vim.log.levels.INFO)
      end
    end, store.history(), preview(label_at(pos, 0), row, row, false))
  end
end

---Edit the comment at the cursor.
function M.edit_at_cursor()
  local source = sources.resolve()
  local bufnr = vim.api.nvim_get_current_buf()
  if source and not prepare_note_surface(source, bufnr) then
    return
  end
  local comment = comment_at_cursor()
  if not comment then
    notify("No comment at cursor position", vim.log.levels.WARN)
    return
  end

  local first, last = comment_rows(source, comment)
  local is_range = comment.end_line ~= nil and comment.end_line > comment.line
  popup.open(comment.text, function(text, kind)
    if text then
      store.update(comment.id, text, kind)
      refresh_marks(source, bufnr)
      notify("Comment updated", vim.log.levels.INFO)
    end
  end, store.history(), preview(location.format(comment), first, last, not is_range or last > first), comment.kind)
end

---Delete the comment at the cursor after confirmation.
function M.delete_at_cursor()
  local source = sources.resolve()
  local bufnr = vim.api.nvim_get_current_buf()
  if source and not prepare_note_surface(source, bufnr) then
    return
  end
  local comment = comment_at_cursor()
  if not comment then
    notify("No comment at cursor position", vim.log.levels.WARN)
    return
  end

  vim.ui.select({ "Yes", "No" }, { prompt = "Delete this comment?" }, function(choice)
    if choice == "Yes" then
      store.delete(comment.id)
      refresh_marks(source, bufnr)
      notify("Comment deleted", vim.log.levels.INFO)
    end
  end)
end

---Move to the next comment in the current file.
function M.goto_next()
  local source = sources.resolve()
  local bufnr = vim.api.nvim_get_current_buf()
  if source and not prepare_note_surface(source, bufnr) then
    return
  end
  local pos = position.get()
  if not pos then
    return
  end

  local comments = store.get_for_file(pos.file, pos.side, pos.scope)
  table.sort(comments, function(a, b)
    return a.line < b.line
  end)
  for _, comment in ipairs(comments) do
    if comment.line > pos.line then
      local row = source and source.row and source.row(comment) or comment.line
      if row then
        vim.api.nvim_win_set_cursor(0, { row, 0 })
      end
      return
    end
  end
  notify("No more comments in this file", vim.log.levels.INFO)
end

---Move to the previous comment in the current file.
function M.goto_prev()
  local source = sources.resolve()
  local bufnr = vim.api.nvim_get_current_buf()
  if source and not prepare_note_surface(source, bufnr) then
    return
  end
  local pos = position.get()
  if not pos then
    return
  end

  local comments = store.get_for_file(pos.file, pos.side, pos.scope)
  table.sort(comments, function(a, b)
    return a.line < b.line
  end)
  for i = #comments, 1, -1 do
    local comment = comments[i]
    if comment.line > 0 and comment.line < pos.line then
      local row = source and source.row and source.row(comment) or comment.line
      if row then
        vim.api.nvim_win_set_cursor(0, { row, 0 })
      end
      return
    end
  end
  notify("No previous comment in this file", vim.log.levels.INFO)
end

---@param comment RevoirComment
function M.jump_to(comment)
  if not sources.jump(comment) then
    notify("Could not find a review buffer for " .. comment.file, vim.log.levels.WARN)
  end
end

---List all comments and jump to the chosen one.
function M.list()
  local source = sources.resolve()
  local bufnr = vim.api.nvim_get_current_buf()
  if source and not prepare_note_surface(source, bufnr) then
    return
  end
  local all = store.get_all()
  if #all == 0 then
    notify("No comments yet", vim.log.levels.INFO)
    return
  end

  local items = {}
  for _, comment in ipairs(all) do
    table.insert(items, {
      display = string.format(
        "%s%s - %s",
        store.is_question(comment) and store.question_tag or "",
        location.format(comment),
        comment.text
      ),
      comment = comment,
    })
  end

  vim.ui.select(items, {
    prompt = "Comments:",
    format_item = function(item)
      return item.display
    end,
  }, function(choice)
    if choice then
      M.jump_to(choice.comment)
    end
  end)
end

return M
