-- Comment marks, scopes, and fugitive position derivation.
return function(t)
  local store = require("revoir.store")
  local send = require("revoir.send")
  local location = require("revoir.location")
  local fugitive = require("revoir.sources.fugitive")
  local hooks = require("revoir.hooks")
  local eq = t.eq

  -- Fugitive status buffer: cursor line -> real file line, side, and scope.
  -- Expanded hunks are the real unified diff, so the `@@` header and the
  -- sigils are enough to derive a position.
  local status = {
    "Head: main", -- 1
    "", -- 2
    "Staged (1)", -- 3
    "M src/a.lua", -- 4
    "@@ -10,2 +10,3 @@", -- 5
    " context ten", -- 6
    "+added eleven", -- 7
    " context twelve", -- 8
    "@@ -20,1 +21,1 @@", -- 9
    "-old twenty", -- 10
    "+new twenty", -- 11
    "", -- 12
    "Unstaged (1)", -- 13
    "M src/b.lua", -- 14
    "@@ -30,1 +30,1 @@", -- 15
    "-gone", -- 16
    "\\ No newline at end of file", -- 17
    "+back", -- 18
  }

  local function eq_pos(lnum, file, line, side, scope)
    local p = fugitive.derive(status, lnum)
    assert(p, "no position at status line " .. lnum)
    eq(p.file, file, "file at status line " .. lnum)
    eq(p.line, line, "file line at status line " .. lnum)
    eq(p.side, side, "side at status line " .. lnum)
    eq(p.scope, scope, "scope at status line " .. lnum)
  end

  local function eq_nil_pos(lnum)
    eq(fugitive.derive(status, lnum), nil, "no position at status line " .. lnum)
  end

  eq_pos(6, "src/a.lua", 10, "new", "staged")
  eq_pos(7, "src/a.lua", 11, "new", "staged")
  -- Context lines advance both sides: old 10..11, new 10..12.
  eq_pos(8, "src/a.lua", 12, "new", "staged")
  eq_pos(10, "src/a.lua", 20, "old", "staged")
  eq_pos(11, "src/a.lua", 21, "new", "staged")
  eq_pos(4, "src/a.lua", 0, "new", "staged")
  eq_pos(14, "src/b.lua", 0, "new", "unstaged")
  -- A `\ No newline` marker belongs to no line, and the line after it still
  -- resolves: old 30 was consumed by the deletion only.
  eq_nil_pos(17)
  eq_pos(18, "src/b.lua", 30, "new", "unstaged")
  -- Headers, headings, blanks, and the head summary are not comment targets.
  eq_nil_pos(5)
  eq_nil_pos(3)
  eq_nil_pos(12)
  eq_nil_pos(1)
  -- A hunk with no file entry above it is not part of the status list.
  eq(fugitive.derive({ "@@ -1,1 +1,1 @@", "+orphan" }, 2), nil, "hunk without a file entry")

  -- A file entry is the file-comment anchor; a hunk line, even one that maps
  -- to file line 1, is a line comment. This keeps `a` on fugitive line 1 from
  -- colliding with the file comment.
  eq(fugitive.derive(status, 4).at_file_anchor, true, "file entry is the file-comment anchor")
  eq(
    fugitive.derive({ "Staged (1)", "M src/a.lua", "@@ -1,1 +1,1 @@", "+first" }, 4).at_file_anchor,
    nil,
    "file line 1 is not the file-comment anchor"
  )

  -- codediff's first buffer row is both file line 1 and the file-comment anchor,
  -- so only there does `a` consult the file comment.
  local codediff_source = require("revoir.sources.codediff")
  local hook_mod = require("revoir.hooks")
  local orig_get_cursor = hook_mod.get_cursor_position
  hook_mod.get_cursor_position = function()
    return "src/a.lua", 1, "new"
  end
  eq(codediff_source.position(0).at_file_anchor, true, "codediff line 1 is a file-comment anchor")
  hook_mod.get_cursor_position = function()
    return "src/a.lua", 2, "new"
  end
  eq(codediff_source.position(0).at_file_anchor, false, "codediff line 2 is not a file-comment anchor")
  hook_mod.get_cursor_position = orig_get_cursor

  -- Range marks: sign on the first line, box under the last, highlight between.
  local marks = require("revoir.marks")
  local marks_buf = vim.api.nvim_create_buf(false, true)
  local marks_lines = {}
  for i = 1, 25 do
    marks_lines[i] = "line " .. i
  end
  vim.api.nvim_buf_set_lines(marks_buf, 0, -1, false, marks_lines)
  marks.render_for_buffer(marks_buf, "new", "src/a.lua")
  local ns = vim.api.nvim_create_namespace("revoir")
  local sign_found, box_found, highlight_found = false, false, false
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(marks_buf, ns, 0, -1, { details = true })) do
    local row, details = mark[2], mark[4]
    if row == 9 and details.sign_text then
      sign_found = true
    end
    if row == 13 and details.virt_lines then
      box_found = true
    end
    if row == 9 and details.end_row == 14 and details.hl_group == "RevoirRange" then
      highlight_found = true
    end
  end
  eq(sign_found, true, "range sign on the first line")
  eq(box_found, true, "comment box under the last line")
  eq(highlight_found, true, "range highlight covers the selected lines")

  -- A question signs with ? in RevoirQuestion, apart from a change's ●.
  local question_comment = store.add("src/a.lua", 20, "which way?", "new", nil, nil, "question")
  marks.render_for_buffer(marks_buf, "new", "src/a.lua")
  local question_sign, question_sign_hl, question_icon, question_icon_hl
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(marks_buf, ns, 0, -1, { details = true })) do
    if mark[2] == 19 and mark[4].virt_lines and mark[4].virt_lines[2][3][1]:find("which way?", 1, true) then
      question_sign = mark[4].sign_text:gsub("%s+$", "")
      question_sign_hl = mark[4].sign_hl_group
      local icon = mark[4].virt_lines[2][2]
      question_icon = icon[1]:gsub("%s+$", "")
      question_icon_hl = icon[2]
    end
  end
  eq(question_sign, "?", "a question signs with ?")
  eq(question_sign_hl, "RevoirQuestion", "a question sign uses RevoirQuestion")
  eq(question_icon, "?", "a question box opens with ?")
  eq(question_icon_hl, "RevoirQuestion", "a question box icon uses RevoirQuestion")
  store.delete(question_comment.id)

  -- Context signs with i in RevoirContext, apart from a change's ● and a question's ?.
  local context_comment = store.add("src/a.lua", 20, "already in production", "new", nil, nil, "context")
  marks.render_for_buffer(marks_buf, "new", "src/a.lua")
  local context_sign, context_sign_hl, context_icon, context_icon_hl
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(marks_buf, ns, 0, -1, { details = true })) do
    if mark[2] == 19 and mark[4].virt_lines and mark[4].virt_lines[2][3][1]:find("already in production", 1, true) then
      context_sign = mark[4].sign_text:gsub("%s+$", "")
      context_sign_hl = mark[4].sign_hl_group
      local icon = mark[4].virt_lines[2][2]
      context_icon = icon[1]:gsub("%s+$", "")
      context_icon_hl = icon[2]
    end
  end
  eq(context_sign, "i", "a context signs with i")
  eq(context_sign_hl, "RevoirContext", "a context sign uses RevoirContext")
  eq(context_icon, "i", "a context box opens with i")
  eq(context_icon_hl, "RevoirContext", "a context box icon uses RevoirContext")
  store.delete(context_comment.id)

  -- A change (no kind) opens its box with ● in RevoirComment, like its sign.
  local change_comment = store.add("src/a.lua", 20, "do this\nand that", "new")
  marks.render_for_buffer(marks_buf, "new", "src/a.lua")
  local change_icon, change_icon_hl, change_lead
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(marks_buf, ns, 0, -1, { details = true })) do
    if mark[2] == 19 and mark[4].virt_lines and mark[4].virt_lines[2][3][1]:find("do this", 1, true) then
      local icon = mark[4].virt_lines[2][2]
      change_icon = icon[1]:gsub("%s+$", "")
      change_icon_hl = icon[2]
      change_lead = mark[4].virt_lines[3][2][1]
    end
  end
  eq(change_icon, "●", "a change box opens with ●")
  eq(change_icon_hl, "RevoirComment", "a change box icon uses RevoirComment")
  eq(change_lead, "  ", "continuation lines indent by the icon width")
  store.delete(change_comment.id)

  -- Long comments wrap to the pane instead of running off it, and a token
  -- wider than the box is split rather than overflowing.
  local wrap_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(wrap_buf, 0, -1, false, { "target" })
  local wrap_previous = vim.api.nvim_win_get_buf(0)
  vim.api.nvim_win_set_buf(0, wrap_buf)
  local long_text = string.rep("alpha beta ", 20) .. string.rep("x", 120)
  local wrapped = store.add("src/wrap.lua", 1, long_text, "new")
  marks.render_for_buffer(wrap_buf, "new", "src/wrap.lua")
  local box_lines = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(wrap_buf, ns, 0, -1, { details = true })) do
    if mark[2] == 0 and mark[4].virt_lines then
      for _, line in ipairs(mark[4].virt_lines) do
        local text = ""
        for _, chunk in ipairs(line) do
          text = text .. chunk[1]
        end
        table.insert(box_lines, text)
      end
    end
  end
  assert(#box_lines > 2, "a long comment wraps into more than one line")
  for _, line in ipairs(box_lines) do
    assert(vim.fn.strdisplaywidth(line) <= vim.fn.winwidth(0), "a wrapped line fits the pane")
  end
  local content = {}
  for i = 2, #box_lines - 1 do
    table.insert(content, (box_lines[i]:gsub("^│ ", ""):gsub(" +│$", ""):gsub("%s+$", "")))
  end
  -- The first content line opens with the kind icon; drop it before comparing.
  content[1] = content[1]:gsub("^%S+%s+", "")
  local function squash(text)
    return (text:gsub("%s+", ""))
  end
  eq(squash(table.concat(content, " ")), squash(long_text), "wrapping keeps every character")
  store.delete(wrapped.id)
  vim.api.nvim_win_set_buf(0, wrap_previous)

  -- A comment box follows the narrowest window in the session's tab. Another
  -- tab showing the same file full width must not widen the box drawn in the
  -- diff pane, or it clips.
  local width_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(width_buf, 0, -1, false, { "target" })
  local width_comment = store.add("src/width.lua", 1, string.rep("word ", 40), "new")
  local previous_buf = vim.api.nvim_win_get_buf(0)
  vim.api.nvim_win_set_buf(0, width_buf)
  vim.cmd("tabnew")
  vim.cmd("vsplit")
  local narrow = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_width(narrow, 30)
  vim.api.nvim_win_set_buf(narrow, width_buf)
  marks.render_for_buffer(width_buf, "new", "src/width.lua")
  local widest = 0
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(width_buf, ns, 0, -1, { details = true })) do
    if mark[2] == 0 and mark[4].virt_lines then
      for _, line in ipairs(mark[4].virt_lines) do
        local text = ""
        for _, chunk in ipairs(line) do
          text = text .. chunk[1]
        end
        widest = math.max(widest, vim.fn.strdisplaywidth(text))
      end
    end
  end
  assert(widest > 0, "the width comment is drawn")
  assert(widest <= 30, string.format("box fits the narrow pane (drew %d columns)", widest))
  store.delete(width_comment.id)
  vim.cmd("tabclose")
  vim.api.nvim_win_set_buf(0, previous_buf)

  -- Scoped comments: the same file line staged and unstaged are two different
  -- comments, and the location names the scope.
  local staged = store.add("src/a.lua", 50, "staged note", "new", nil, "staged")
  local unstaged = store.add("src/a.lua", 50, "unstaged note", "new", nil, "unstaged")
  eq(store.get_at_line("src/a.lua", 50, "new", "staged").text, "staged note", "staged comment is addressable")
  eq(store.get_at_line("src/a.lua", 50, "new", "unstaged").text, "unstaged note", "unstaged comment is addressable")
  eq(store.get_at_line("src/a.lua", 50, "new"), nil, "unscoped lookup ignores scoped comments")
  eq(location.format(staged), "src/a.lua:50 (staged)", "scope is part of the location")
  eq(location.format(unstaged), "src/a.lua:50 (unstaged)", "each scope keeps its own location")
  assert(send.generate_markdown():find("src/a.lua:50 (staged)", 1, true), "scope in the payload")
  store.delete(staged.id)
  store.delete(unstaged.id)

  -- codediff scope: a pane that shows the index or a commit must not share a
  -- comment identity with the working tree. The new side decides what the pane
  -- shows, so a nil (or WORKING) target is the working tree and stays unscoped.
  eq(hooks.scope(nil), nil, "no session has no scope")
  eq(hooks.scope({ original_revision = "HEAD" }), nil, "working tree is unscoped")
  eq(hooks.scope({ original_revision = "HEAD", modified_revision = "WORKING" }), nil, "WORKING is unscoped")
  eq(hooks.scope({ original_revision = "HEAD", modified_revision = ":0" }), "staged", "index pane is staged")
  eq(hooks.scope({ original_revision = ":3", modified_revision = ":2" }), "conflict:2", "conflict side is scoped")
  eq(
    hooks.scope({ original_revision = "abc1234^", modified_revision = "abc1234" }),
    "commit:abc1234",
    "commit pairs name the commit"
  )
  eq(
    hooks.scope({ original_revision = "abc1234", modified_revision = "def5678" }),
    "rev:abc1234..def5678",
    "two-revision diffs name both sides"
  )
  eq(hooks.scope({ modified_revision = "abc1234" }), "commit:abc1234", "single-side commit is scoped")
  eq(
    hooks.scope({ original_revision = "0123456789abcdef", modified_revision = "fedcba9876543210" }),
    "rev:0123456..fedcba9",
    "hashes are shortened like git does"
  )

  -- Same file line, working tree and commit: two comments, two locations.
  local wt = store.add("src/a.lua", 18, "wt note")
  local commit = store.add("src/a.lua", 18, "commit note", "new", nil, "commit:abc1234")
  eq(store.get_at_line("src/a.lua", 18, "new").text, "wt note", "working-tree lookup ignores the commit comment")
  eq(store.get_at_line("src/a.lua", 18, "new", "commit:abc1234").text, "commit note", "commit comment is addressable")
  eq(location.format(commit), "src/a.lua:18 (commit:abc1234)", "commit scope in the location")
  assert(send.generate_markdown():find("src/a.lua:18 (commit:abc1234)", 1, true), "commit scope in the payload")

  -- Marks follow the pane's slice: the same row carries one comment or the
  -- other, never both.
  local function box_text(row)
    local out = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(marks_buf, ns, 0, -1, { details = true })) do
      if mark[2] == row and mark[4].virt_lines then
        for _, line in ipairs(mark[4].virt_lines) do
          for _, chunk in ipairs(line) do
            table.insert(out, chunk[1])
          end
        end
      end
    end
    return table.concat(out, "\n")
  end
  marks.render_for_buffer(marks_buf, "new", "src/a.lua")
  assert(box_text(17):find("wt note", 1, true), "working-tree pane draws the working-tree comment")
  assert(not box_text(17):find("commit note", 1, true), "working-tree pane hides the commit comment")
  marks.render_for_buffer(marks_buf, "new", "src/a.lua", "commit:abc1234")
  assert(box_text(17):find("commit note", 1, true), "commit pane draws the commit comment")
  assert(not box_text(17):find("wt note", 1, true), "commit pane hides the working-tree comment")
  store.delete(wt.id)
  store.delete(commit.id)

  -- A fugitive status buffer: positions are derived from the buffer text, so a
  -- comment lands on its hunk line, and a collapsed hunk keeps its count on the
  -- file's entry line instead of disappearing.
  local fug_comments = {
    { id = "a", file = "src/a.lua", line = 11, side = "new", scope = "staged", text = "added" },
    { id = "b", file = "src/a.lua", line = 20, side = "old", scope = "staged", text = "removed" },
    { id = "c", file = "src/b.lua", line = 0, side = "new", scope = "unstaged", text = "file note" },
    { id = "d", file = "src/a.lua", line = 40, side = "new", scope = "staged", text = "collapsed" },
    { id = "e", file = "src/a.lua", line = 10, side = "new", scope = "staged", text = "ranged", end_line = 12 },
  }
  local runs, hidden, hidden_kinds = fugitive.positions(status, fug_comments)
  local by_id = {}
  for _, run in ipairs(runs) do
    by_id[run.comment.id] = run
  end
  eq(by_id.a.row, 6, "comment box on the added line")
  eq(by_id.b.row, 9, "old-side comment box on the removed line")
  eq(by_id.c.row, 13, "file comment box on the entry line")
  eq(by_id.e.row, 5, "range starts on its first visible line")
  eq(by_id.e.last_row, 7, "range ends on its last visible line")
  eq(hidden[3], 1, "collapsed hunk counts on the file entry")
  eq(hidden[13], nil, "a visible file comment is not counted as hidden")
  eq(hidden_kinds[3], nil, "a collapsed change carries no hidden kind")

  -- A selection maps to file lines only when every selected row shares one
  -- file, scope, and side.
  local range_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(range_buf, 0, -1, false, status)
  local restore_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_set_current_buf(range_buf)
  local within = fugitive.range(6, 8)
  eq(within and within.file, "src/a.lua", "range file")
  eq(within and within.line, 10, "range starts at the first new-side line")
  eq(within and within.end_line, 12, "range ends at the last new-side line")
  eq(within and within.side, "new", "range side")
  eq(within and within.scope, "staged", "range scope")
  eq(fugitive.range(10, 11), nil, "a range over both sides is refused")
  eq(fugitive.range(5, 8), nil, "a range over a hunk header is refused")
  eq(fugitive.range(14, 14), nil, "a range on a file entry line is refused")
  vim.api.nvim_set_current_buf(restore_buf)
  vim.api.nvim_buf_delete(range_buf, { force = true })

  -- Render it: the box goes on the derived row, not on a stored buffer line.
  local prev_buf = vim.api.nvim_get_current_buf()
  local fug_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(fug_buf, 0, -1, false, status)
  vim.bo[fug_buf].filetype = "fugitive"
  vim.b[fug_buf].fugitive_type = "index"

  local hunk_comment = store.add("src/a.lua", 11, "on the hunk", "new", nil, "staged")
  marks.render_fugitive(fug_buf)
  local fug_box = false
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(fug_buf, ns, 0, -1, { details = true })) do
    if mark[2] == 6 and mark[4].virt_lines then
      fug_box = true
    end
  end
  eq(fug_box, true, "comment box on the hunk line")
  store.delete(hunk_comment.id)

  -- A file comment and a collapsed line comment share the file's entry row: the
  -- box stays, and the hidden count rides along instead of losing its sign to
  -- the visible one.
  local file_comment = store.add("src/a.lua", 0, "file note", "new", nil, "staged")
  local collapsed_comment = store.add("src/a.lua", 40, "collapsed", "new", nil, "staged")
  marks.render_fugitive(fug_buf)
  local entry_box, entry_count = false, false
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(fug_buf, ns, 0, -1, { details = true })) do
    if mark[2] == 3 and mark[4].virt_lines then
      entry_box = true
      for _, virt_line in ipairs(mark[4].virt_lines) do
        if virt_line[1] and virt_line[1][1]:find("in a collapsed hunk", 1, true) then
          entry_count = true
        end
      end
    end
  end
  eq(entry_box, true, "file comment box on the entry line")
  eq(entry_count, true, "collapsed count rides along with the file comment")
  store.delete(file_comment.id)
  store.delete(collapsed_comment.id)

  -- A collapsed hunk holding only questions signs ? on the entry line; adding
  -- a change next to it brings the count sign back. Explicit positions, so
  -- comments other specs left in the store do not pad the entry's count.
  local function entry_sign()
    local text, hl
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(fug_buf, ns, 0, -1, { details = true })) do
      if mark[2] == 3 and mark[4].sign_text then
        text = mark[4].sign_text:gsub("%s+$", "")
        hl = mark[4].sign_hl_group
      end
    end
    return text, hl
  end
  local collapsed_question = {
    id = "q",
    file = "src/a.lua",
    line = 40,
    side = "new",
    scope = "staged",
    text = "collapsed question?",
    kind = "question",
  }
  local q_runs, q_hidden, q_kinds = fugitive.positions(status, { collapsed_question })
  eq(q_hidden[3], 1, "the collapsed question counts on the entry line")
  eq(q_kinds[3], "question", "an entry holding only a question carries the question kind")
  marks.render_fugitive(fug_buf, status, q_runs, q_hidden, q_kinds)
  local entry_sign_text, entry_sign_hl = entry_sign()
  eq(entry_sign_text, "?", "a collapsed question signs ? on the entry line")
  eq(entry_sign_hl, "RevoirQuestion", "a collapsed question uses RevoirQuestion")

  local collapsed_change = {
    id = "c2",
    file = "src/a.lua",
    line = 41,
    side = "new",
    scope = "staged",
    text = "collapsed change",
  }
  local m_runs, m_hidden, m_kinds = fugitive.positions(status, { collapsed_question, collapsed_change })
  eq(m_hidden[3], 2, "both collapsed comments count on the entry line")
  eq(m_kinds[3], nil, "a mixed entry carries no hidden kind")
  marks.render_fugitive(fug_buf, status, m_runs, m_hidden, m_kinds)
  entry_sign_text, entry_sign_hl = entry_sign()
  eq(entry_sign_text, "2", "a mixed collapsed entry keeps the count sign")
  eq(entry_sign_hl, "RevoirComment", "a mixed collapsed entry uses the count highlight")

  -- A collapsed hunk holding only context signs i on the entry line.
  local collapsed_context = {
    id = "i",
    file = "src/a.lua",
    line = 41,
    side = "new",
    scope = "staged",
    text = "collapsed context",
    kind = "context",
  }
  local i_runs, i_hidden, i_kinds = fugitive.positions(status, { collapsed_context })
  eq(i_hidden[3], 1, "the collapsed context counts on the entry line")
  eq(i_kinds[3], "context", "an entry holding only context carries the context kind")
  marks.render_fugitive(fug_buf, status, i_runs, i_hidden, i_kinds)
  entry_sign_text, entry_sign_hl = entry_sign()
  eq(entry_sign_text, "i", "a collapsed context signs i on the entry line")
  eq(entry_sign_hl, "RevoirContext", "a collapsed context uses RevoirContext")

  -- The status buffer resolves to its own source, and the cursor maps back to a
  -- real file line with a scope.
  vim.api.nvim_set_current_buf(fug_buf)
  vim.api.nvim_win_set_cursor(0, { 7, 0 })
  local resolved = require("revoir.sources").resolve()
  eq(resolved and resolved.name, "fugitive", "status buffer resolves to the fugitive source")
  local fug_pos = require("revoir.position").get()
  eq(fug_pos.file, "src/a.lua", "file derived from the status buffer")
  eq(fug_pos.line, 11, "file line derived from the status buffer")
  eq(fug_pos.side, "new", "side derived from the sigil")
  eq(fug_pos.scope, "staged", "scope derived from the section heading")

  vim.api.nvim_set_current_buf(prev_buf)
  vim.api.nvim_buf_delete(fug_buf, { force = true })

  local files = vim.fn.glob(vim.fn.stdpath("data") .. "/revoir/*feature-x.json", false, true)
  eq(#files, 1, "one branch-scoped store file")
end
