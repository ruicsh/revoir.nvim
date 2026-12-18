local M = {}

local store = require("revoir.store")
local marks = require("revoir.marks")
local location = require("revoir.location")

---@class RevoirSendOpts
---@field tool? string sidekick tool name; nil uses sidekick's current tool
---@field extra? string|fun(default: string): string|nil extra header paragraph,
---  or a function that receives the built header and returns the one to use
---@field sink? fun(text: string, done: fun(ok?: boolean, err?: string)): boolean|nil receives
---  the markdown payload instead of sidekick; call `done` once it is delivered

---@type RevoirSendOpts
local opts = {}

local notify = require("revoir.notify").notify

---Configure the send target. `tool` is a sidekick tool name (e.g. `copilot`);
---when nil, sidekick uses whichever tool it has selected. `extra` appends to
---the payload header, or as a function receives the built header and returns the
---one to use. `sink` replaces sidekick entirely and receives the markdown
---payload (call `done` once it is delivered), so comments can go to a clipboard,
---another agent, or a pane.
---@param o? RevoirSendOpts
function M.setup(o)
  opts = o or {}
end

---True when a custom sink replaced sidekick; the health check and the send
---message use it so a sink-only setup never claims a missing dependency.
---@return boolean
function M.has_sink()
  return opts.sink ~= nil
end

---Uppercase the first character of `text`.
---@param text string
---@return string
local function capitalize(text)
  return text:sub(1, 1):upper() .. text:sub(2)
end

