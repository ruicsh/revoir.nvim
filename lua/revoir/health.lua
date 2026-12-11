---`:checkhealth revoir` — report the versions and plugin internals revoir reads.
---
---revoir leans on codediff's lifecycle, diffview's views, and fugitive's
---status buffer. When either changes shape, the failure surfaces later as a
---cryptic error on `:CodeDiff` or `:DiffviewOpen`, not as "the plugin changed
---its API". This check names the missing function instead.
local M = {}

local MIN_NVIM = "0.10"

---codediff functions revoir calls unconditionally. A missing one breaks the
---codediff source outright.
local LIFECYCLE_REQUIRED = {
  "get_session",
  "get_git_context",
  "get_buffers",
  "get_paths",
  "get_windows",
}

---codediff functions revoir calls only when present; their absence degrades a
---feature instead of breaking review. `any` lists alternatives: one is enough.
local LIFECYCLE_OPTIONAL = {
  { any = { "get_explorer", "get_panel" }, feature = "jumping to a comment from the explorer" },
  { any = { "get_panel_view" }, feature = "keeping focus in a visible panel" },
}

---Health API used to be `report_*`; keep working on both shapes.
---@return table
local function reporter()
  local h = vim.health or require("health")
  return {
    start = h.start or h.report_start,
    ok = h.ok or h.report_ok,
    warn = h.warn or h.report_warn,
    error = h.error or h.report_error,
    info = h.info or h.report_info,
  }
end

---@param out table
local function nvim_check(out)
  out.start("Neovim")
  if vim.fn.has("nvim-" .. MIN_NVIM) == 1 then
    out.ok("Neovim >= " .. MIN_NVIM)
  else
    out.error("Neovim >= " .. MIN_NVIM .. " is required", {
      "revoir.nvim uses APIs added in " .. MIN_NVIM .. "; upgrade Neovim.",
    })
  end
end

---@param out table
local function git_check(out)
  out.start("git")
  if vim.fn.executable("git") ~= 1 then
    out.error("git not found in PATH", {
      "revoir reads branches, diffs, and file contents through git; install it.",
    })
    return
  end
  local version = vim.fn.systemlist({ "git", "--version" })
  if vim.v.shell_error ~= 0 or not version[1] then
    out.warn("git found but `git --version` failed")
    return
  end
  out.ok(version[1])
end

---@param out table
---@param mod any module under test, from an unchecked `pcall(require, ...)`
---@param name string
---@param label string
local function require_function(out, mod, name, label)
  if type(mod[name]) == "function" then
    out.ok(label .. "." .. name .. "()")
    return true
  end
  out.error(string.format("%s.%s() is missing (API changed)", label, name), {
    "revoir.nvim expects " .. label .. " to provide " .. name .. "().",
    "Update revoir.nvim or pin the plugin to a supported version.",
  })
  return false
end

---@param out table
local function codediff_check(out)
  out.start("codediff.nvim")
  local has_core = (pcall(require, "codediff"))
  local ok, lifecycle = pcall(require, "codediff.ui.lifecycle")
  if not ok then
    if has_core then
      out.error("codediff.nvim is installed but codediff.ui.lifecycle is missing", {
        "revoir.nvim reads sessions, panes, and revisions from that module.",
        "Update revoir.nvim or pin codediff.nvim to a supported version.",
      })
    else
      out.warn("codediff.nvim not found (optional)", {
        "Install codediff.nvim to review :CodeDiff sessions.",
      })
    end
    return
  end
  out.ok("codediff.ui.lifecycle found")

  for _, name in ipairs(LIFECYCLE_REQUIRED) do
    require_function(out, lifecycle, name, "codediff.ui.lifecycle")
  end
  for _, optional in ipairs(LIFECYCLE_OPTIONAL) do
    local present = false
    for _, name in ipairs(optional.any) do
      present = present or type(lifecycle[name]) == "function"
    end
    if not present then
      out.warn(
        string.format(
          "codediff.ui.lifecycle has none of %s; %s is unavailable",
          table.concat(optional.any, ", "),
          optional.feature
        )
      )
    end
  end

  local ok_vf, virtual_file = pcall(require, "codediff.core.virtual_file")
  if not ok_vf then
    out.warn("codediff.core.virtual_file not found; inline layout may not resolve file paths", {
      "This module maps codediff:// buffers back to files on disk.",
    })
  else
    require_function(out, virtual_file, "parse_url", "codediff.core.virtual_file")
  end

  local ok_tree, tree = pcall(require, "codediff.ui.explorer.tree")
  if not ok_tree then
    out.warn("codediff.ui.explorer.tree not found; jumping to a comment from the explorer is unavailable")
  else
    require_function(out, tree, "get_all_files", "codediff.ui.explorer.tree")
  end
