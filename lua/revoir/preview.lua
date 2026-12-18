local M = {}

local store = require("revoir.store")
local send = require("revoir.send")
local location = require("revoir.location")
local popup = require("revoir.popup")
local marks = require("revoir.marks")

local notify = require("revoir.notify").notify

---Highlight namespace for the tick marks and the payload separator.
local ns_id = vim.api.nvim_create_namespace("revoir.send_preview")

local separator = "--- payload ---"

---One checklist row: `[x] 1. \`src/a.lua:3\` text`, with the text clipped to
---the window width so a long comment stays on its row (the toggle key reads
---the cursor row, so a wrapped row would tick the wrong comment).
---@param comment RevoirComment
---@param index number
---@param chosen boolean
---@param width number
---@return string
local function checklist_line(comment, index, chosen, width)
  local prefix = string.format(
    "[%s] %d. %s`%s` ",
    chosen and "x" or " ",
    index,
    store.is_question(comment) and store.question_tag or "",
    location.format(comment)
  )
  local text = comment.text:gsub("\n", " ")
  local available = width - vim.fn.strdisplaywidth(prefix)
  if available < 1 then
    return prefix
  end
  if vim.fn.strdisplaywidth(text) > available then
    text = vim.fn.strcharpart(text, 0, math.max(0, available - 1)) .. "…"
  end
  return prefix .. text
end

---The buffer contents: one checklist row per comment, then the payload the
---selected subset would send today. The payload is the plain markdown form;
---sidekick expands its file references only when it sends, so the preview
---names the comments exactly as a sink would receive them.
---@param comments RevoirComment[]
---@param chosen table<string, boolean> ticked comment ids
---@param width number
---@return string[]
local function render_lines(comments, chosen, width)
  local lines = {}
  local selected = {}
  for i, comment in ipairs(comments) do
    local ticked = chosen[comment.id] == true
    lines[i] = checklist_line(comment, i, ticked, width)
    if ticked then
      selected[#selected + 1] = comment
    end
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = separator
  if #selected == 0 then
    lines[#lines + 1] = "(no comments selected)"
  else
    for _, line in ipairs(vim.split(send.generate_markdown(selected), "\n", { plain = true })) do
      lines[#lines + 1] = line
    end
  end
  return lines
end

---Open the send preview: a checklist over the payload it would send.
---`<Space>`/`x` toggles the comment on the cursor line, `a` ticks all, `n`
---ticks none, `e` edits the comment on the cursor line, `s`/`<CR>` sends the
---selection, `q`/`<Esc>` closes without sending. Sending closes the preview
---whether it goes through, is cancelled
---at the drift prompt, or fails; unsent comments stay stored, so the preview
---can be opened again. With nothing stored the user gets a message and no
---window. `kept`
---names comment ids to start ticked; nil ticks all.
---@param kept? table<string, boolean> comment ids to start ticked
function M.open(kept)
  local comments = store.get_all()
  if #comments == 0 then
    notify("No comments to send", vim.log.levels.WARN)
    return
  end

  local chosen = {}
  for _, comment in ipairs(comments) do
    chosen[comment.id] = kept == nil or kept[comment.id] == true
  end

  local width = math.min(100, math.max(20, vim.o.columns - 4))
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].filetype = "markdown"

  -- Redraw checklist and payload together on every toggle, keeping the
  -- cursor where it was: the checklist rows never move, so the row the
  -- cursor sits on names the comment being toggled.
  local win
  ---@return string[] rendered lines
  local function render()
    local lines = render_lines(comments, chosen, width)
    local row, col = 1, 0
    if win and vim.api.nvim_win_is_valid(win) then
      row, col = unpack(vim.api.nvim_win_get_cursor(win))
    end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    vim.api.nvim_buf_clear_namespace(buf, ns_id, 0, -1)
    for i, comment in ipairs(comments) do
      vim.api.nvim_buf_set_extmark(buf, ns_id, i - 1, 0, {
        end_col = 3,
        hl_group = chosen[comment.id] and "RevoirReference" or "RevoirDim",
      })
    end
    vim.api.nvim_buf_set_extmark(buf, ns_id, #comments + 1, 0, {
      end_col = #separator,
      hl_group = "RevoirComment",
    })
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_set_cursor(win, { math.min(row, #lines), col })
    end
    return lines
  end

  local lines = render()
  local height = math.min(#lines, math.max(5, vim.o.lines - 4))
  win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    style = "minimal",
    border = "rounded",
    title = " Preview (space toggle, e edit, s send, q close) ",
    title_pos = "center",
  })
  vim.wo[win].wrap = false
  render()

  local closed = false
  ---Close the preview window.
  local function close()
    if closed then
      return
    end
    closed = true
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  ---@param id string comment id to tick or untick
  local function toggle(id)
    chosen[id] = not chosen[id]
    render()
  end

  ---Send the ticked comments, closing the preview first.
  local function send_selected()
    local selected = {}
    for _, comment in ipairs(comments) do
      if chosen[comment.id] then
        selected[#selected + 1] = comment
      end
    end
    if #selected == 0 then
      notify("No comments selected", vim.log.levels.WARN)
      return
    end
    -- Close first: the drift confirm (`vim.fn.confirm`) then owns the screen.
    -- Sending closes the preview even when the send is cancelled or fails;
    -- the comments stay stored.
    close()
    send.to_sidekick(selected)
  end

  ---@param lhs string
  ---@param rhs string|fun()
  ---@param desc string
  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, noremap = true, silent = true, desc = desc })
  end
  map("<Space>", function()
    local comment = comments[vim.api.nvim_win_get_cursor(win)[1]]
    if comment then
      toggle(comment.id)
    end
  end, "Toggle comment")
  map("x", function()
    local comment = comments[vim.api.nvim_win_get_cursor(win)[1]]
    if comment then
      toggle(comment.id)
    end
  end, "Toggle comment")
  map("a", function()
    for _, comment in ipairs(comments) do
      chosen[comment.id] = true
    end
    render()
  end, "Select all comments")
  map("n", function()
    for _, comment in ipairs(comments) do
      chosen[comment.id] = false
    end
    render()
  end, "Select no comments")
  -- Edit in the comment popup over this float: the popup returns focus here
  -- and the redraw picks the new text up from the store. No code preview is
  -- passed, since the popup would copy this checklist buffer, not the file.
  map("e", function()
    local comment = comments[vim.api.nvim_win_get_cursor(win)[1]]
    if not comment then
      return
    end
    popup.open(comment.text, function(text, kind)
      if text then
        store.update(comment.id, text, kind)
        vim.schedule(function()
          marks.refresh_all()
        end)
      end
      render()
    end, store.history(), nil, comment.kind)
  end, "Edit comment")
  map("s", send_selected, "Send selected comments")
  map("<CR>", send_selected, "Send selected comments")
  map("q", close, "Close preview")
  map("<Esc>", close, "Close preview")
end

return M
