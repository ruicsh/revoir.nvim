local M = {}

---A source turns a buffer into review positions and owns the parts that differ
---between git plugins: how a cursor becomes `file:line`, how its comments are
---drawn, and how a comment is jumped to.
---
---Add another plugin by dropping a module in this directory and listing it in
---`modules`. A source must provide `matches`, `position`, `refresh`, and
---`jump`; `range` is optional and lets a multi-line selection map to file
---lines, and `repo_root` lets the store key off the right repository.
---
---Sources must not share a mechanism, only this contract. Anything that cannot
---be reduced to `{ file, line, side, scope }` is not a source: forge review
---plugins (octo, gitlab.nvim) own thread identity on the server, so routing
---them through this local store would desynchronize.
---
---@class RevoirSource
---@field name string
---@field matches fun(bufnr: number): boolean
---@field position fun(bufnr: number): RevoirPosition|nil
---@field range? fun(start_row: number, end_row: number): { file: string, line: number, end_line: number|nil, side: "old"|"new", scope: string|nil }|nil
---@field refresh fun(bufnr: number)
---@field row? fun(comment: RevoirComment): number|nil buffer row showing a comment
---@field rows? fun(comment: RevoirComment): number|nil, number|nil first and last
---  buffer rows of a comment whose buffer holds the file content
---@field jump fun(comment: RevoirComment): boolean returns true when handled
---@field repo_root? fun(bufnr?: number): string|nil
---@field attach? fun(bufnr: number) start tracking a buffer; note surfaces only
---@field note_surface? boolean the buffer is an ordinary file, so `:Revoir note`
---  adds or edits a line note instead of the diff add key

---Order matters only when two sources could claim the same buffer. `codediff`
---and `diffview` are tab-scoped, `fugitive` is filetype-scoped, and `minigit`
---is name-scoped (`minigit://` buffers), so they cannot overlap. `buffer` is
---last: any normal file in the repository is a
---note surface, but a diff pane or a status buffer must resolve to its own
---source first. A diffview local pane shows the real file buffer, so it must
---win over `buffer` while its tab is current.
local modules = {
  "revoir.sources.fugitive",
  "revoir.sources.codediff",
  "revoir.sources.diffview",
  "revoir.sources.minigit",
  "revoir.sources.buffer",
}

---@type RevoirSource[]|nil
local sources = nil

---@return RevoirSource[]
local function all()
  if not sources then
    sources = {}
    for _, name in ipairs(modules) do
      local ok, source = pcall(require, name)
      if ok then
        table.insert(sources, source)
      end
    end
  end
  return sources
end

---Source that owns `bufnr`, or nil when the buffer is not a review surface.
---@param bufnr? number defaults to the current buffer
---@return RevoirSource|nil
function M.resolve(bufnr)
  bufnr = bufnr or 0
  if bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  for _, source in ipairs(all()) do
    local ok, matched = pcall(source.matches, bufnr)
    if ok and matched then
      return source
    end
  end
  return nil
end

---Jump to a comment. The current source gets the first chance, since a comment
---list opened from one review surface usually targets that surface.
---@param comment RevoirComment
---@return boolean handled
function M.jump(comment)
  local current = M.resolve()
  if current then
    local ok, handled = pcall(current.jump, comment)
    if ok and handled then
      return true
    end
  end
  for _, source in ipairs(all()) do
    if source ~= current then
      local ok, handled = pcall(source.jump, comment)
      if ok and handled then
        return true
      end
    end
  end
  return false
end

return M
