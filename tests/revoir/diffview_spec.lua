-- Diffview source: revision-pair scopes, pane positions, marks, commands,
-- and jumps, against a stubbed `diffview.lib`. The real view lifecycle is
-- covered end to end by tests/test_diffview.lua.
return function(t)
  local dv = require("revoir.sources.diffview")
  local store = require("revoir.store")
  local popup = require("revoir.popup")
  local eq = t.eq
  local scoped = t.scoped

  -- Rev types mirror diffview.vcs.rev: 1 local, 2 commit, 3 stage.
  local LOCAL, COMMIT, STAGE = 1, 2, 3
  local hash_a, hash_b = string.rep("a", 40), string.rep("b", 40)

  -- The pair scope follows codediff's rule by its new side, so a staged line
  -- is one comment across codediff, fugitive, and diffview.
  eq(dv.pair_scope({ type = STAGE, stage = 0 }, { type = LOCAL }), nil, "index to working tree is unscoped")
  eq(
    dv.pair_scope({ type = COMMIT, commit = hash_a }, { type = LOCAL }),
    nil,
    "a rev against the working tree is unscoped"
  )
  eq(
    dv.pair_scope({ type = COMMIT, commit = hash_a }, { type = STAGE, stage = 0 }),
    "staged",
    "a commit against the index is staged"
  )
  eq(
    dv.pair_scope({ type = COMMIT, commit = hash_a }, { type = COMMIT, commit = hash_b }),
    "rev:aaaaaaa..bbbbbbb",
    "a commit pair names both sides"
  )
  eq(
    dv.pair_scope({ type = COMMIT, commit = hash_a }, { type = COMMIT, commit = hash_b }, { history_commit = hash_b }),
    "commit:bbbbbbb",
    "a file-history entry names its commit"
  )
  eq(
    dv.pair_scope({ type = COMMIT, commit = hash_a }, { type = COMMIT, commit = hash_b }, { single_commit = true }),
    "commit:bbbbbbb",
    "a one-commit diff names its commit"
  )
  eq(
    dv.pair_scope(
      { type = COMMIT, commit = "4b825dc642cb6eb9a060e54bf8d69288fbee4904" },
      { type = COMMIT, commit = hash_b }
    ),
    "commit:bbbbbbb",
    "a commit against the empty tree names its commit"
  )
  eq(
    dv.pair_scope({ type = COMMIT, commit = hash_a }, { type = STAGE, stage = 2 }),
    "conflict:2",
    "a conflict stage names itself"
  )

  eq(dv.side_for_symbol("a"), "old", "the left pane is the old side")
  eq(dv.side_for_symbol("b"), "new", "the main pane is the new side")
  eq(dv.side_for_symbol("c"), "old", "a merge side pane is an old side")
  eq(dv.side_for_symbol("d"), "old", "the base pane is an old side")
  eq(dv.side_for_symbol(nil), nil, "an unknown pane has no side")

  -- A conflict pane's scope is its stage, whatever the entry pair is.
  eq(
    dv.pane_scope(
      { kind = "conflicting", revs = { a = { type = STAGE, stage = 2 }, b = { type = LOCAL } } },
      { type = STAGE, stage = 3 }
    ),
    "conflict:3",
    "a theirs pane is scoped to its stage"
  )

  scoped(function()
    local home_win = vim.api.nvim_get_current_win()

    local function make_buf(lines)
      local bufnr = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
      return bufnr
    end

    local rev_index = { type = STAGE, stage = 0 }
    local rev_local = { type = LOCAL }
    local rev_head = { type = COMMIT, commit = hash_a }

    local buf_a_work = make_buf({ "a1", "index a2", "a3" })
    local buf_b_work = make_buf({ "a1", "index a2", "work a3" })
    local buf_a_staged = make_buf({ "a1", "head a2", "a3" })
    local buf_b_staged = make_buf({ "a1", "index a2", "a3" })

    vim.cmd("vsplit")
    local win_a = vim.api.nvim_get_current_win()
    vim.cmd("vsplit")
    local win_b = vim.api.nvim_get_current_win()

    ---@param bufnr number
    ---@param rev table
    ---@return table
    local function pane_file(bufnr, rev)
      return {
        path = "a.txt",
        bufnr = bufnr,
        rev = rev,
        is_valid = function()
          return true
        end,
      }
    end

    local file_a_work = pane_file(buf_a_work, rev_index)
    local file_b_work = pane_file(buf_b_work, rev_local)
    local file_a_staged = pane_file(buf_a_staged, rev_head)
    local file_b_staged = pane_file(buf_b_staged, rev_index)

    local win_a_obj = {
      id = win_a,
      file = file_a_work,
      is_nulled = function()
        return false
      end,
    }
    local win_b_obj = {
      id = win_b,
      file = file_b_work,
      is_nulled = function()
        return false
      end,
    }
    local cur_layout = { a = win_a_obj, b = win_b_obj, windows = { win_a_obj, win_b_obj } }

    local working_entry = {
      path = "a.txt",
      kind = "working",
      revs = { a = rev_index, b = rev_local },
      layout = { a = { file = file_a_work }, b = { file = file_b_work } },
    }
    local staged_entry = {
      path = "a.txt",
      kind = "staged",
      revs = { a = rev_head, b = rev_index },
      layout = { a = { file = file_a_staged }, b = { file = file_b_staged } },
    }

    local view = {
      tabpage = vim.api.nvim_get_current_tabpage(),
      cur_entry = working_entry,
      rev_arg = nil,
      adapter = {
        ctx = { toplevel = t.root },
        class = {
          name = function()
            return "GitAdapter"
          end,
        },
      },
      files = { conflicting = {}, working = { working_entry }, staged = { staged_entry } },
      panel = { cur_file = working_entry },
      cur_layout = cur_layout,
    }

    ---Show an entry in the panes, as diffview does on a file select.
    ---@param entry table
    local function apply_entry(entry)
      view.cur_entry = entry
      view.panel.cur_file = entry
      if entry == working_entry then
        win_a_obj.file, win_b_obj.file = file_a_work, file_b_work
        vim.api.nvim_win_set_buf(win_a, buf_a_work)
        vim.api.nvim_win_set_buf(win_b, buf_b_work)
      else
        win_a_obj.file, win_b_obj.file = file_a_staged, file_b_staged
        vim.api.nvim_win_set_buf(win_a, buf_a_staged)
        vim.api.nvim_win_set_buf(win_b, buf_b_staged)
      end
    end
    view.set_file = function(_, entry)
      apply_entry(entry)
    end
    view.set_file_by_path = function()
      error("jump must select the entry object, not search by path")
    end

    local saved_lib, saved_rev = package.loaded["diffview.lib"], package.loaded["diffview.vcs.rev"]
    package.loaded["diffview.vcs.rev"] = { RevType = { LOCAL = LOCAL, COMMIT = COMMIT, STAGE = STAGE, CUSTOM = 4 } }
    package.loaded["diffview.lib"] = {
      views = { view },
      get_current_view = function()
        return view
      end,
      tabpage_to_view = function(tabpage)
        return tabpage == view.tabpage and view or nil
      end,
    }

    -- The hooks spec's codediff mock schedules a focus steal on BufEnter;
    -- stub the session check (as that spec does for its tab dance) so window
    -- assertions below see this spec's own focus moves.
    local revoir = require("revoir")
    local saved_check_session = revoir._check_session
    revoir._check_session = function() end

    local created = {}
    ---@param comment table
    local function track(comment)
      table.insert(created, comment.id)
      return comment
    end

    local function box_text(bufnr)
      local ns = vim.api.nvim_create_namespace("revoir")
      local out = {}
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })) do
        if mark[4].virt_lines then
          for _, line in ipairs(mark[4].virt_lines) do
            for _, chunk in ipairs(line) do
              table.insert(out, chunk[1])
            end
          end
        end
      end
      return table.concat(out, "\n")
    end

    local ok, err = pcall(function()
      apply_entry(working_entry)

      eq(dv.matches(buf_b_work), true, "a pane buffer matches the diffview source")
      eq(dv.matches(buf_a_work), true, "the old pane buffer matches too")
      eq(dv.matches(vim.api.nvim_win_get_buf(home_win)), false, "a buffer outside the panes does not match")

      vim.api.nvim_set_current_win(win_b)
      vim.api.nvim_win_set_cursor(win_b, { 2, 0 })
      local pos = require("revoir.position").get()
      eq(pos and pos.file, "a.txt", "position resolves the pane file")
      eq(pos and pos.line, 2, "position resolves the cursor line")
      eq(pos and pos.side, "new", "the main pane is the new side")
      eq(pos and pos.scope, nil, "a working-tree pane is unscoped")

      vim.api.nvim_set_current_win(win_a)
      vim.api.nvim_win_set_cursor(win_a, { 2, 0 })
      pos = require("revoir.position").get()
      eq(pos and pos.side, "old", "the left pane is the old side")
      eq(pos and pos.scope, nil, "the index pane of a working diff stays unscoped")

      track(store.add("a.txt", 2, "working note", "new", nil, nil))
      track(store.add("a.txt", 2, "staged note", "new", nil, "staged"))

      dv.refresh(0)
      assert(box_text(buf_b_work):find("working note", 1, true), "a working comment is drawn in the working pane")
      assert(not box_text(buf_b_work):find("staged note", 1, true), "a staged comment is not drawn in the working pane")

      apply_entry(staged_entry)
      dv.refresh(0)
      assert(box_text(buf_b_staged):find("staged note", 1, true), "a staged comment is drawn in the staged pane")
      assert(
        not box_text(buf_b_staged):find("working note", 1, true),
        "a working comment is not drawn in the staged pane"
      )

      vim.api.nvim_set_current_win(win_b)
      vim.api.nvim_win_set_cursor(win_b, { 2, 0 })
      pos = require("revoir.position").get()
      eq(pos and pos.scope, "staged", "an index pane carries the staged scope")

      -- next/prev stay inside the staged slice.
      local third = track(store.add("a.txt", 3, "staged third", "new", nil, "staged"))
      require("revoir")._command({ "next" })
      eq(vim.api.nvim_win_get_cursor(win_b)[1], 3, ":Revoir next moves down the staged pane")
      require("revoir")._command({ "prev" })
      eq(vim.api.nvim_win_get_cursor(win_b)[1], 2, ":Revoir prev moves back up the staged pane")

      -- Commands resolve the pane position: note, edit, and delete all act on
      -- the staged comment the cursor maps to.
      store.delete(third.id)
      created[#created] = nil
      local popup_open = popup.open
      popup.open = function(_, callback)
        callback("staged from a command")
      end
      vim.api.nvim_win_set_cursor(win_b, { 3, 0 })
      require("revoir")._command({ "note" })
      popup.open = popup_open
      local noted = store.get_at_line("a.txt", 3, "new", "staged")
      assert(noted, ":Revoir note stores the staged pane position")
      track(noted)

      popup.open = function(initial, callback)
        eq(initial, "staged from a command", ":Revoir edit opens the staged note")
        callback("edited staged note")
      end
      require("revoir")._command({ "edit" })
      popup.open = popup_open
      eq(noted.text, "edited staged note", ":Revoir edit updates the staged note")

      local select = vim.ui.select
      vim.ui.select = function(_, _, callback)
        callback("Yes")
      end
      vim.api.nvim_win_set_cursor(win_b, { 3, 0 })
      require("revoir")._command({ "delete" })
      vim.ui.select = select
      eq(store.get_at_line("a.txt", 3, "new", "staged"), nil, ":Revoir delete removes the staged note")
      created[#created] = nil

      -- :Revoir ask on a diff pane opens in question mode and stores the kind.
      local opened_kind
      popup.open = function(_, callback, _, _, kind)
        opened_kind = kind
        callback("staged question?", kind)
      end
      vim.api.nvim_win_set_cursor(win_b, { 3, 0 })
      require("revoir")._command({ "ask" })
      popup.open = popup_open
      eq(opened_kind, "question", ":Revoir ask opens the popup in question mode on a pane")
      local asked_pane = store.get_at_line("a.txt", 3, "new", "staged")
      assert(asked_pane, ":Revoir ask stores the staged pane position")
      eq(asked_pane.kind, "question", "the pane question is stored as a question")
      track(asked_pane)

      -- A file comment anchors at the pane's first row, in the pane's scope.
      popup.open = function(_, callback)
        callback("about the staged file")
      end
      vim.api.nvim_win_set_cursor(win_b, { 1, 0 })
      require("revoir")._command({ "file" })
      popup.open = popup_open
      local file_note = store.get_file_comment("a.txt", "staged")
      assert(file_note, ":Revoir file stores a file-level comment")
      eq(file_note.line, 0, "a file comment has no line")
      eq(file_note.scope, "staged", "a file comment keeps the pane scope")
      track(file_note)

      -- Jumping selects the entry that can show the comment's slice, even
      -- when another entry for the same path is on show.
      apply_entry(working_entry)
      vim.api.nvim_set_current_win(win_a)
      track(store.add("a.txt", 3, "jump target", "new", nil, "staged"))
      eq(
        dv.jump({ file = "a.txt", line = 3, side = "new", scope = "staged", text = "x" }),
        true,
        "jump handles a staged comment"
      )
      -- Record the landing inside the wait: the codediff mock's deferred
      -- focus from the hooks spec can steal the current window afterwards.
      local landed = false
      vim.wait(1000, function()
        if vim.api.nvim_get_current_win() == win_b and vim.api.nvim_win_get_cursor(win_b)[1] == 3 then
          landed = true
          return true
        end
        return false
      end)
      eq(landed, true, "jump focuses the new pane on the comment line")
      eq(view.cur_entry, staged_entry, "jump selects the staged entry")
      eq(vim.api.nvim_win_get_cursor(win_b)[1], 3, "jump lands on the comment line")
    end)

    for _, id in ipairs(created) do
      store.delete(id)
    end
    package.loaded["diffview.lib"] = saved_lib
    package.loaded["diffview.vcs.rev"] = saved_rev
    revoir._check_session = saved_check_session

    for _, win in ipairs({ win_a, win_b }) do
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
    end
    if vim.api.nvim_win_is_valid(home_win) then
      vim.api.nvim_set_current_win(home_win)
    end
    for _, bufnr in ipairs({ buf_a_work, buf_b_work, buf_a_staged, buf_b_staged }) do
      if vim.api.nvim_buf_is_valid(bufnr) then
        vim.api.nvim_buf_delete(bufnr, { force = true })
      end
    end

    if not ok then
      error(err)
    end
  end)
end
