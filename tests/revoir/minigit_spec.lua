-- mini.git source: `:Git diff`, patch log/show, and status output buffers.
-- The pure derivation is covered here; the real buffer lifecycle is covered
-- end to end by tests/test_minigit.lua.
return function(t)
  local mg = require("revoir.sources.minigit")
  local eq = t.eq

  local function find_line(lines, text, after)
    for i = (after or 0) + 1, #lines do
      if lines[i] == text then
        return i
      end
    end
  end

  local function pos_at(lines, row, ctx)
    return mg.derive(lines, row, ctx)
  end

  -- A plain `:Git diff` compares the index to the working tree: a
  -- working-tree diff, so the new side is unscoped like notes and codediff.
  local diff_lines = {
    "diff --git a/src/a.lua b/src/a.lua",
    "index 1111111..2222222 100644",
    "--- a/src/a.lua",
    "+++ b/src/a.lua",
    "@@ -1,3 +1,4 @@",
    " a",
    "-b",
    "+B2",
    " c",
    "+d",
    "\\ No newline at end of file",
    "diff --git a/src/b.lua b/src/b.lua",
    "new file mode 100644",
    "index 0000000..3333333",
    "--- /dev/null",
    "+++ b/src/b.lua",
    "@@ -0,0 +1 @@",
    "+new",
  }
  local diff_ctx = mg._ctx_for("diff", {})

  local anchor = pos_at(diff_lines, find_line(diff_lines, "diff --git a/src/a.lua b/src/a.lua"), diff_ctx)
  eq(anchor.file, "src/a.lua", "diff --git line is the file anchor")
  eq(anchor.line, 0, "the anchor is a file-level position")
  eq(anchor.scope, nil, "a working-tree diff is unscoped")

  local removed = pos_at(diff_lines, find_line(diff_lines, "-b"), diff_ctx)
  eq(removed.file, "src/a.lua", "removed line file")
  eq(removed.line, 2, "removed line counts on the old side")
  eq(removed.side, "old", "removed line side")

  local added = pos_at(diff_lines, find_line(diff_lines, "+B2"), diff_ctx)
  eq(added.line, 2, "added line counts on the new side")
  eq(added.side, "new", "added line side")

  eq(pos_at(diff_lines, find_line(diff_lines, " c"), diff_ctx).line, 3, "context counts on the new side")
  eq(pos_at(diff_lines, find_line(diff_lines, "+d"), diff_ctx).line, 4, "later added lines keep counting")
  eq(
    pos_at(diff_lines, find_line(diff_lines, "\\ No newline at end of file"), diff_ctx),
    nil,
    "no-newline marker has no line"
  )

  local new_file = pos_at(diff_lines, find_line(diff_lines, "+new"), diff_ctx)
  eq(new_file.file, "src/b.lua", "an added file names itself from +++")
  eq(new_file.line, 1, "an added file starts at line 1")

  eq(pos_at(diff_lines, find_line(diff_lines, "@@ -1,3 +1,4 @@"), diff_ctx), nil, "a hunk header has no position")
  eq(pos_at(diff_lines, find_line(diff_lines, "+++ b/src/a.lua"), diff_ctx), nil, "a +++ header has no position")

  -- A removed line whose content starts with "-- " renders as a fake `---`
  -- header inside the hunk; the sigil wins because the hunk is open.
  local trap_lines = {
    "diff --git a/src/a.lua b/src/a.lua",
    "--- a/src/a.lua",
    "+++ b/src/a.lua",
    "@@ -1,2 +1,2 @@",
    " a",
    "--- not a header",
    "+B",
  }
  local trap = pos_at(trap_lines, find_line(trap_lines, "--- not a header"), diff_ctx)
  eq(trap.side, "old", "a fake header inside a hunk is a removed line")
  eq(trap.line, 2, "a fake header keeps its old line number")

  -- Renames: old-side lines keep the old path, new-side lines the new one.
  local rename_lines = {
    "diff --git a/old.lua b/new.lua",
    "similarity index 90%",
    "rename from old.lua",
    "rename to new.lua",
    "--- a/old.lua",
    "+++ b/new.lua",
    "@@ -1 +1 @@",
    "-x",
    "+y",
    "diff --git a/gone.lua b/gone.lua",
    "deleted file mode 100644",
    "--- a/gone.lua",
    "+++ /dev/null",
    "@@ -1 +0,0 @@",
    "-z",
  }
  local renamed_old = pos_at(rename_lines, find_line(rename_lines, "-x"), diff_ctx)
  eq(renamed_old.file, "old.lua", "a rename's old side keeps the old path")
  eq(
    pos_at(rename_lines, find_line(rename_lines, "+y"), diff_ctx).file,
    "new.lua",
    "a rename's new side uses the new path"
  )
  local rename_anchor = find_line(rename_lines, "diff --git a/old.lua b/new.lua")
  eq(pos_at(rename_lines, rename_anchor, diff_ctx).file, "new.lua", "a rename anchors on the new path")
  local deleted = pos_at(rename_lines, find_line(rename_lines, "-z"), diff_ctx)
  eq(deleted.file, "gone.lua", "a deleted file keeps its old path")
  eq(deleted.side, "old", "a deleted line is old side")

  -- A binary diff has no hunks; the diff --git line is still the file anchor.
  local binary_lines = {
    "diff --git a/img.png b/img.png",
    "index 1111111..2222222 100644",
    "Binary files a/img.png and b/img.png differ",
  }
  local binary_anchor = pos_at(binary_lines, 1, diff_ctx)
  eq(binary_anchor.file, "img.png", "a binary diff anchors on its diff --git line")
  eq(binary_anchor.line, 0, "a binary anchor is file-level")
  eq(pos_at(binary_lines, 3, diff_ctx), nil, "a binary marker has no position")

  -- Diff scopes follow the new side, like codediff and diffview.
  eq(mg._ctx_for("diff", {}).scope, nil, "plain diff is unscoped")
  eq(mg._ctx_for("diff", { "--cached" }).scope, "staged", "--cached is staged")
  eq(mg._ctx_for("diff", { "--staged" }).scope, "staged", "--staged is staged")
  eq(mg._ctx_for("diff", { "HEAD" }).scope, nil, "a rev against the working tree is unscoped")
  eq(mg._ctx_for("diff", { "--", "src/a.lua" }).scope, nil, "a pathspec after -- is not a rev")
  eq(mg._ctx_for("diff", { "abc1234..def5678" }).scope, "rev:abc1234..def5678", "a single-token range names both sides")
  eq(mg._ctx_for("diff", { "abc1234...def5678" }).scope, "rev:abc1234...def5678", "a symmetric range keeps its dots")
  eq(mg._ctx_for("diff", { "HEAD", "a.lua" }, t.root).scope, nil, "an existing path after a rev is a pathspec")
  eq(
    mg._ctx_for("diff", { "HEAD", "nope/x" }, t.root).scope,
    "rev:HEAD..nope/x",
    "a nonexistent path after a rev is a second rev"
  )
  eq(mg._ctx_for("diff", { "-U3", "HEAD~1", "HEAD" }).scope, "rev:HEAD~1..HEAD", "a rev pair names both sides")
  eq(
    mg._ctx_for("diff", { string.rep("a", 40), string.rep("b", 40) }).scope,
    "rev:aaaaaaa..bbbbbbb",
    "a hash pair shortens to 7 chars"
  )
  eq(mg._ctx_for("diff", { "--cached", "HEAD" }).scope, "staged", "cached against a rev is still staged")
  eq(mg._ctx_for("blame", {}), nil, "blame is not a review surface kind")

  -- A patch log names its commit: both sides of its diffs are that commit.
  local hash = "1234567890abcdef1234567890abcdef12345678"
  local patch_lines = {
    "commit " .. hash,
    "Author: test <test@example.com>",
    "",
    "    init",
    "",
    "diff --git a/src/a.lua b/src/a.lua",
    "--- a/src/a.lua",
    "+++ b/src/a.lua",
    "@@ -1 +1 @@",
    "-old",
    "+new",
  }
  local patch_ctx = mg._ctx_for("show", { hash })
  eq(patch_ctx.scope, nil, "patch scope comes from the commit header, not the command")
  local patch_new = pos_at(patch_lines, find_line(patch_lines, "+new"), patch_ctx)
  eq(patch_new.scope, "commit:1234567", "a patch line is scoped to its commit")
  eq(patch_new.side, "new", "patch added line side")
  local patch_old = pos_at(patch_lines, find_line(patch_lines, "-old"), patch_ctx)
  eq(patch_old.scope, "commit:1234567", "a patch removed line keeps the commit scope")
  eq(patch_old.side, "old", "patch removed line side")
  eq(pos_at(patch_lines, 1, patch_ctx), nil, "a commit header has no position")

  -- A second commit in the same patch buffer rescopes what follows it.
  local second_hash = string.rep("b", 40)
  local multi_lines = {}
  for _, line in ipairs(patch_lines) do
    table.insert(multi_lines, line)
  end
  table.insert(multi_lines, "commit " .. second_hash)
  table.insert(multi_lines, "diff --git a/src/a.lua b/src/a.lua")
  table.insert(multi_lines, "--- a/src/a.lua")
  table.insert(multi_lines, "+++ b/src/a.lua")
  table.insert(multi_lines, "@@ -1 +1 @@")
  table.insert(multi_lines, "-new")
  table.insert(multi_lines, "+newer")
  eq(
    pos_at(multi_lines, find_line(multi_lines, "+newer"), patch_ctx).scope,
    "commit:bbbbbbb",
    "a later commit rescopes its patches"
  )

  -- `git status` long format: entries are file-level, scoped by section.
  local status_lines = {
    "On branch main",
    "Changes to be committed:",
    '  (use "git restore --staged <file>..." to unstage)',
    "\tmodified:   src/a.lua",
    "\tnew file:   src/new.lua",
    "\trenamed:    old.lua -> src/renamed.lua",
    "",
    "Changes not staged for commit:",
    '  (use "git add <file>..." to update what will be committed)',
    "        modified:   src/a.lua",
    "",
    "Untracked files:",
    '  (use "git add <file>..." to include in what will be committed)',
    "        src/untracked.lua",
    "",
    'no changes added to commit (use "git add" and/or "git commit -a")',
  }
  local status_ctx = mg._ctx_for("status", {})
  local staged_entry = find_line(status_lines, "\tmodified:   src/a.lua")
  local staged = pos_at(status_lines, staged_entry, status_ctx)
  eq(staged.file, "src/a.lua", "status entry file")
  local new_file_entry = pos_at(status_lines, find_line(status_lines, "\tnew file:   src/new.lua"), status_ctx)
  eq(new_file_entry.file, "src/new.lua", "a staged new file entry parses")
  eq(new_file_entry.scope, "staged", "a staged new file entry scope")
  eq(
    pos_at(status_lines, find_line(status_lines, "\trenamed:    old.lua -> src/renamed.lua"), status_ctx).file,
    "src/renamed.lua",
    "a renamed status entry names the new path"
  )
  eq(staged.line, 0, "a status entry is file-level")
  eq(staged.scope, "staged", "status entry scope from its section")
  local unstaged_entry = find_line(status_lines, "        modified:   src/a.lua", staged_entry)
  eq(pos_at(status_lines, unstaged_entry, status_ctx).scope, "unstaged", "the same file unstaged is its own comment")
  eq(
    pos_at(status_lines, find_line(status_lines, "        src/untracked.lua"), status_ctx).scope,
    "untracked",
    "untracked entry scope"
  )
  eq(
    pos_at(status_lines, find_line(status_lines, '  (use "git restore --staged <file>..." to unstage)'), status_ctx),
    nil,
    "a hint line has no position"
  )
  eq(pos_at(status_lines, 1, status_ctx), nil, "the branch line has no position")

  -- Short porcelain: XY codes carry the scope.
  local short_lines = { "M  src/a.lua", " M src/b.lua", "?? src/c.lua" }
  eq(pos_at(short_lines, 1, status_ctx).scope, "staged", "short staged entry")
  eq(pos_at(short_lines, 2, status_ctx).scope, "unstaged", "short unstaged entry")
  eq(pos_at(short_lines, 3, status_ctx).scope, "untracked", "short untracked entry")
  eq(pos_at(short_lines, 3, status_ctx).file, "src/c.lua", "short entry file")

  -- Positions for rendering: runs on derived rows, hidden counts on anchors.
  local comments = {
    { id = "one", file = "src/a.lua", line = 2, side = "new", text = "check" },
    { id = "two", file = "src/a.lua", line = 0, side = "new", text = "whole file" },
    { id = "three", file = "src/a.lua", line = 99, side = "new", text = "elsewhere" },
  }
  local runs, hidden = mg.positions(diff_lines, comments, diff_ctx)
  local by_id = {}
  for _, run in ipairs(runs) do
    by_id[run.comment.id] = run
  end
  eq(by_id.one.row, find_line(diff_lines, "+B2") - 1, "a line comment runs on its derived row")
  eq(
    by_id.two.row,
    find_line(diff_lines, "diff --git a/src/a.lua b/src/a.lua") - 1,
    "a file comment runs on the anchor row"
  )
  eq(
    hidden[find_line(diff_lines, "diff --git a/src/a.lua b/src/a.lua") - 1],
    1,
    "an unshown line comment counts on the anchor"
  )

  -- Buffer matching: mini.git output names, plus event-registered buffers.
  local function named_buf(name)
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(bufnr, name)
    return bufnr
  end
  local diff_buf = named_buf("minigit://9991/git diff --cached")
  eq(mg.matches(diff_buf), true, "a diff output buffer matches by name")
  local status_buf = named_buf("minigit://9992/git status")
  eq(mg.matches(status_buf), true, "a status output buffer matches by name")
  local blame_buf = named_buf("minigit://9993/git blame -- src/a.lua")
  eq(mg.matches(blame_buf), false, "a blame buffer is not a review surface")
  local grep_buf = named_buf("minigit://9994/git grep diff")
  eq(mg.matches(grep_buf), false, "a supported word as a grep argument is not a subcommand")
  local plain_buf = vim.api.nvim_create_buf(false, true)
  eq(mg.matches(plain_buf), false, "a plain scratch buffer does not match")
  mg._register(plain_buf, { cwd = t.root, git_subcommand = "log", git_command = { "git", "log", "-p" } })
  eq(mg.matches(plain_buf), true, "an event-registered buffer matches")
  eq(mg.repo_root(plain_buf), t.root, "the registered cwd resolves to the repo root")

  local blame_meta_buf = vim.api.nvim_create_buf(false, true)
  mg._register(blame_meta_buf, { cwd = t.root, git_subcommand = "blame", git_command = { "git", "blame" } })
  eq(mg.matches(blame_meta_buf), false, "an event-registered blame buffer does not match")

  for _, bufnr in ipairs({ diff_buf, status_buf, blame_buf, grep_buf, plain_buf, blame_meta_buf }) do
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
  end
end
