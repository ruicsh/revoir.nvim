local reference = require("revoir.reference")
local hooks = require("revoir.hooks")
local notify = require("revoir.notify").notify

local M = {}

---Extmarks that keep the `RevoirReference` highlight on inserted references.
local reference_ns = vim.api.nvim_create_namespace("revoir.reference")

---Extmarks that highlight the commented rows in the code preview.
local preview_ns = vim.api.nvim_create_namespace("revoir.preview")

---Extmarks that dim the code behind the popup; cleared when the popup closes.
local dim_ns = vim.api.nvim_create_namespace("revoir.dim")

---Above treesitter's token captures (100), so the dim colour wins on the code
---behind the popup, while backgrounds (diff, comments) still show through.
local dim_priority = 200

---@class RevoirPopupKeys
---@field submit string|false
---@field cancel string|false
---@field prev_history string|false
---@field next_history string|false
---@field reference string|false
---@field preview string|false
---@field toggle_kind string|false

---@class RevoirPopupKeysOpt
---@field submit? string|false
---@field cancel? string|false
---@field prev_history? string|false
---@field next_history? string|false
---@field reference? string|false
---@field preview? string|false
---@field toggle_kind? string|false

---@type RevoirPopupKeys
local defaults = {
  submit = "<C-s>",
  cancel = "<Esc>",
  prev_history = "<C-p>",
  next_history = "<C-n>",
  reference = "<C-f>",
  preview = "<C-w>",
  toggle_kind = "<C-a>",
}

---@type RevoirPopupKeys
local config = vim.deepcopy(defaults)

---Most rows the preview window shows; the rest of the file scrolls.
local preview_max_rows = 16

---Rows copied around the comment when the popup opens. The rest of the file is
---copied the first time the preview takes focus, so opening the popup does not
---duplicate a huge file the user never scrolls.
local preview_pad = 50

---Clip `text` to `width` display cells, keeping the end: a path or location
---is recognised by its tail.
---@param text string
---@param width number
---@return string
local function clip_left(text, width)
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  return "…" .. vim.fn.strcharpart(text, -math.max(1, width - 1))
end

---Override the popup keys. Omitted keys keep their default; `false` or an empty
---string disables that action.
---@param opts? RevoirPopupKeysOpt
function M.setup(opts)
  config = vim.deepcopy(defaults)
  if opts then
    local unknown = {}
    for key in pairs(opts) do
      if defaults[key] == nil then
        table.insert(unknown, tostring(key))
      end
    end
    if #unknown > 0 then
      table.sort(unknown)
      notify("Unknown revoir popup key(s): " .. table.concat(unknown, ", "), vim.log.levels.WARN)
    end
    for key in pairs(defaults) do
      if opts[key] ~= nil then
        config[key] = opts[key]
      end
    end
    -- `<CR>` submitting and `q` cancelling stay fixed in normal mode. A
    -- primary key on either would shadow the other action's exit, so warn
    -- and keep the default for that key.
    local submit_codes = type(config.submit) == "string"
        and vim.api.nvim_replace_termcodes(config.submit, true, false, true)
      or nil
    if submit_codes == "q" then
      notify('Popup key "submit" = "q" conflicts with the fixed q cancel key; keeping the default', vim.log.levels.WARN)
      config.submit = defaults.submit
    end
    local cancel_codes = type(config.cancel) == "string"
        and vim.api.nvim_replace_termcodes(config.cancel, true, false, true)
      or nil
    if cancel_codes == "\r" then
      notify(
        'Popup key "cancel" = "<CR>" conflicts with the fixed <CR> submit key; keeping the default',
        vim.log.levels.WARN
      )
      config.cancel = defaults.cancel
    end
  end
end

