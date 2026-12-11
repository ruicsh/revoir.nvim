-- Run with `make test` (nvim --headless -l tests/test_revoir.lua).
--
-- The suite is split by area under tests/revoir/. Specs share one Neovim
-- process and one throwaway repository, so they run in this order: later specs
-- continue the store and mock state the earlier ones leave behind.
vim.opt.rtp:append(vim.fn.getcwd())

local spec_dir = vim.fn.getcwd() .. "/tests/revoir"
local support = dofile(spec_dir .. "/support.lua")

local specs = {
  "store",
  "marks",
  "send",
  "hooks",
  "diffview",
  "minigit",
  "popup",
  "workspace",
  "notes",
  "health",
}

local function main()
  local t = support.new()
  for _, name in ipairs(specs) do
    local spec = dofile(spec_dir .. "/" .. name .. "_spec.lua")
    spec(t)
  end
  support.teardown(t)
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  io.stderr:write("revoir tests failed: " .. tostring(err) .. "\n")
  os.exit(1)
end
print("revoir tests: OK")
os.exit(0)
