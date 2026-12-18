-- Store migration, identity, CRUD, and history.
return function(t)
  local store = require("revoir.store")
  local location = require("revoir.location")
  local eq = t.eq
  local root = t.root

  -- A store written under an old plugin name moves into the new directory, and
  -- the old copy goes away, so comments survive a rename. Both earlier names
  -- migrate, and the newest store wins a name collision.
  local current = vim.fn.stdpath("data") .. "/revoir"

  local function write_store(name, body)
    local dir = vim.fn.stdpath("data") .. "/" .. name
    vim.fn.mkdir(dir, "p")
    local path = dir .. "/hash-main.json"
    local handle = assert(io.open(path, "w"))
    handle:write(body)
    handle:close()
    return path
  end

  local revue_file = write_store("revue", '{"from":"revue"}')
  store.setup({})
  eq(vim.fn.filereadable(current .. "/hash-main.json"), 1, "the revue store moves into revoir")
  eq(vim.fn.filereadable(revue_file), 0, "the revue store is removed after the move")

  local reviewer_file = write_store("reviewer", '{"from":"reviewer"}')
  store.setup({})
  local kept = assert(io.open(current .. "/hash-main.json"))
  eq(kept:read("*a"), '{"from":"revue"}', "a newer store wins over an older one")
  kept:close()
  eq(vim.fn.filereadable(reviewer_file), 1, "the losing store is left in place rather than deleted")

  store.set_repo(root)
  store.load()
  eq(store.count(), 0, "fresh store")

  -- A store file named with the pre-sha256 hash migrates on load: comments
  -- survive the filename change instead of being orphaned under the old name.
  local function legacy_hash(s)
    local h = 0
    for i = 1, #s do
      h = ((h * 31) + string.byte(s, i)) % 2147483647
    end
    return string.format("%x", h)
  end
  local root_commit = t.git("rev-list", "--max-parents=0", "HEAD")[1]
  local legacy_path = current .. "/" .. legacy_hash(root_commit) .. "-feature-x.json"
  vim.fn.writefile({
    vim.fn.json_encode({
      ["src/a.lua"] = {
        { id = "c_1_1", file = "src/a.lua", line = 1, side = "new", text = "migrated from legacy hash" },
      },
    }),
  }, legacy_path)
  store.clear()
  store.load()
  eq(store.count(), 1, "a legacy-named store still loads")
  eq(store.get_all()[1].text, "migrated from legacy hash", "the migrated comment survives")
  eq(vim.fn.filereadable(legacy_path), 0, "the legacy-named store is renamed away")
  eq(#vim.fn.glob(current .. "/*-feature-x.json", false, true), 1, "the store now lives under the current name")
  store.delete(store.get_all()[1].id)
  eq(store.count(), 0, "migration test leaves an empty store")

  store.add("src/a.lua", 3, "line one\nsecond line", "new")
  store.add("src/a.lua", 7, "old impl", "old")
  store.add("src/b.lua", 0, "file note")
  eq(store.count(), 3, "count after add")
  eq(store.get_at_line("src/a.lua", 3, "new").text, "line one\nsecond line", "stored text")
  eq(store.get_file_comment("src/b.lua").line, 0, "file comment line")
  eq(#store.get_for_file("src/a.lua", "old"), 1, "old-side filter")
  eq(#store.get_for_file("src/b.lua", "old"), 1, "file comment shows on old side")
  eq(#store.get_for_file("src/b.lua", "new"), 1, "file comment shows on new side")

  -- Multi-line comments cover every selected line and format as start-end.
  local range = store.add("src/a.lua", 10, "spans lines", "new", 14)
  eq(range.end_line, 14, "range keeps its last line")
  eq(store.add("src/a.lua", 20, "single", "new", 20).end_line, nil, "one-line selection is a plain comment")
  eq(store.get_at_line("src/a.lua", 12, "new").text, "spans lines", "range matches a line inside it")
  eq(store.get_at_line("src/a.lua", 15, "new"), nil, "range does not match the line after it")
  eq(location.format(range), "src/a.lua:10-14", "range location")
  eq(location.format({ file = "f", line = 10, end_line = 14, side = "old" }), "f:~10-14", "old-side range location")

  -- Every comment text joins a repository-wide history, newest first, so the
  -- popup can offer a previous comment for reuse.
  local history = store.history()
  eq(history[1], "single", "newest comment is first in the history")
  eq(history[2], "spans lines", "history walks back through recent comments")
  eq(history[#history], "line one\nsecond line", "a multi-line comment is kept whole")
  local duplicate = store.add("src/a.lua", 21, "single", "new")
  eq(store.history()[1], "single", "reusing the newest text keeps it at the front")
  eq(#store.history(), #history, "repeated text is not duplicated in the history")
  store.delete(duplicate.id)

  -- Retention is configurable: an age window and a count cap.
  local history_file = vim.fn.glob(vim.fn.stdpath("data") .. "/revoir/history-*.json", false, true)[1]
  assert(history_file, "history file exists")
  vim.fn.writefile({
    vim.fn.json_encode({
      { text = "ancient", at = os.time() - 40 * 86400 },
      { text = "recent", at = os.time() },
    }),
  }, history_file)
  store.setup({ ttl = "30d" })
  eq(table.concat(store.history(), ","), "recent", "ttl drops entries older than the window")
  store.setup({ ttl = false })
  eq(#store.history(), 2, "ttl = false keeps entries forever")

  -- The cap applies on read too, so lowering max_entries truncates the popup
  -- right away instead of waiting for the next comment to be written.
  vim.fn.writefile({
    vim.fn.json_encode({
      { text = "newest", at = os.time() },
      { text = "older", at = os.time() },
      { text = "oldest", at = os.time() },
    }),
  }, history_file)
  store.setup({ ttl = false, max_entries = 2 })
  eq(table.concat(store.history(), ","), "newest,older", "max_entries caps the history on read")
  eq(#store.history(), 2, "the cap is applied however often history is read")

  -- A malformed ttl is reported instead of silently keeping entries forever.
  local warned
  local original_notify = vim.notify
  vim.notify = function(msg, level)
    warned = { msg = msg, level = level }
  end
  store.setup({ ttl = "often" })
  vim.notify = original_notify
  assert(warned and warned.level == vim.log.levels.WARN, "an invalid ttl warns")
  eq(table.concat(store.history(), ","), "newest,older,oldest", "an invalid ttl keeps entries forever")

  vim.fn.writefile({ vim.fn.json_encode({ "legacy" }) }, history_file)
  eq(table.concat(store.history(), ","), "legacy", "a legacy string entry is kept")
  store.setup({ max_entries = 1 })
  local third = store.add("src/a.lua", 22, "third", "new")
  eq(table.concat(store.history(), ","), "third", "max_entries caps the history")
  store.delete(third.id)
  store.setup({})

  -- A later write replaces the existing JSON in place and leaves no temp file
  -- behind. POSIX rename replaces silently, but rename refuses an existing
  -- destination on Windows, so the write needs a replace-capable rename.
  local replaced = store.add("src/a.lua", 23, "replace-me", "new")
  eq(vim.fn.filereadable(history_file .. ".tmp"), 0, "no temp file is left after a write")
  local written = assert(io.open(history_file))
  local entries = vim.fn.json_decode(written:read("*a"))
  written:close()
  eq(entries[1].text, "replace-me", "a second write replaces the existing JSON")
  store.delete(replaced.id)

  -- A question keeps its kind; a plain comment stores none, so a store written
  -- before questions existed loads unchanged. An update without a kind keeps
  -- it, and toggling back to a change clears it. Kept last: every write here
  -- joins the history the specs above assert on.
  local asked = store.add("src/a.lua", 30, "better as a table?", "new", nil, nil, "question")
  eq(asked.kind, "question", "a question comment keeps its kind")
  local plain = store.add("src/a.lua", 31, "apply this", "new")
  eq(plain.kind, nil, "a change comment stores no kind")
  store.delete(plain.id)
  store.update(asked.id, "better as a table?", "change")
  eq(store.get_at_line("src/a.lua", 30, "new").kind, nil, "toggling back to a change clears the kind")
  store.update(asked.id, "better as a table?", "question")
  store.update(asked.id, "better edited?")
  eq(store.get_at_line("src/a.lua", 30, "new").kind, "question", "an update without a kind keeps it")
  store.delete(asked.id)

  -- Context keeps its kind the same way, and cycling back to a change clears it.
  local noted = store.add("src/a.lua", 32, "deployed clients expect this shape", "new", nil, nil, "context")
  eq(noted.kind, "context", "a context comment keeps its kind")
  store.update(noted.id, "deployed clients expect this shape")
  eq(store.get_at_line("src/a.lua", 32, "new").kind, "context", "an update without a kind keeps context")
  store.update(noted.id, "deployed clients expect this shape", "change")
  eq(store.get_at_line("src/a.lua", 32, "new").kind, nil, "cycling back to a change clears context")
  store.delete(noted.id)
end