---Open the comment input popup. The submit key (default `<C-s>`) submits and
---the cancel key (default `<Esc>`) cancels; `<CR>` and `q` in normal mode
---always do the same, so disabling a primary key never traps the popup.
---`prev_history` walks back through `history` and `next_history` forward;
---reaching the end restores the draft that was in the buffer before the first
---step.
---@param initial_text? string
---@param callback fun(text: string|nil, kind: "question"|"context"|"change")
---@param history? string[] past comment texts, newest first
---@param preview? { label: string, first: number, last?: number, mark?: boolean }
---`label` titles the code preview, `first`/`last` are the commented buffer rows,
---and `mark = false` shows the context without highlighting the rows.
---@param kind? "question"|"context"|"change" starts in that kind; the
---  toggle_kind key cycles change, question, context
function M.open(initial_text, callback, history, preview, kind)
  local prev_win = vim.api.nvim_get_current_win()
  local source_buf = vim.api.nvim_get_current_buf()
  history = history or {}
  local mode_titles = { change = "Comment", context = "Context", question = "Question" }
  local mode = mode_titles[kind] and kind or "change"
  local kind_cycle = { "change", "question", "context" }

  local width = math.min(100, math.max(20, vim.o.columns - 4))
  local height = 10
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"

  local history_key = config.prev_history
  local hints = {}
  if config.submit and config.submit ~= "" then
    table.insert(hints, config.submit .. " submit")
  else
    table.insert(hints, "<CR> submit")
  end
  if config.toggle_kind and config.toggle_kind ~= "" then
    table.insert(hints, config.toggle_kind .. " kind")
  end
  if #history > 0 and history_key and history_key ~= "" then
    table.insert(hints, history_key .. " history")
  end
  if preview and preview.first and config.preview and config.preview ~= "" then
    table.insert(hints, config.preview .. " preview")
  end

  ---@return string
  local function popup_title()
    return " " .. mode_titles[mode] .. " "
  end

  local title = popup_title()
  local footer = " " .. table.concat(hints, ", ") .. " "

  local preview_win ---@type number|nil
  local preview_buf ---@type number|nil
  local preview_height ---@type number|nil
  local preview_first, preview_last, preview_start = 0, 0, 0 ---@type number, number, number
  local preview_loaded = false
  local mark_preview
  local load_full_preview = function() end
  if preview and preview.first then
    -- Leave room for the input window and both borders on a short screen.
    local max_rows = math.max(3, math.min(preview_max_rows, vim.o.lines - height - 8))
    local total = vim.api.nvim_buf_line_count(source_buf)
    local first = math.max(1, math.min(preview.first, total))
    local last = math.max(first, math.min(preview.last or first, total))
    local start = math.max(1, first - preview_pad)
    local stop = math.min(total, last + preview_pad)
    preview_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[preview_buf].bufhidden = "wipe"
    vim.bo[preview_buf].buftype = "nofile"
    vim.api.nvim_buf_set_lines(
      preview_buf,
      0,
      -1,
      false,
      vim.api.nvim_buf_get_lines(source_buf, start - 1, stop, false)
    )
    -- The preview is the same file, so it gets the same highlighting. The
    -- FileType autocmds of the user's config (treesitter, ftplugins) do the rest.
    vim.bo[preview_buf].filetype = vim.bo[source_buf].filetype
    vim.bo[preview_buf].modifiable = false
    preview_height = math.min(stop - start + 1, max_rows)
    preview_first, preview_last = first, last
    preview_start = start
    preview_loaded = start == 1 and stop == total
  end

  local total_height = height + (preview_height and preview_height + 2 or 0)
  local top = math.max(0, math.floor((vim.o.lines - total_height) / 2) - 1)
  local left = math.max(0, math.floor((vim.o.columns - width) / 2))

  if preview_height and preview then
    preview_win = vim.api.nvim_open_win(preview_buf, false, {
      relative = "editor",
      width = width,
      height = preview_height,
      row = top,
      col = left,
      style = "minimal",
      border = "rounded",
      title = " " .. clip_left(preview.label, width - 4) .. " ",
      title_pos = "center",
    })
    -- One screen row per buffer row, so the fixed height shows every line.
    vim.wo[preview_win].wrap = false
    -- Shown only while the preview has focus, where it marks the scroll offset.
    vim.wo[preview_win].cursorline = true
    -- Open on the comment, centred, so it reads with the code around it.
    local offset = preview_start - 1
    vim.api.nvim_win_set_cursor(preview_win, { math.floor((preview_first + preview_last) / 2) - offset, 0 })
    vim.api.nvim_win_call(preview_win, function()
      vim.cmd("normal! zz")
    end)

    ---Highlight the commented rows. `offset` is how many rows the preview starts
    ---above the comment, so the same call serves the slice and the whole file.
    ---@param mark_offset number
    mark_preview = function(mark_offset)
      if preview.mark == false then
        return
      end
      -- Above treesitter's token captures, so the commented rows read as one
      -- block whatever the file's highlighting does.
      vim.api.nvim_buf_set_extmark(preview_buf, preview_ns, preview_first - 1 - mark_offset, 0, {
        end_row = preview_last - mark_offset,
        hl_group = "RevoirRange",
        priority = 101,
      })
    end

    ---Copy the rest of the file in on first browse. The slice built on open is
    ---enough to read around the comment; a very large file is only duplicated
    ---when the user actually scrolls it.
    load_full_preview = function()
      if preview_loaded then
        return
      end
      local view = vim.api.nvim_win_call(preview_win, function()
        return vim.fn.winsaveview()
      end)
      -- The slice starts at `preview_start`; keep the same rows in view once
      -- the buffer holds the whole file.
      view.lnum = view.lnum + preview_start - 1
      view.topline = view.topline + preview_start - 1
      vim.bo[preview_buf].modifiable = true
      vim.api.nvim_buf_set_lines(preview_buf, 0, -1, false, vim.api.nvim_buf_get_lines(source_buf, 0, -1, false))
      vim.api.nvim_buf_clear_namespace(preview_buf, preview_ns, 0, -1)
      mark_preview(0)
      vim.bo[preview_buf].modifiable = false
      vim.api.nvim_win_call(preview_win, function()
        vim.fn.winrestview(view)
      end)
      preview_loaded = true
    end

    mark_preview(offset)
  end

  ---Dim the code under the float for as long as the popup is open. `RevoirDim`
  ---overrides the syntax foreground at `dim_priority`, leaving backgrounds (diff
  ---colours, comment ranges) intact. Marks are deleted by id, so two open
  ---popups dimming the same buffer do not clear each other's dim.
  local closed = false
  local dimmed = {}
  local dim_group ---@type number|nil
  local function restore_dim()
    for _, mark in ipairs(dimmed) do
      if vim.api.nvim_buf_is_valid(mark.buf) then
        pcall(vim.api.nvim_buf_del_extmark, mark.buf, dim_ns, mark.id)
      end
    end
    dimmed = {}
    if dim_group then
      pcall(vim.api.nvim_del_augroup_by_id, dim_group)
      dim_group = nil
    end
  end

  local dim_seen = {}
  ---Dim the panes `prev_win` belongs to. Re-run when codediff switches files so
  ---a pane buffer that replaced the dimmed one gets dimmed too.
  local function dim_panes()
    if not vim.api.nvim_win_is_valid(prev_win) then
      return
    end
    local ok, targets = pcall(hooks.panes_for_window, prev_win)
    if not ok then
      return
    end
    for _, target in ipairs(targets) do
      if not dim_seen[target] and vim.api.nvim_buf_is_valid(target) then
        dim_seen[target] = true
        local marked, id = pcall(vim.api.nvim_buf_set_extmark, target, dim_ns, 0, 0, {
          end_row = vim.api.nvim_buf_line_count(target),
          hl_group = "RevoirDim",
          priority = dim_priority,
        })
        if marked then
          table.insert(dimmed, { buf = target, id = id })
        end
      end
    end
  end

  local win_config = {
    relative = "editor",
    width = width,
    height = height,
    row = top + (preview_height and preview_height + 2 or 0),
    col = left,
    style = "minimal",
    border = "rounded",
    title = title,
    title_pos = "center",
    footer = footer,
    footer_pos = "center",
  }
  local win = vim.api.nvim_open_win(buf, true, win_config)

  if preview_height then
    dim_panes()
    dim_group = vim.api.nvim_create_augroup("revoir_dim_" .. win, { clear = true })
    vim.api.nvim_create_autocmd("User", {
      group = dim_group,
      pattern = "CodeDiffFileSelect",
      callback = dim_panes,
    })
  end

  if initial_text and initial_text ~= "" then
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(initial_text, "\n"))
  end

  -- Set after opening so FileType autocmds (spell, ...) apply to this window.
  vim.bo[buf].filetype = "markdown"
  vim.cmd("startinsert")

  local index = 0 ---@type number 0 = the draft in the buffer; n = history[n]
  local draft ---@type string|nil

  ---Move focus between the input and the code preview. The preview is read-only
  ---but gets a cursor, so ordinary normal-mode scrolling works there; the toggle
  ---returns to insert mode in the input at its own cursor.
  local function toggle_preview()
    if not (preview_win and vim.api.nvim_win_is_valid(preview_win)) then
      return
    end
    if vim.api.nvim_get_current_win() == preview_win then
      vim.api.nvim_set_current_win(win)
      vim.cmd("startinsert")
    else
      vim.cmd("stopinsert")
      load_full_preview()
      vim.api.nvim_set_current_win(preview_win)
    end
  end

  ---@param text string
  local function set_text(text)
    vim.api.nvim_buf_clear_namespace(buf, reference_ns, 0, -1)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n"))
  end

  ---Return to the popup and insert mode at `cursor`. `startinsert` is applied
  ---on the next main-loop pass, and only then does insert mode accept `col ==
  ---len`; setting the cursor first would clamp an end-of-line position to the
  ---last character, which is exactly the off-by-one this avoids. The popup may
  ---have been closed while a picker was open; then there is nothing to return to.
  ---@param cursor? [number, number] 1-based row, 0-based col of the insertion point
  local function resume_insert(cursor)
    if not vim.api.nvim_win_is_valid(win) then
      return
    end
    vim.api.nvim_set_current_win(win)
    vim.cmd("startinsert")
    if cursor then
      vim.schedule(function()
        if vim.api.nvim_win_is_valid(win) then
          vim.api.nvim_win_set_cursor(win, cursor)
        end
      end)
    end
  end

  ---Insert `text` at `cursor`, staying in insert mode. `hl_len` is the prefix
  ---that gets the reference highlight, so a trailing space stays unhighlighted.
  ---Only single-line references are produced, so the line model is enough.
  ---@param text string
  ---@param cursor [number, number] 1-based row, 0-based col of the insertion point
  ---@param hl_len? number defaults to the whole text
  local function insert_text(text, cursor, hl_len)
    if not (vim.api.nvim_win_is_valid(win) and vim.api.nvim_buf_is_valid(buf)) then
      return
    end
    local row, col = cursor[1], cursor[2]
    local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
    vim.api.nvim_buf_set_lines(buf, row - 1, row, false, { line:sub(1, col) .. text .. line:sub(col + 1) })
    vim.api.nvim_buf_set_extmark(buf, reference_ns, row - 1, col, {
      end_col = col + (hl_len or #text),
      hl_group = "RevoirReference",
    })
    resume_insert({ row, col + #text })
  end

  ---Open the reference picker. `<C-f>` is `i_CTRL-F` in insert mode and a picker
  ---needs the cmdline, so leave insert mode first. The cursor is read before
  ---that: `stopinsert` moves it onto the character before the insertion point,
  ---which would place both the reference and the cursor one column early. The
  ---callback can arrive after the picker closes, hence the schedule.
  local function insert_reference()
    local cursor = vim.api.nvim_win_get_cursor(win)
    vim.cmd("stopinsert")
    vim.schedule(function()
      reference.pick(function(ref)
        vim.schedule(function()
          if ref then
            local token = "@" .. ref
            insert_text(token .. " ", cursor, #token)
          else
            resume_insert(cursor)
          end
        end)
      end)
    end)
  end

  ---One step through the history: +1 is older, -1 moves back toward the draft.
  ---An entry equal to the text already in the buffer is skipped: when the popup
  ---opens on an existing comment, that comment is the draft, and landing on it
  ---first would make the key look broken and hide the rest of the list.
  ---@param delta number +1 older, -1 newer
  local function step(delta)
    if #history == 0 then
      return
    end
    local current = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    if index == 0 and delta > 0 then
      draft = current
    end
    local target = index
    while true do
      local next_index = math.max(0, math.min(#history, target + delta))
      if next_index == target then
        return -- end of the history
      end
      target = next_index
      local shown = target == 0 and (draft or "") or history[target]
      if shown ~= current then
        break
      end
    end
    index = target
    set_text(target == 0 and (draft or "") or history[target] or "")
    vim.cmd("startinsert!")
  end

  ---Return focus to the window that was current before the popup opened.
  local function restore_focus()
    vim.defer_fn(function()
      if prev_win and vim.api.nvim_win_is_valid(prev_win) then
        vim.api.nvim_set_current_win(prev_win)
      end
      vim.cmd("stopinsert")
    end, 10)
  end

  ---Close the popup and preview windows, removing the dim first.
  local function close_window()
    if closed then
      return
    end
    closed = true
    restore_dim()
    if preview_win and vim.api.nvim_win_is_valid(preview_win) then
      vim.api.nvim_win_close(preview_win, true)
    end
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    restore_focus()
  end

  ---Close the popup and pass its text (or nil when empty) to the callback.
  local function submit()
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local text = table.concat(lines, "\n"):gsub("%s+$", "")
    local submitted_kind = mode
    close_window()
    if text ~= "" then
      callback(text, submitted_kind)
    else
      callback(nil, submitted_kind)
    end
  end

  ---Close the popup and pass nil to the callback.
  local function cancel()
    local cancelled_kind = mode
    close_window()
    callback(nil, cancelled_kind)
  end

  ---Cycle change, question, context: a change the agent must apply, a
  ---question asking for its opinion, context background to use only. The
  ---title is the mode, so the cycle never needs a menu.
  local function cycle_kind()
    for i, name in ipairs(kind_cycle) do
      if mode == name then
        mode = kind_cycle[i % #kind_cycle + 1] or mode
        break
      end
    end
    local next_config = vim.tbl_extend("force", win_config, { title = popup_title() })
    vim.api.nvim_win_set_config(win, next_config)
  end

  -- A close outside the mappings (`:q`, `:close`, another plugin) wipes the
  -- input buffer. Finish the whole popup then: closing only the dim would
  -- leave the preview float behind and drop the draft without a word. The
  -- `closed` guard keeps this from firing for the closes `close_window` does.
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      if closed then
        return
      end
      close_window()
      callback(nil, mode)
    end,
  })

  ---@param key "prev_history"|"next_history"|"reference"|"preview"|"toggle_kind" a `RevoirPopupKeys` field name
  ---@param rhs string|fun()
  ---@param desc string
  local function map(key, rhs, desc)
    local lhs ---@type string|false|nil
    lhs = config[key]
    if lhs and lhs ~= "" then
      vim.keymap.set({ "i", "n" }, lhs, rhs, { buffer = buf, noremap = true, desc = desc })
    end
  end

  map("prev_history", function()
    step(1)
  end, "Older comment")
  map("next_history", function()
    step(-1)
  end, "Newer comment")
  map("reference", insert_reference, "Insert a file reference")
  map("preview", toggle_preview, "Browse the code preview")
  map("toggle_kind", cycle_kind, "Cycle comment kind")
  if config.submit and config.submit ~= "" then
    vim.keymap.set({ "i", "n" }, config.submit, submit, { buffer = buf, noremap = true })
  end
  vim.keymap.set("n", "<CR>", submit, { buffer = buf, noremap = true })
  if config.cancel and config.cancel ~= "" then
    vim.keymap.set("n", config.cancel, cancel, { buffer = buf, noremap = true })
  end
  vim.keymap.set("n", "q", cancel, { buffer = buf, noremap = true })

  if preview_win then
    if config.preview and config.preview ~= "" then
      vim.keymap.set("n", config.preview, toggle_preview, { buffer = preview_buf, noremap = true })
    end
    if config.cancel and config.cancel ~= "" then
      vim.keymap.set("n", config.cancel, cancel, { buffer = preview_buf, noremap = true })
    end
    vim.keymap.set("n", "q", cancel, { buffer = preview_buf, noremap = true })
  end
end

return M
