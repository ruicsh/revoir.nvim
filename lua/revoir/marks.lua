local M = {}

local store = require("revoir.store")

local ns_id = vim.api.nvim_create_namespace("revoir")

---Split a word wider than the box on character boundaries so a long token
---cannot overflow the line.
---@param word string
---@param width number
---@return string[]
local function split_word(word, width)
  local pieces, piece, piece_width = {}, "", 0
  for _, char in ipairs(vim.fn.split(word, "\\zs")) do
    local char_width = vim.fn.strdisplaywidth(char)
    if piece ~= "" and piece_width + char_width > width then
      table.insert(pieces, piece)
      piece, piece_width = "", 0
    end
    piece = piece .. char
    piece_width = piece_width + char_width
  end
  if piece ~= "" then
    table.insert(pieces, piece)
  end
  return pieces
end

---Wrap comment text to `width` display cells, keeping explicit newlines and
---indentation.
---@param text string
---@param width number
---@return string[]
local function wrap(text, width)
  local out = {}
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    if vim.fn.strdisplaywidth(line) <= width then
      table.insert(out, line)
    else
      local indent = line:match("^%s*") or ""
      if vim.fn.strdisplaywidth(indent) >= width then
        indent = ""
      end
      local available = width - vim.fn.strdisplaywidth(indent)
      local current, current_width = "", 0

      ---Append the pending line to `out`, then reset it.
      local function flush()
        if current ~= "" then
          table.insert(out, indent .. current)
          current, current_width = "", 0
        end
      end

      for word in line:gmatch("%S+") do
        local word_width = vim.fn.strdisplaywidth(word)
        if word_width > available then
          flush()
          local pieces = split_word(word, available)
          for i = 1, #pieces - 1 do
            table.insert(out, indent .. pieces[i])
          end
          current = pieces[#pieces]
          current_width = vim.fn.strdisplaywidth(current)
        elseif current_width == 0 then
          current, current_width = word, word_width
        elseif current_width + 1 + word_width <= available then
          current = current .. " " .. word
          current_width = current_width + 1 + word_width
        else
          flush()
          current, current_width = word, word_width
        end
      end
      flush()
    end
  end
  return out
end

---Columns the comment's own sign will add to an `auto` sign column. When the
---buffer already shows other signs the column is open and `textoff` counts it.
---@param bufnr number
---@param win number
---@param textoff number
---@return number
local function sign_reserve(bufnr, win, textoff)
  if vim.api.nvim_get_option_value("signcolumn", { win = win }) ~= "auto" then
    return 0
  end
  local numbered = vim.api.nvim_get_option_value("number", { win = win })
    or vim.api.nvim_get_option_value("relativenumber", { win = win })
  local number_width = 0
  if numbered then
    -- The number column is at least 'numberwidth' and one wider than the line
    -- count once the digits pass it.
    local digits = #tostring(math.max(vim.api.nvim_buf_line_count(bufnr), 1))
    number_width = math.max(vim.api.nvim_get_option_value("numberwidth", { win = win }), digits + 1)
  end
  local foldcolumn = vim.api.nvim_get_option_value("foldcolumn", { win = win })
  local fold_width = type(foldcolumn) == "number" and foldcolumn or 0
  return textoff > number_width + fold_width and 0 or 2
end

---Content width of the box: the narrowest window in the current tab that shows
---the buffer, less the border and the columns the virtual lines stay clear of.
---Scoping to the tab matters because the same file is often open full width in
---another tab; a resize is caught by the autocmd in `setup`.
---@param bufnr number
---@return number
local function text_width(bufnr)
  local width
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(win) == bufnr then
      local info = vim.fn.getwininfo(win)[1]
      if info then
        local available = info.width - info.textoff - sign_reserve(bufnr, win, info.textoff) - 4
        width = width and math.min(width, available) or available
      end
    end
  end
  return math.max(20, width or (vim.o.columns - 16))
end

---@param comment RevoirComment
---@param content_width number content width in display cells
---@return table[] virt_lines
local function build_box(comment, content_width)
  -- The first line opens with the kind icon (`●`/`?`/`i`), coloured like the
  -- gutter sign; continuations indent by the same width so the text aligns.
  local icon = store.sign(comment) .. " "
  local icon_width = vim.fn.strdisplaywidth(icon)
  local lines = wrap(comment.text, math.max(1, content_width - icon_width))
  local width = icon_width
  for _, line in ipairs(lines) do
    width = math.max(width, icon_width + vim.fn.strdisplaywidth(line))
  end
  width = math.max(width, 20)

  local virt_lines = {}
  table.insert(virt_lines, { { "╭" .. string.rep("─", width + 2) .. "╮", "RevoirComment" } })
  for i, line in ipairs(lines) do
    local padding = width - icon_width - vim.fn.strdisplaywidth(line)
    local lead, lead_hl = string.rep(" ", icon_width), "RevoirComment"
    if i == 1 then
      lead, lead_hl = icon, store.sign_hl(comment)
    end
    table.insert(virt_lines, {
      { "│ ", "RevoirComment" },
      { lead, lead_hl },
      { line .. string.rep(" ", math.floor(padding)) .. " │", "RevoirComment" },
    })
  end
  table.insert(virt_lines, { { "╰" .. string.rep("─", width + 2) .. "╯", "RevoirComment" } })
  return virt_lines
end

---@param bufnr number
---@param side "old"|"new"
---@param file? string
---@param scope? string revision slice the pane shows; nil for the working tree
function M.render_for_buffer(bufnr, side, file, scope)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) or not file then
    return
  end

  vim.api.nvim_buf_clear_namespace(bufnr, ns_id, 0, -1)

  local width = text_width(bufnr)
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  for _, comment in ipairs(store.get_for_file(file, side, scope)) do
    local virt_lines = build_box(comment, width)

    if comment.line == 0 then
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, 0, 0, {
        sign_text = store.sign(comment),
        sign_hl_group = store.sign_hl(comment),
        virt_lines = virt_lines,
        virt_lines_above = true,
      })
      -- Reveal virt_lines above row 0 when the window is scrolled to the top.
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == bufnr then
          vim.api.nvim_win_call(win, function()
            local view = vim.fn.winsaveview()
            if view.topline <= 1 then
              view.topfill = #virt_lines
              vim.fn.winrestview(view)
            end
          end)
        end
      end
    else
      local row = comment.line - 1
      local last_row = math.min((comment.end_line or comment.line) - 1, line_count - 1)
      if row >= 0 and row < line_count and last_row >= row then
        if last_row > row then
          -- Cover the whole range, last line included: an end row of 0 with
          -- hl_eol stops at the start of `end_row`, and `line_count` is the
          -- largest accepted value.
          pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, row, 0, {
            end_row = math.min(last_row + 1, line_count),
            end_col = 0,
            hl_group = "RevoirRange",
            hl_eol = true,
          })
        end
        -- Sign on the first line, comment box under the last one. Both name
        -- the kind, so asking, informing, and directing read apart.
        local sign = {
          sign_text = store.sign(comment),
          sign_hl_group = store.sign_hl(comment),
        }
        if last_row == row then
          sign.virt_lines = virt_lines
          sign.virt_lines_above = false
          pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, row, 0, sign)
        else
          pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, row, 0, sign)
          pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, last_row, 0, {
            virt_lines = virt_lines,
            virt_lines_above = false,
          })
        end
      end
    end
  end