end

---@param out table
local function fugitive_check(out)
  out.start("fugitive (vim-fugitive)")
  local has_worktree = vim.fn.exists("*FugitiveWorkTree") == 1
  local has_command = vim.fn.exists(":Git") == 2
  if not has_worktree and not has_command then
    out.warn("vim-fugitive not found (optional)", {
      "Install vim-fugitive to review :Git status buffers.",
    })
    return
  end
  out.ok("vim-fugitive found")
  if not has_worktree then
    out.error("FugitiveWorkTree() is missing (API changed)", {
      "revoir.nvim uses it to key comments to the right repository.",
      "Update revoir.nvim or pin vim-fugitive to a supported version.",
    })
  end
  if not has_command then
    out.warn(":Git command is missing; the status buffer may not be available")
  end
end

---@param out table
local function minigit_check(out)
  out.start("mini.git")
  -- mini.git registers the `MiniGit` global on setup and creates `:Git`.
  -- The source reads only its buffer names and events, never its Lua API,
  -- so a missing global is the whole diagnosis.
  if _G.MiniGit == nil then
    out.warn("mini.git not found (optional)", {
      "Install mini.nvim (or mini.git) and call require('mini.git').setup() to review :Git output buffers.",
    })
    return
  end
  out.ok("mini.git found; :Git output buffers are review surfaces")
  if vim.fn.exists(":Git") ~= 2 then
    out.warn(":Git command is missing; mini.git output buffers may not be available")
  end
end

---diffview functions revoir calls to find the current view and its panes.
local DIFFVIEW_REQUIRED = {
  "get_current_view",
  "tabpage_to_view",
}

---@param out table
local function diffview_check(out)
  out.start("diffview.nvim")
  local has_core = (pcall(require, "diffview"))
  local ok, lib = pcall(require, "diffview.lib")
  if not ok then
    if has_core then
      out.error("diffview.nvim is installed but diffview.lib is missing", {
        "revoir.nvim reads views and panes from that module.",
        "Update revoir.nvim or pin diffview.nvim to a supported version.",
      })
    else
      out.warn("diffview.nvim not found (optional)", {
        "Install diffview.nvim to review :DiffviewOpen sessions.",
      })
    end
    return
  end
  out.ok("diffview.lib found")

  for _, name in ipairs(DIFFVIEW_REQUIRED) do
    require_function(out, lib, name, "diffview.lib")
  end

  local ok_rev, rev = pcall(require, "diffview.vcs.rev")
  if not ok_rev or type(rev) ~= "table" or type(rev.RevType) ~= "table" then
    out.warn("diffview.vcs.rev not found; revision scopes fall back to built-in values", {
      "revoir.nvim reads rev types there to name staged, commit, and conflict scopes.",
    })
  else
    out.ok("diffview.vcs.rev.RevType found")
  end
end

---@param out table
local function sidekick_check(out)
  if require("revoir.send").has_sink() then
    out.start("send sink")
    out.ok("a custom send sink is configured; sidekick.nvim is not required")
    return
  end
  out.start("sidekick.nvim (send)")
  local ok, cli = pcall(require, "sidekick.cli")
  if not ok then
    out.info("sidekick.nvim not found (optional); comments can be written but not sent")
    return
  end
  out.ok("sidekick.cli found")
  require_function(out, cli, "send", "sidekick.cli")
  -- Positions degrade to the plain `file:line` text when this module is gone,
  -- so its absence is a warning, not a broken send.
  local ok_loc, location = pcall(require, "sidekick.cli.context.location")
  if not ok_loc then
    out.warn("sidekick.cli.context.location not found; file references fall back to plain text")
  else
    require_function(out, location, "get", "sidekick.cli.context.location")
  end
end

---Entry point for `:checkhealth revoir`.
---@param out? table health reporter; tests pass a stub
function M.check(out)
  out = out or reporter()
  nvim_check(out)
  git_check(out)
  codediff_check(out)
  diffview_check(out)
  fugitive_check(out)
  minigit_check(out)
  sidekick_check(out)
end

return M
