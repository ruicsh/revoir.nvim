-- Pane focus and :checkhealth revoir.
return function(t)
  local hooks = require("revoir.hooks")
  local eq = t.eq

  -- Opening an explorer session leaves the cursor in the file list; revoir
  -- only moves into the diff pane when no panel owns the focus.
  local pane = vim.api.nvim_get_current_win()
  vim.cmd("vsplit")
  local other = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(pane)
  local fake_lifecycle = {
    get_panel_view = function()
      return { winid = pane, is_hidden = false }
    end,
    get_session = function()
      return { modified_win = other }
    end,
  }
  hooks._focus_modified_pane(fake_lifecycle, 0)
  eq(vim.api.nvim_get_current_win(), pane, "explorer mode keeps focus in the file list")
  fake_lifecycle.get_panel_view = function()
    return { winid = pane, is_hidden = true }
  end
  hooks._focus_modified_pane(fake_lifecycle, 0)
  eq(vim.api.nvim_get_current_win(), other, "a hidden panel lets the diff pane take focus")
  vim.api.nvim_set_current_win(pane)
  fake_lifecycle.get_panel_view = function()
    return nil
  end
  hooks._focus_modified_pane(fake_lifecycle, 0)
  eq(vim.api.nvim_get_current_win(), other, "without a panel the diff pane takes focus")
  vim.api.nvim_win_close(other, true)

  -- :checkhealth revoir names the plugin internals revoir depends on, so a
  -- codediff API change reports "get_session is missing" instead of failing
  -- later on :CodeDiff. A stub lifecycle with no get_session must surface as an
  -- error naming it.
  local health = require("revoir.health")
  local report = { sections = {}, errors = {} }
  local function record(level)
    return function(msg)
      if level == "start" then
        report.sections[msg] = true
      elseif level == "error" then
        table.insert(report.errors, msg)
      end
    end
  end
  local out = {
    start = record("start"),
    ok = record("ok"),
    warn = record("warn"),
    error = record("error"),
    info = record("info"),
  }

  local key = "codediff.ui.lifecycle"
  local saved_preload, saved_loaded = package.preload[key], package.loaded[key]
  package.preload[key] = function()
    return { get_buffers = function() end }
  end
  package.loaded[key] = nil
  local checked, check_err = pcall(health.check, out)
  package.preload[key], package.loaded[key] = saved_preload, saved_loaded
  assert(checked, ":checkhealth revoir must not raise: " .. tostring(check_err))

  for _, section in ipairs({
    "Neovim",
    "git",
    "codediff.nvim",
    "diffview.nvim",
    "fugitive (vim-fugitive)",
    "mini.git",
    "sidekick.nvim (send)",
  }) do
    assert(report.sections[section], "health check reports the " .. section .. " section")
  end
  local named
  for _, msg in ipairs(report.errors) do
    if msg:find("get_session", 1, true) then
      named = msg
      break
    end
  end
  assert(named, "a missing codediff lifecycle function is reported by name")
end
