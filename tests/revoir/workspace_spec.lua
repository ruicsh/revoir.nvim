-- Notifications, failed sends, branch identity, and reference forms.
return function(t)
  local store = require("revoir.store")
  local send = require("revoir.send")
  local eq = t.eq
  local repo = t.repo
  local git = t.git
  local root = t.root

  -- Silence info and warning messages; errors still show so a failed send is
  -- never invisible.
  local reporter = require("revoir.notify")
  local seen = {}
  local prev_notify = vim.notify
  vim.notify = function(msg, level)
    table.insert(seen, { msg = msg, level = level })
  end
  reporter.setup({ silent = true })
  reporter.notify("info", vim.log.levels.INFO)
  reporter.notify("warn", vim.log.levels.WARN)
  reporter.notify("error", vim.log.levels.ERROR)
  eq(#seen, 1, "silent keeps only errors")
  eq(seen[1].level, vim.log.levels.ERROR, "the surviving message is the error")
  reporter.setup({})
  reporter.notify("back", vim.log.levels.INFO)
  eq(#seen, 2, "notifications resume once silent is off")
  vim.notify = prev_notify

  -- Unknown option keys warn by name instead of being silently ignored, at
  -- the top level and in nested tables alike.
  local opt_notes = {}
  local orig_opt_notify = vim.notify
  vim.notify = function(msg, level)
    table.insert(opt_notes, { msg = msg, level = level })
  end
  require("revoir").setup({
    bogus_key = 1,
    send = { bogus_nested = 2 },
    sidekick = { bogus_tool = "x" },
    history = { bogus_cap = 3 },
  })
  require("revoir.popup").setup({ bogus_popup_key = "<C-x>" })
  vim.notify = orig_opt_notify
  local opt_text = table.concat(
    vim.tbl_map(function(n)
      return n.msg
    end, opt_notes),
    "\n"
  )
  assert(opt_text:find("bogus_key", 1, true), "an unknown top-level option warns by name")
  assert(opt_text:find("send.bogus_nested", 1, true), "an unknown send option warns by dotted name")
  assert(opt_text:find("sidekick.bogus_tool", 1, true), "an unknown sidekick option warns by dotted name")
  assert(opt_text:find("history.bogus_cap", 1, true), "an unknown history option warns by dotted name")
  assert(opt_text:find("bogus_popup_key", 1, true), "an unknown popup key warns by name")
  for _, note in ipairs(opt_notes) do
    eq(note.level, vim.log.levels.WARN, "unknown options warn, not error")
  end
  require("revoir").setup({})

  -- A failing send must keep the comments.
  store.add("src/a.lua", 5, "keep me")
  package.loaded["sidekick.cli"] = {
    send = function()
      error("boom")
    end,
  }
  send.to_sidekick()
  eq(store.count(), 1, "failed send keeps comments")

  -- Switching branches in the same repo must not leak comments across branches.
  git("checkout", "-qb", "feature-y")
  store.set_repo(root)
  store.load()
  eq(store.count(), 0, "no leak into another branch")
  store.add("src/a.lua", 1, "branch y note")
  local y_files = vim.fn.glob(vim.fn.stdpath("data") .. "/revoir/*feature-y.json", false, true)
  eq(#y_files, 1, "branch-scoped store file for second branch")

  git("checkout", "-q", "feature-x")
  store.set_repo(root)
  store.load()
  eq(store.count(), 1, "original branch comments survive a branch round-trip")
  eq(store.get_all()[1].text, "keep me", "branch comments are isolated, not merged")

  -- Identity is the repository's first commit, not its path, so a clone
  -- elsewhere opens the same store.
  local clone = vim.fn.tempname()
  vim.fn.system({ "git", "clone", "-q", root, clone })
  assert(vim.v.shell_error == 0, "clone failed")
  vim.fn.system({ "git", "-C", clone, "checkout", "-q", "feature-x" })
  store.set_repo(clone)
  store.load()
  eq(store.count(), 1, "a clone elsewhere shares the store")
  eq(#vim.fn.glob(vim.fn.stdpath("data") .. "/revoir/*feature-x.json", false, true), 1, "the clone adds no store file")
  store.set_repo(root)
  store.load()
  vim.fn.delete(clone, "rf")

  -- A detached HEAD has no branch to key by, so its comments key to the
  -- commit instead of sharing one store across every detached state.
  local detached_head = git("rev-parse", "--short", "HEAD")[1]
  git("checkout", "-q", detached_head)
  store.set_repo(root)
  store.load()
  eq(store.count(), 0, "a detached HEAD does not inherit the branch store")
  eq(store.branch(), nil, "a detached HEAD has no branch name")
  store.add("src/a.lua", 1, "detached note")
  eq(
    #vim.fn.glob(vim.fn.stdpath("data") .. "/revoir/*detached-" .. detached_head .. ".json", false, true),
    1,
    "detached comments key to the commit"
  )
  git("checkout", "-q", "feature-x")
  store.set_repo(root)
  store.load()
  eq(store.count(), 1, "returning to the branch restores its comments")

  -- Prune removes this repository's stores for branches that no longer exist,
  -- and leaves stores of live branches (and other repositories) alone.
  git("checkout", "-qb", "prune-me")
  store.set_repo(root)
  store.load()
  eq(store.count(), 0, "the prune-me branch starts empty")
  store.add("src/a.lua", 1, "prune me")
  git("checkout", "-q", "feature-x")
  git("branch", "-D", "prune-me")
  store.set_repo(root)
  store.load()
  eq(store.count(), 1, "back on feature-x with its comment")
  eq(store.prune(), 1, "prune removes the deleted branch's store")
  eq(#vim.fn.glob(vim.fn.stdpath("data") .. "/revoir/*prune-me.json", false, true), 0, "the stale store file is gone")
  eq(#vim.fn.glob(vim.fn.stdpath("data") .. "/revoir/*feature-x.json", false, true), 1, "the live branch's store stays")
  eq(store.prune(), 0, "a second prune finds nothing stale")

  -- HEAD is cached per repository instead of forking git on every comment,
  -- but the cache validates against the on-disk HEAD stamp, so a commit made
  -- outside the plugin is still picked up on the next lookup.
  local cached_head = store.head()
  assert(cached_head, "head resolves")
  -- The cache must actually engage: repeated lookups fork git only once.
  store.invalidate_git_cache()
  local real_systemlist = vim.fn.systemlist
  local head_forks = 0
  vim.fn.systemlist = function(args)
    if type(args) == "table" then
      for _, arg in ipairs(args) do
        if arg == "--short" then
          head_forks = head_forks + 1
        end
      end
    end
    return real_systemlist(args)
  end
  store.head()
  store.head()
  store.head()
  vim.fn.systemlist = real_systemlist
  eq(head_forks, 1, "repeated head lookups fork git once")
  vim.fn.writefile({ "cached" }, repo .. "/head-cache.lua")
  git("add", "head-cache.lua")
  git("commit", "-qm", "head cache")
  assert(store.head() ~= cached_head, "an external commit is picked up without waiting for invalidation")
  store.invalidate_git_cache()
  eq(store.head(), git("rev-parse", "--short", "HEAD")[1], "invalidation re-reads HEAD")

  -- Sending: only the index and revisions need the plain `file (scope)` form. A
  -- working-tree scope such as `unstaged` still gets a file reference, and a
  -- file-level commit comment must not short-circuit into one.
  local captured
  package.loaded["sidekick.cli"] = {
    send = function(payload)
      captured = payload.text
    end,
  }
  package.loaded["sidekick.cli.context.location"] = {
    get = function()
      -- A sidekick Text: one line, one chunk. `mention` takes `[1]`.
      return { { { "REF" } } }
    end,
  }
  store.delete(store.get_all()[1].id)
  -- A staged comment can keep a reference while the file has no unstaged edits;
  -- once the working tree moves, the plain form has to name the index.
  vim.fn.writefile({ "one" }, repo .. "/clean.lua")
  git("add", "clean.lua")
  git("commit", "-qm", "clean base")
  vim.fn.writefile({ "one", "two" }, repo .. "/clean.lua")
  git("add", "clean.lua")
  vim.fn.writefile({ "one" }, repo .. "/dirty.lua")
  git("add", "dirty.lua")
  git("commit", "-qm", "dirty base")
  vim.fn.writefile({ "one", "two" }, repo .. "/dirty.lua")
  git("add", "dirty.lua")
  vim.fn.writefile({ "one", "two", "three" }, repo .. "/dirty.lua")

  store.add("src/a.lua", 18, "working tree line")
  store.add("src/a.lua", 19, "unstaged line", "new", nil, "unstaged")
  store.add("src/a.lua", 0, "commit file note", "new", nil, "commit:abc1234")
  store.add("clean.lua", 2, "staged clean note", "new", nil, "staged")
  store.add("dirty.lua", 2, "staged dirty note", "new", nil, "staged")
  send.to_sidekick()
  package.loaded["sidekick.cli.context.location"] = nil

  local chunks = {}
  for _, entry in ipairs(captured) do
    for _, chunk in ipairs(entry) do
      table.insert(chunks, chunk[1])
    end
    table.insert(chunks, "\n")
  end
  local payload = table.concat(chunks)
  local _, refs = payload:gsub("REF", "")
  eq(refs, 3, "unscoped, unstaged, and clean staged comments use a file reference")
  assert(payload:find("dirty.lua:2 (staged)", 1, true), "a staged comment with unstaged edits stays plain")
  assert(not payload:find("clean.lua:2 (staged)", 1, true), "a clean staged comment keeps its reference")
  assert(payload:find("src/a.lua (commit:abc1234)", 1, true), "scoped file comment keeps its scope in the payload")
  assert(payload:find("commit file note", 1, true), "scoped file comment text is sent")
  eq(store.count(), 0, "a successful send clears the comments")
end