---Explain `~` only when an old-side comment is present: inline diffs cannot
---produce one, and the clause is noise there. The first sentence says what to
---do with the list: without it an agent reads the comments as a review request
---and answers with a review instead of changing the code. A question comment
---inverts that for its item only: the header says to answer it, not apply it.
---Context inverts it further: background to use, neither applied nor answered.
---When more than one comment is sent and any carries a quote, name the quote
---as the anchor: an earlier edit can move the line a later reference points
---at. The rest of the header names the state the line numbers refer to, so
---the agent reads the right tree.
---@param all RevoirComment[]
---@return string
local function header(all)
  local heads, seen, quoted, questions, contexts, has_old = {}, {}, false, 0, 0, false
  for _, comment in ipairs(all) do
    if (comment.side or "new") == "old" then
      has_old = true
    end
    if store.is_question(comment) then
      questions = questions + 1
    end
    if store.is_context(comment) then
      contexts = contexts + 1
    end
    if comment.excerpt then
      quoted = true
    end
    if comment.head and not seen[comment.head] then
      seen[comment.head] = true
      table.insert(heads, comment.head)
    end
  end
  -- A question asks for an opinion, not a change, and context is background
  -- only: say so in the header and tag each one, so a mixed send never reads
  -- as all-directives.
  local old_side = has_old and " (`~` = old side)" or ""
  local changes = #all - questions - contexts
  -- One directive per kind present: the plain wording when every comment is
  -- that kind, the tagged wording in a mixed send. The noun phrase lists the
  -- kinds present, so a mixed header names each obligation it then states.
  local directives = {
    {
      noun = "comments",
      count = changes,
      all = "apply each one to the code",
      some = "apply each change comment to the code",
    },
    {
      noun = "questions",
      count = questions,
      all = "answer each one; do not change the code for them",
      some = "answer each comment tagged [question] and do not change the code for those",
    },
    {
      noun = "context",
      count = contexts,
      all = "use each one as background only; do not change the code for them, do not answer them",
      some = "use each comment tagged [context] as background only and do not change the code or answer for those",
    },
  }
  ---@type string[]
  local nouns = {}
  ---@type string[]
  local clauses = {}
  for _, directive in ipairs(directives) do
    if directive.count > 0 then
      table.insert(nouns, directive.noun)
      table.insert(clauses, directive.count == #all and directive.all or directive.some)
    end
  end
  if #nouns == 0 then
    nouns = { "comments" }
    clauses = { "apply each one to the code" }
  end
  local noun_text = nouns[1] or "comments"
  if #nouns == 2 then
    noun_text = nouns[1] .. " and " .. nouns[2]
  elseif #nouns == 3 then
    noun_text = nouns[1] .. ", " .. nouns[2] .. ", and " .. nouns[3]
  end
  clauses[1] = capitalize(clauses[1] or "")
  local first = string.format(
    "%s from a code review%s. %s; do not review the code.",
    capitalize(noun_text),
    old_side,
    table.concat(clauses, "; ")
  )
  local anchor = ""
  if #all > 1 and quoted then
    anchor =
      "\nLine numbers refer to the reviewed state; match the quoted line, since an earlier edit can move a later line."
  end
  local branch = store.branch()
  local where = branch and branch ~= "HEAD" and string.format(" on branch %s", branch) or ""
  local at = ""
  if #heads == 1 then
    at = string.format("\nComments were made against HEAD %s%s.", heads[1], where)
  elseif #heads > 1 then
    -- Comments from several commits: naming the current branch would overclaim.
    at = string.format("\nComments were made against HEAD %s.", table.concat(heads, ", "))
  end
  local text = first .. anchor .. at
  -- A string is an extra paragraph after the built header; a function owns the
  -- whole header, so a project can reword the instruction without forking.
  local extra = opts.extra
  if type(extra) == "function" then
    local ok, res = pcall(extra, text)
    if not ok then
      notify("send.extra failed: " .. tostring(res), vim.log.levels.WARN)
    elseif type(res) == "string" and res ~= "" then
      return res
    end
    return text
  end
  if type(extra) == "string" and extra ~= "" then
    return text .. "\n" .. extra
  end
  return text
end

---The code the comment was written on, quoted under it, or nil when there is
---nothing to quote. A range quotes its block, so the agent can match more than
---the first line; trailing whitespace is dropped and a blank line quotes
---nothing.
---@param comment RevoirComment
---@return string[]|nil
local function quote(comment)
  if comment.block and #comment.block > 0 then
    local out, any = {}, false
    for _, text in ipairs(comment.block) do
      text = text:gsub("%s+$", "")
      if text ~= "" then
        any = true
      end
      table.insert(out, text == "" and ">" or "> " .. text)
    end
    if not any then
      return nil
    end
    local total = (comment.end_line or comment.line) - comment.line + 1
    if total > #comment.block then
      table.insert(out, string.format("> ... (%d more lines)", total - #comment.block))
    end
    return out
  end
  if not comment.excerpt then
    return nil
  end
  local text = comment.excerpt:gsub("%s+$", "")
  if text == "" then
    return nil
  end
  return { "> " .. text }
end

---Comment text indented as list-item body lines. Line breaks stay: a comment
---written over several lines (a code snippet, a list) reaches the agent as
---written instead of flattened into one line.
---@param text string
---@return string[]
local function indented(text)
  local out = {}
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    table.insert(out, "   " .. line)
  end
  return out
end

---A file read and parsed once per send, so every comment in it reuses the tree.
---`root` is nil when no parser matched the file.
---@class RevoirParsedFile
---@field lines string[]
---@field source? string
---@field root? any treesitter node

---Node types whose `name` field is the symbol a line belongs to. A list keeps
---the lookup language-agnostic; a grammar that names things differently simply
---yields no symbol instead of an error.
local symbol_types = {
  ["function_declaration"] = true,
  ["function_definition"] = true,
  ["function_item"] = true,
  ["local_function"] = true,
  ["method_definition"] = true,
  ["method_declaration"] = true,
  ["constructor_declaration"] = true,
  ["class_declaration"] = true,
  ["class_definition"] = true,
  ["class_specifier"] = true,
  ["struct_declaration"] = true,
  ["struct_specifier"] = true,
  ["struct_item"] = true,
  ["interface_declaration"] = true,
  ["enum_declaration"] = true,
  ["enum_item"] = true,
  ["type_declaration"] = true,
  ["type_item"] = true,
  ["impl_item"] = true,
  ["trait_item"] = true,
  ["module_declaration"] = true,
  ["module_definition"] = true,
  ["namespace_definition"] = true,
  ["namespace_declaration"] = true,
  ["object_declaration"] = true,
  ["object_definition"] = true,
  ["protocol_declaration"] = true,
  ["record_declaration"] = true,
  ["procedure_declaration"] = true,
}

---Name of the symbol containing the comment's line, read from the same slice as
---its excerpt, or nil when no parser is installed, the node names nothing, or
---the scope has no file to read. It gives the agent a second anchor: a line
---number can move, a function name usually does not.
---@param comment RevoirComment
---@param cache table<string, RevoirParsedFile|false> files already read this send
---@return string|nil
local function symbol(comment, cache)
  if comment.line == 0 or (comment.side or "new") == "old" or not store.readable_scope(comment.scope) then
    return nil
  end
  local key = (comment.scope or "") .. "\0" .. comment.file
  local file = cache[key] ---@type RevoirParsedFile|false|nil
  if file == nil then
    local lines = store.lines(comment.file, comment.scope)
    file = false
    if lines and #lines > 0 then
      file = { lines = lines } ---@type RevoirParsedFile
      local lang = vim.filetype.match({ filename = comment.file })
      if lang then
        local source = table.concat(lines, "\n")
        local ok, parser = pcall(vim.treesitter.get_string_parser, source, lang) ---@type boolean, any
        if ok and parser then
          local ok_parse, trees = pcall(parser.parse, parser)
          local root = ok_parse and trees and trees[1] and trees[1]:root() or nil
          if root then
            file.source, file.root = source, root
          end
        end
      end
    end
    cache[key] = file
  end
  if not file or not file.root or file.lines[comment.line] == nil then
    return nil
  end
  local row = comment.line - 1
  local ok_node, node = pcall(file.root.named_descendant_for_range, file.root, row, 0, row, 0)
  if not ok_node then
    return nil
  end
  -- Walk outwards: the innermost named ancestor of a line is the function or
  -- class it sits in.
  while node do
    if symbol_types[node:type()] then
      local names = node:field("name")
      local name = names and names[1]
      if name then
        local ok_text, text = pcall(vim.treesitter.get_node_text, name, file.source) ---@type boolean, string|nil
        if ok_text and text and text ~= "" then
          return (text:gsub("%s+", " "))
        end
      end
    end
    node = node:parent()
  end
  return nil
end

---` — `name`` added after a reference so the agent knows the enclosing symbol,
---or an empty string when the parser cannot name one.
---@param comment RevoirComment
---@param cache table<string, RevoirParsedFile|false>
---@return string
local function ref_suffix(comment, cache)
  local name = symbol(comment, cache)
  if not name then
    return ""
  end
  return string.format(" — `%s`", name)
end

---Comments whose quoted line no longer holds the code you saw. Only a
---comment carrying an excerpt can be checked; an old-side or revision comment
---has no file to compare against and is never reported. One read per file and
---scope keeps a large diff from being re-read for every comment.
---@param all RevoirComment[]
---@return RevoirComment[]
function M.find_drifted(all)
  local out = {}
  local cache = {}
  for _, comment in ipairs(all) do
    if comment.excerpt then
      local key = (comment.scope or "") .. "\0" .. comment.file
      local lines = cache[key]
      if lines == nil then
        lines = store.lines(comment.file, comment.scope) or false
        cache[key] = lines
      end
      local drifted = (lines and lines[comment.line] or nil) ~= comment.excerpt
      if not drifted and comment.end_line and comment.last_excerpt then
        drifted = (lines and lines[comment.end_line] or nil) ~= comment.last_excerpt
      end
      if drifted then
        table.insert(out, comment)
      end
    end
  end
  return out
end

---Ask once, before sending, when a commented line changed under its comment.
---The agent would apply the comment to different code, so this is the one
---confirmation worth showing even with `silent` on.
---@param all RevoirComment[]
---@return boolean
local function confirm_anchors(all)
  local stale = M.find_drifted(all)
  if #stale == 0 then
    return true
  end
  local first = stale[1]
  local where = first and location.format(first) or ""
  if #stale > 1 then
    where = string.format("%s and %d more", where, #stale - 1)
  end
  -- A range is compared at both ends, so say so: the middle lines are quoted
  -- but never checked.
  local ranges = false
  for _, comment in ipairs(stale) do
    if comment.end_line then
      ranges = true
      break
    end
  end
  local choice = vim.fn.confirm(
    string.format(
      "%d comment(s) no longer match the code at their line (%s).%s\nSend anyway?",
      #stale,
      where,
      ranges and "\nA multi-line comment is compared at both ends." or ""
    ),
    "&Send\n&Cancel",
    2
  )
  if choice == 1 then
    return true
  end
  notify("Send cancelled; comments kept", vim.log.levels.INFO)
  return false
end

---Plain-text markdown payload, the form documented in the README, over `all`
---(defaulting to the stored comments). Sidekick gets `payload_text` chunks
---instead, which can carry file references.
---@param all? RevoirComment[] defaults to the stored comments
---@return string
function M.generate_markdown(all)
  all = all or store.get_all()
  local cache = {}
  local lines = { header(all), "" }
  for i, comment in ipairs(all) do
    table.insert(
      lines,
      string.format("%d. %s`%s`%s", i, store.tag(comment), location.format(comment), ref_suffix(comment, cache))
    )
    -- Indent the body so the item stays one markdown list item.
    for _, body in ipairs(indented(comment.text)) do
      table.insert(lines, body)
    end
    for _, quoted in ipairs(quote(comment) or {}) do
      table.insert(lines, "   " .. quoted)
    end
    table.insert(lines, "")
  end
  return table.concat(lines, "\n")
end

---Scopes whose new side is the working tree itself. An unstaged or untracked
---line is exactly what a file reference points at; the index, a conflict stage,
---and a commit are not, unless the index still matches the file.
---@param scope string|nil
---@return boolean
local function in_working_tree(scope)
  return scope == nil or scope == "" or scope == "unstaged" or scope == "untracked"
end

---True when the file has no unstaged changes, so the index content a `staged`
---comment refers to is also what the working-tree file holds.
---@param root string
---@param file string
---@param cache table<string, boolean>
---@return boolean
local function index_matches_worktree(root, file, cache)
  local known = cache[file]
  if known ~= nil then
    return known
  end
  vim.fn.system({ "git", "-C", root, "diff", "--quiet", "--", file })
  local clean = vim.v.shell_error == 0
  cache[file] = clean
  return clean
end

---Sidekick text chunks for a comment's position, or nil when the plain form has
---to be used. Mentions point at the working-tree file, so old-side comments keep
---the plain form: their line is gone from it. A staged comment keeps it too while
---the file has unstaged edits, since only the plain form names the index.
---@param Loc any `sidekick.cli.context.location`, from an unchecked `pcall(require, ...)`
---@param comment RevoirComment
---@param root string repository root
---@param clean table<string, boolean> per-send cache for the index check
---@return table|nil sidekick text chunk
local function mention(Loc, comment, root, clean)
  if (comment.side or "new") == "old" then
    return nil
  end
  if not in_working_tree(comment.scope) then
    if comment.scope ~= "staged" or not index_matches_worktree(root, comment.file, clean) then
      return nil
    end
  end
  local path = vim.fs.joinpath(root, comment.file)
  if comment.line == 0 then
    return Loc.get({ name = path, cwd = root })[1]
  end
  local last = comment.end_line or comment.line
  return Loc.get({
    name = path,
    cwd = root,
    range = { from = { comment.line, 0 }, to = { last, 0 }, kind = "line" },
  }, { kind = "line" })[1]
end

---Payload as sidekick text chunks, so each tool formats its own file reference
---(`sidekick.cli.context.location` tags the chunks and `tool:format` rewrites
---them). Without the location context, positions fall back to the plain form.
---@param all RevoirComment[]
---@return table[] sidekick text chunks
local function payload_text(all)
  local root = store.root()
  local ok, Loc = pcall(require, "sidekick.cli.context.location")
  local clean = {}
  local cache = {}

  local lines = { { { header(all) } }, {} }
  for i, comment in ipairs(all) do
    local ref = { { string.format("%d. ", i) } }
    local tag = store.tag(comment)
    if tag ~= "" then
      table.insert(ref, { tag })
    end
    -- `mention` calls an internal sidekick module; a signature change there
    -- must degrade to the plain form, not raise out of `to_sidekick`.
    local loc
    if ok and root then
      local ok2, res = pcall(mention, Loc, comment, root, clean)
      loc = ok2 and res or nil
    end
    if loc then
      vim.list_extend(ref, loc)
    else
      table.insert(ref, { string.format("`%s`", location.format(comment)) })
    end
    local suffix = ref_suffix(comment, cache)
    if suffix ~= "" then
      table.insert(ref, { suffix })
    end
    table.insert(lines, ref)
    -- Indent the body so the item stays one markdown list item.
    for _, body in ipairs(indented(comment.text)) do
      table.insert(lines, { { body } })
    end
    for _, quoted in ipairs(quote(comment) or {}) do
      table.insert(lines, { { "   " .. quoted } })
    end
    table.insert(lines, {})
  end
  return lines
end

---Send comments, then remove the ones that were sent. With no argument every
---stored comment goes; `selected` sends only that subset (still-stored
---comments only, in the order given), so a preview can send part of a review
---and leave the rest. With `send.sink` the markdown payload goes to that
---function and sidekick is not loaded; otherwise sidekick receives the chunk
---payload above. A sink finishes by calling `done`, so an asynchronous
---delivery only clears them when it reports success. Returns true when the
---payload was passed to the sink or sidekick (an async sink counts, before it
---reports back), false when nothing was sent: no comments, a cancelled drift
---prompt, a missing sidekick, or a sink that failed synchronously.
---@param selected? RevoirComment[] subset to send; nil sends every stored comment
---@return boolean handed off to the sink or sidekick
function M.to_sidekick(selected)
  local all = selected or store.get_all()
  if selected then
    -- A subset built earlier (a preview) can name comments that are no
    -- longer stored; send what is still there, once each.
    local stored, seen = {}, {}
    for _, comment in ipairs(store.get_all()) do
      stored[comment.id] = comment
    end
    local kept = {}
    for _, comment in ipairs(all) do
      if stored[comment.id] and not seen[comment.id] then
        seen[comment.id] = true
        kept[#kept + 1] = stored[comment.id]
      end
    end
    all = kept
  end
  if #all == 0 then
    notify("No comments to send", vim.log.levels.WARN)
    return false
  end

  if not confirm_anchors(all) then
    return false
  end

  -- A send is a snapshot: an async sink can finish after the user has written
  -- another comment, and that comment must survive. Remove exactly the ids that
  -- were sent rather than clearing the store.
  local sent_ids = {}
  for _, comment in ipairs(all) do
    sent_ids[comment.id] = true
  end

  local finished = false
  -- Whether `done` already fired synchronously, and how it judged the
  -- handoff. An async sink fires it after `to_sidekick` returns, so the
  -- return value below is read from the pending state, not this flag.
  local sync_done, sync_ok = false, false
  ---@param ok? boolean defaults to true
  ---@param err? any failure detail, reported via `tostring`
  local function done(ok, err)
    if finished then
      return
    end
    finished = true
    sync_done = true
    if ok == nil then
      ok = true
    end
    sync_ok = ok
    if not ok then
      notify("Failed to send comments: " .. tostring(err or "sink reported failure"), vim.log.levels.ERROR)
      return
    end
    store.delete_many(sent_ids)
    if store.count() == 0 then
      -- Nothing left: clear the namespace, as a plain clear does.
      marks.clear_all()
    else
      -- A comment was written while the sink ran: re-render so the sent marks
      -- go and the marks of what is still stored stay.
      marks.refresh_all()
    end
    local target = opts.sink and "" or " to sidekick"
    notify(string.format("Sent %d comment(s)%s", #all, target), vim.log.levels.INFO)
  end

  if opts.sink then
    -- The sink gets the plain markdown form: it has no sidekick context to
    -- build editor file references from.
    local ok, ret = pcall(opts.sink, M.generate_markdown(all), done)
    if not ok then
      done(false, ret)
    elseif not finished and ret == false then
      -- A sink that returns false instead of calling done is a bug in the
      -- sink; report it rather than leave the send looking like a no-op.
      done(false, "sink returned false without calling done")
    end
    -- Still pending after the call: the payload is with the sink, so the
    -- handoff happened even though its verdict has not come back yet.
    return not sync_done or sync_ok
  end

  local ok, sidekick = pcall(require, "sidekick.cli")
  if not ok then
    notify("sidekick.nvim not installed", vim.log.levels.ERROR)
    return false
  end

  local sent, err = pcall(sidekick.send, { text = payload_text(all), name = opts.tool })
  done(sent, err)
  return sync_ok
end

return M
