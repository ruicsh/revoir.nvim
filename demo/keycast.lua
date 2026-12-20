-- On-screen key display for the demo recording (demo/demo.tape): only the
-- keys that invoke a `:Revoir` command, in a bold float at bottom right.
-- A key sequence is shown when it completes a mapping whose target is a
-- `:Revoir` command (checked against the live mappings, so it follows the
-- recording config), when a `:Revoir ...` command is typed on the cmdline,
-- or when it completes a buffer-local mapping of a Revoir popup (the
-- comment popup, its code preview, or the send preview). Navigation and
-- prose are not shown. Loaded only by demo/run.sh; not part of the plugin.

local max_width = 64
local idle_ms = 2500
local min_width = 16

local buf = vim.api.nvim_create_buf(false, true)
vim.bo[buf].bufhidden = "hide"
vim.bo[buf].buftype = "nofile"

local win ---@type number|nil
local win_tab ---@type number|nil
local text = ""
local generation = 0

---Notation for one typed key, for matching against mapping lhs text:
---printable keys as themselves, special keys in <> notation (`<C-s>`,
---`<Esc>`, `<Space>`).
---@param key string raw typed key from `vim.on_key`
---@return string
local function label(key)
  local translated = vim.fn.keytrans(key)
  if translated:sub(1, 1) ~= "<" then
    return translated
  end
  -- `keytrans` renders ctrl letters upper-case; popup hints write them
  -- lower-case (`<C-s>`), so match that spelling.
  return (translated:gsub("^<C%-(%a)>$", function(letter)
    return "<C-" .. letter:lower() .. ">"
  end))
end

---Bold highlight for the key text, (re)defined on colorscheme change since
---loading a scheme clears custom groups.
vim.api.nvim_set_hl(0, "DemoKeycast", { bold = true })

local hl_ns = vim.api.nvim_create_namespace("demo.keycast.text")

