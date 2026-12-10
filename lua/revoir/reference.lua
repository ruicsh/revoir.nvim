local M = {}

local notify = require("revoir.notify").notify
local store = require("revoir.store")

---User-supplied picker. It owns the UI and calls `cb` with a repository-relative
---file path, or with nil when cancelled. `false` disables the action.
---@type fun(cb: fun(file: string|nil))|nil
local hook

local disabled = false

---@param fn? fun(cb: fun(file: string|nil))|false
function M.setup(fn)
  disabled = fn == false
  hook = type(fn) == "function" and fn or nil
end

---Repository files, tracked and untracked, relative to the repo root. That is
---the path space comments and `location.format` already use. `git` runs
---asynchronously so a large repository does not stall the popup.
---@param cb fun(files: string[]|nil)
local function repo_files(cb)
  local root = store.root()
  if not root then
    cb(nil)
    return
  end
  vim.system(
    { "git", "-C", root, "ls-files", "--cached", "--others", "--exclude-standard" },
    { text = true },
    function(out)
      vim.schedule(function()
        if out.code ~= 0 then
          cb(nil)
          return
        end
        cb(vim.split(out.stdout, "\n", { trimempty = true }))
      end)
    end
  )
end

---Default picker: `vim.ui.select`, so any installed override (telescope-ui-select,
---fzf-lua, snacks, dressing) takes over without a dependency.
---@param cb fun(file: string|nil)
local function default(cb)
  repo_files(function(files)
    if not files or #files == 0 then
      notify("No repository files to reference", vim.log.levels.WARN)
      cb(nil)
      return
    end

    vim.ui.select(files, { prompt = "Reference a file:" }, function(file)
      cb(file)
    end)
  end)
end

---Run the configured picker. The hook may be asynchronous; `cb` is called once,
---whatever the picker returns.
---@param cb fun(file: string|nil)
function M.pick(cb)
  if disabled then
    cb(nil)
    return
  end

  local done = false
  ---@param file string|nil
  local function finish(file)
    if done then
      return
    end
    done = true
    if file ~= nil and (type(file) ~= "string" or vim.trim(file) == "") then
      notify("Reference picker returned no file", vim.log.levels.ERROR)
      file = nil
    end
    cb(file)
  end

  local ok, err = pcall(hook or default, finish)
  if not ok then
    notify("Reference picker failed: " .. tostring(err), vim.log.levels.ERROR)
    finish(nil)
  end
end

return M