end

---Redraw the codediff panes. `scope` is the revision slice the session shows,
---so a commit's comments never land in a working-tree pane.
---@param scope? string
function M.refresh(scope)
  local hooks = require("revoir.hooks")
  local orig_buf, mod_buf = hooks.get_buffers()
  local orig_path, mod_path = hooks.get_paths()
  if orig_buf then
    M.render_for_buffer(orig_buf, "old", orig_path, scope)
  end
  if mod_buf then
    M.render_for_buffer(mod_buf, "new", mod_path, scope)
  end
end

---Render comments on a fugitive status buffer. Positions are re-derived from
---the buffer text on every refresh, so a rebuilt or re-expanded status buffer
---keeps its marks; a comment whose hunk is collapsed shows a count on the
---file's entry line instead of vanishing.
---@param bufnr number
---@param lines? string[] buffer lines, already fetched by the caller
---@param runs? { comment: RevoirComment, row: number, last_row: number }[]
---@param hidden? table<number, number>
---@param hidden_kinds? table<number, string> entry rows whose hidden comments
---  are all one non-change kind, mapped to that kind ("question" or "context")
function M.render_fugitive(bufnr, lines, runs, hidden, hidden_kinds)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, ns_id, 0, -1)

  local buffer_lines ---@type string[]
  buffer_lines = lines or vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  if not runs then
    runs, hidden, hidden_kinds = require("revoir.sources.fugitive").positions(buffer_lines, store.get_all())
  end
  hidden = hidden or {}
  hidden_kinds = hidden_kinds or {}

  local signed = {}
  local width = text_width(bufnr)
  for _, run in ipairs(runs) do
    local virt_lines = build_box(run.comment, width)
    -- A file comment and collapsed line comments both land on the entry row, so
    -- carry the hidden count below the box instead of losing it to the visible
    -- sign (two signs cannot share a row).
    local hidden_here = hidden[run.row]
    if hidden_here then
      for _, line in ipairs(wrap(string.format("  (%d in a collapsed hunk)", hidden_here), width)) do
        table.insert(virt_lines, { { line, "RevoirComment" } })
      end
    end
    if run.last_row > run.row then
      -- Highlight the covered rows, box under the last one, as codediff does.
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, run.row, 0, {
        end_row = math.min(run.last_row + 1, #lines),
        end_col = 0,
        hl_group = "RevoirRange",
        hl_eol = true,
      })
    end
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, run.last_row, 0, {
      sign_text = store.sign(run.comment),
      sign_hl_group = store.sign_hl(run.comment),
      virt_lines = virt_lines,
      virt_lines_above = false,
    })
    signed[run.last_row] = true
  end

  for row, count in pairs(hidden) do
    if not signed[row] then
      -- An entry holding only questions signs `?`, and one holding only
      -- context signs `i`, like visible ones; a mixed or change-only entry
      -- keeps its hidden count.
      local hidden_text, hidden_hl
      local hidden_kind = hidden_kinds[row]
      if hidden_kind then
        hidden_text, hidden_hl = store.kind_sign(hidden_kind), store.kind_sign_hl(hidden_kind)
      else
        hidden_text, hidden_hl = count > 9 and "9+" or tostring(count), "RevoirComment"
      end
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, row, 0, {
        sign_text = hidden_text,
        sign_hl_group = hidden_hl,
      })
    end
  end