local function render()
  local display = text
  if vim.fn.strdisplaywidth(display) > max_width then
    local tail = vim.fn.strchars(text) - (max_width - 1)
    display = "…" .. vim.fn.strcharpart(text, tail)
  end
  -- Centered on the middle of three rows, in a snug pill at least
  -- `min_width` wide: with only a few short tokens on display, bold
  -- centered text in a tight pill reads best at GIF size.
  local width = math.max(min_width, vim.fn.strdisplaywidth(display) + 2)
  local pad_total = width - vim.fn.strdisplaywidth(display)
  local pad_left = math.floor(pad_total / 2)
  local padded = string.rep(" ", pad_left) .. display .. string.rep(" ", pad_total - pad_left)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "", padded, "" })
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, hl_ns, 0, -1)
  vim.api.nvim_buf_set_extmark(buf, hl_ns, 1, 0, { end_col = #padded, hl_group = "DemoKeycast" })

  ---@type table<string, unknown>
  local config = {
    border = "rounded",
    col = math.max(0, vim.o.columns - width - 3),
    focusable = false,
    height = 3,
    relative = "editor",
    row = math.max(0, vim.o.lines - 6),
    style = "minimal",
    title = " keys ",
    title_pos = "left",
    width = width,
    zindex = 60,
  }
  -- A float belongs to the tabpage it was created in: after a tab switch
  -- (the demo's :CodeDiff opens a new tab) it still exists but is hidden
  -- there, so close it and create a fresh one in the current tab.
  local tab = vim.api.nvim_get_current_tabpage()
  if win and win_tab ~= tab then
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
    win = nil
  end
  if win and vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_set_config(win, config)
  else
    win = vim.api.nvim_open_win(buf, false, config)
    win_tab = tab
  end
end

---Clear the display once `idle_ms` passes with no keys. The generation
---counter turns each scheduled clear into a no-op when a newer key arrived.
---@param gen number generation captured when the clear was scheduled
local function clear(gen)
  if gen ~= generation then
    return
  end
  text = ""
  if win and vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_close(win, true)
  end
  win = nil
  win_tab = nil
end

---Whether `value` contains the string "revoir" within a small depth and
---visit budget. Used on lazy.nvim key-callback upvalues, whose `keys`
---upvalue holds the mapping spec (`rhs = "<cmd>Revoir preview<cr>"`) even
---when the installed mapping has an empty rhs and a generic description.
---@param value unknown
---@return boolean
local function contains_revoir(value)
  local seen = {} ---@type table<table, boolean>
  local budget = { n = 128 }
  ---@param v unknown
  ---@param depth number
  ---@return boolean
  local function walk(v, depth)
    if type(v) == "string" then
      return v:lower():find("revoir", 1, true) ~= nil
    end
    if type(v) ~= "table" or depth <= 0 or seen[v] then
      return false
    end
    seen[v] = true
    for _, item in pairs(v) do
      budget.n = budget.n - 1
      if budget.n < 0 then
        return false
      end
      if walk(item, depth - 1) then
        return true
      end
    end
    return false
  end
  return walk(value, 3)
end

---Whether a `maparg` result is a global mapping to a `:Revoir` command:
---by rhs, by description, or by the lazy `keys` upvalue of its callback.
---@param map table<string, unknown>
---@return boolean
local function is_revoir_map(map)
  if type(map) ~= "table" or next(map) == nil or map.buffer ~= 0 then
    return false
  end
  local rhs = tostring(map.rhs or "")
  if rhs:lower():find("revoir", 1, true) then
    return true
  end
  local desc = tostring(map.desc or "")
  if desc:lower():find("revoir", 1, true) then
    return true
  end
  local cb = map.callback
  if type(cb) == "function" then
    local i = 1
    while true do
      local ok, name, value = pcall(debug.getupvalue, cb, i)
      if not ok or not name then
        break
      end
      if name == "keys" and contains_revoir(value) then
        return true
      end
      i = i + 1
    end
  end
  return false
end

---Descriptions of the popup mappings that carry one (popup.lua and
---preview.lua). Submit/cancel keys are mapped without a description, so a
---popup buffer is recognized by these instead, and then all of its
---buffer-local keys count as popup commands.
local popup_descs = {
  ["Browse the code preview"] = true,
  ["Close preview"] = true,
  ["Cycle comment kind"] = true,
  ["Edit comment"] = true,
  ["Insert a file reference"] = true,
  ["Newer comment"] = true,
  ["Older comment"] = true,
  ["Select all comments"] = true,
  ["Select no comments"] = true,
  ["Send selected comments"] = true,
  ["Toggle comment"] = true,
}

local popup_buffers = {} ---@type table<number, boolean>

---Mark `bufnr` as a Revoir popup buffer when it is a nofile buffer holding
---the popup's described mappings, plus any companion nofile float in the
---tab (the popup's code preview, whose toggle/cancel keys carry no
---description either).
---@param bufnr number
local function mark_popup_buffer(bufnr)
  if popup_buffers[bufnr] or not vim.api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].buftype ~= "nofile" then
    return
  end
  for _, mode in ipairs({ "i", "n" }) do
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr, mode)) do
      if m.desc and popup_descs[m.desc] then
        popup_buffers[bufnr] = true
        local tab = vim.api.nvim_get_current_tabpage()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
          local b = vim.api.nvim_win_get_buf(w)
          if
            b ~= bufnr
            and vim.api.nvim_win_get_config(w).relative ~= ""
            and vim.bo[b].buftype == "nofile"
            and (#vim.api.nvim_buf_get_keymap(b, "n") > 0 or #vim.api.nvim_buf_get_keymap(b, "i") > 0)
          then
            popup_buffers[b] = true
          end
        end
        return
      end
    end
  end
end

---Whether a `maparg` result is a buffer-local key of a marked popup buffer.
---@param map table<string, unknown>
---@param bufnr number
---@return boolean
local function is_popup_map(map, bufnr)
  return type(map) == "table" and map.buffer == 1 and popup_buffers[bufnr] == true
end

local max_recent = 6
local recent = {} ---@type string[] notation tokens since the last completed mapping

---Display form of a mapped token: a leading localleader character (the
---recording config maps it to `,`) is spelled `<localleader>`, the name
---viewers' own configs use, instead of the bare character.
---@param token string
---@return string
local function display_token(token)
  local leader = vim.g.maplocalleader
  if type(leader) ~= "string" or leader == "" then
    return token
  end
  if token:sub(1, #leader) == leader then
    return "<localleader>" .. token:sub(#leader + 1)
  end
  local notation = vim.fn.keytrans(leader)
  if notation ~= leader and token:sub(1, #notation) == notation then
    return "<localleader>" .. token:sub(#notation + 1)
  end
  return token
end

---Append one shown token to the trail and (re)draw, restarting the idle
---clear. Tokens are separated by two spaces.
---@param token string
local function append_token(token)
  token = display_token(token)
  if text ~= "" then
    text = text .. "  "
  end
  text = text .. token
  generation = generation + 1
  local gen = generation
  vim.defer_fn(function()
    clear(gen)
  end, idle_ms)
  if not pcall(render) then
    win = nil
  end
end

local ns = vim.api.nvim_create_namespace("demo.keycast")
vim.on_key(function(_, typed)
  -- Keys produced by a mapping have no typed input; showing the expansion
  -- would display the mapping's rhs instead of the key that was pressed.
  if not typed or typed == "" then
    return
  end
  local mode = vim.fn.mode()

  -- A `:Revoir ...` command typed on the cmdline invokes a Revoir command
  -- directly; show it whole. Other cmdline input is not a mapped key.
  if mode == "c" then
    recent = {}
    if typed == "\r" or typed == "\n" then
      local line = vim.fn.getcmdline()
      if vim.fn.getcmdtype() == ":" and (line == "Revoir" or line:sub(1, 7) == "Revoir ") then
        append_token(":" .. line .. "<CR>")
      end
    end
    return
  end

  -- Normal/visual/select keystrokes can complete the demo config's global
  -- Revoir mappings; insert keystrokes can complete the popup's own keys.
  -- Anything else resets the match.
  local eligible = mode == "n"
    or mode == "i"
    or mode == "v"
    or mode == "V"
    or mode == "\22"
    or mode == "s"
    or mode == "S"
  if not eligible then
    recent = {}
    return
  end

  local bufnr = vim.api.nvim_get_current_buf()
  mark_popup_buffer(bufnr)

  local token = label(typed)
  table.insert(recent, token)
  while #recent > max_recent do
    table.remove(recent, 1)
  end

  -- The longest suffix of recent keys that is exactly a mapping is the
  -- mapping that just fired (if any): show it when it targets `:Revoir`
  -- or belongs to a popup buffer, and clear the match either way so its
  -- keys cannot retrigger a suffix.
  local map_mode = (mode == "n" and "n") or (mode == "i" and "i") or "v"
  for len = #recent, 1, -1 do
    local candidate = table.concat(recent, "", #recent - len + 1)
    local map = vim.fn.maparg(candidate, map_mode, false, true)
    if type(map) == "table" and next(map) ~= nil then
      local shown = is_revoir_map(map) or is_popup_map(map, bufnr)
      recent = {}
      if shown then
        append_token(candidate)
      elseif len == 1 and mode ~= "i" and popup_buffers[bufnr] and token:sub(1, 1) == "<" then
        -- An unmapped special key pressed inside a popup buffer (the code
        -- preview's <C-d>/<C-u> scrolling) is still a popup command.
        append_token(token)
      end
      return
    end
  end

  -- No mapping matched at all: the same preview fallback for special keys.
  if mode ~= "i" and popup_buffers[bufnr] and token:sub(1, 1) == "<" then
    recent = {}
    append_token(token)
  end
end, ns)

vim.api.nvim_create_autocmd("VimResized", {
  group = vim.api.nvim_create_augroup("demo.keycast", { clear = true }),
  callback = function()
    if win and vim.api.nvim_win_is_valid(win) then
      pcall(render)
    end
  end,
})

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("demo.keycast.colors", { clear = true }),
  callback = function()
    vim.api.nvim_set_hl(0, "DemoKeycast", { bold = true })
  end,
})