end

---Render pre-derived runs under a neutral name; the mini.git source derives
---its own runs from raw `:Git` output instead of a fugitive buffer.
M.render_runs = M.render_fugitive

---Clear comment marks from every buffer.
function M.clear_all()
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_clear_namespace(bufnr, ns_id, 0, -1)
    end
  end
end

---Redraw every surface that shows comments. Used after removing a subset of
---them, where clearing the namespace would also drop the marks of comments
---that are still stored. Each surface re-renders from the store, so a missing
---source degrades to no redraw instead of an error.
function M.refresh_all()
  local ok, hooks = pcall(require, "revoir.hooks")
  if ok then
    local ok_scope, scope = pcall(hooks.current_scope)
    if ok_scope then
      pcall(M.refresh, scope)
    end
  end
  local ok_f, fugitive = pcall(require, "revoir.sources.fugitive")
  local ok_d, diffview = pcall(require, "revoir.sources.diffview")
  local ok_m, minigit = pcall(require, "revoir.sources.minigit")
  local ok_b, buffer = pcall(require, "revoir.sources.buffer")
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) then
      if ok_f and fugitive.matches(bufnr) then
        pcall(fugitive.refresh, bufnr)
      elseif ok_d and diffview.matches(bufnr) then
        pcall(diffview.refresh, bufnr)
      elseif ok_m and minigit.matches(bufnr) then
        pcall(minigit.refresh, bufnr)
      elseif ok_b and buffer.matches(bufnr) and not vim.bo[bufnr].modified then
        -- A modified buffer's anchors are ahead of its stored lines, so a
        -- redraw would place the boxes on the old line; `attach` waits too.
        pcall(buffer.refresh, bufnr)
      end
    end
  end
end

return M
