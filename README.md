# revoir.nvim

Branch-scoped review layer for [codediff.nvim](https://github.com/esmuellert/codediff.nvim), [diffview.nvim](https://github.com/sindrets/diffview.nvim), [fugitive](https://github.com/tpope/vim-fugitive), and [mini.git](https://github.com/nvim-mini/mini.nvim). Comment inline on a diff or note any repository file, then send all comments to [sidekick.nvim](https://github.com/folke/sidekick.nvim) — or your own sink — with one command.

![Commenting on a codediff hunk and a line range, scrolling the code preview, inserting a file reference, browsing past comments in the popup, then sending both comments to the sidekick agent pane](assets/demo.gif)

## Requirements

- Neovim >= 0.10
- git
- Optional, for diff review surfaces: [codediff.nvim](https://github.com/esmuellert/codediff.nvim), [diffview.nvim](https://github.com/sindrets/diffview.nvim), [vim-fugitive](https://github.com/tpope/vim-fugitive), and/or [mini.nvim](https://github.com/nvim-mini/mini.nvim) (`mini.git`) — none needed for notes on any repository file
- Optional, for sending: [sidekick.nvim](https://github.com/folke/sidekick.nvim) (only to send without a custom `send.sink`)

## Install

Notes-only minimum — no diff plugin or sidekick needed; comments go to the clipboard:

```lua
{
  "ruicsh/revoir.nvim",
  keys = { { "<localleader>a", "<cmd>Revoir note<cr>", mode = { "n", "x" }, desc = "Add review comment" } },
  opts = { send = { sink = function(md, done) vim.fn.setreg("+", md); done(true) end } },
}
```

Full setup with codediff/diffview/fugitive/mini.git review surfaces and sidekick send:

```lua
{
  "ruicsh/revoir.nvim",
  dependencies = {
    { "esmuellert/codediff.nvim", optional = true },
    { "sindrets/diffview.nvim", optional = true },
    { "tpope/vim-fugitive", optional = true },
    { "nvim-mini/mini.nvim", optional = true },
    { "folke/sidekick.nvim", optional = true },
  },
  event = "VeryLazy",
  keys = {
    { "<localleader>a", "<cmd>Revoir note<cr>", mode = { "n", "x" }, desc = "Add review comment" },
    { "<localleader>A", "<cmd>Revoir file<cr>", desc = "File comment" },
    { "<localleader>e", "<cmd>Revoir edit<cr>", desc = "Edit comment" },
    { "<localleader>d", "<cmd>Revoir delete<cr>", desc = "Delete comment" },
    { "<localleader>l", "<cmd>Revoir list<cr>", desc = "List comments" },
    { "<localleader>S", "<cmd>Revoir preview<cr>", desc = "Preview comments" },
    { "]n", "<cmd>Revoir next<cr>", desc = "Next comment" },
    { "[n", "<cmd>Revoir prev<cr>", desc = "Previous comment" },
    { "<localleader>s", "<cmd>Revoir send<cr>", desc = "Send comments" },
    { "<localleader>q", "<cmd>Revoir close<cr>", desc = "Close review" },
  },
  opts = {},
}
```

Load revoir before opening a review surface (`VeryLazy` or `lazy = false`). It follows the current codediff tab and the current diffview tab, and installs no keymaps itself: every action is a `:Revoir` command, and the optional `keys` table maps them. sidekick loads on demand and is only needed to send without a custom sink.

Semantic versioning (`vX.Y.Z`, release-please changelog). Pin a `version` range or tag instead of `main`.

## Review surfaces

| Surface                          | Positions from                                   |
| -------------------------------- | ------------------------------------------------ |
| codediff diff (both layouts)     | codediff lifecycle: window → side, path → file   |
| diffview diff and file history   | view layout: pane → side, pane file → path       |
| fugitive `:Git` status buffer    | buffer text: `@@` headers and sigils             |
| mini.git `:Git` output buffers   | buffer text + command (`MiniGitCommandSplit`/name) |
| any file buffer (`:Revoir note`) | cursor line or selection, anchored through edits |

Fugitive hunk comments store the file line and side from the `@@` header; file entries are file-level (line 0); collapsed-hunk comments show a count until expanded. Marks re-derive after every rebuild and on expand/collapse.

**Scopes.** Staged and unstaged are separate: the same line is two comments. The scope is part of the sent location (`src/api.ts:12 (staged)`), so the agent reads the index, not the working tree. Fugitive uses `staged`, `unstaged`, and `untracked`; codediff and diffview revision panes use `staged`, `commit:abc1234`, `rev:abc1234..def5678`, `conflict:2`. Working-tree diffs and notes are unscoped. In the default `:DiffviewOpen` view the working entries are unscoped (index left, working tree right) and the staged entries are `staged` (HEAD left, index right); file-history entries are scoped to their commit, and merge-tool panes to their conflict stage, with the local pane staying unscoped. mini.git uses the same names: `staged`/`unstaged`/`untracked` in `:Git status` output, `commit:abc1234` for `:Git log -p`/`:Git show` patches, `rev:abc1234..def5678` for a two-rev `:Git diff`, unscoped for a working-tree diff, and `staged` for `:Git diff --cached`.

**Notes.** `:Revoir note` comments the cursor line in any repository file; `:'<,'>Revoir note` comments a range. Notes are working-tree comments, so a note and a working-tree diff comment on one line are one comment. An extmark follows edits, and `:write` records the new line. A selection overlapping a note edits it and covers both ranges. Notes show in next/prev, the list, and the payload. `:Revoir ask` is `:Revoir note` opening in question mode, for a comment asking for an opinion rather than directing a change; it takes the same line, range, and visual-selection forms. Other commands: `file`, `edit`, `delete`, `list`, `next`, `prev`, `preview` (choose a subset to send), `send`, `prune` (delete this repo's stores for deleted branches), `clear` (discard), `close` (clear; also closes a codediff/diffview tab or a mini.git split).

## Options

```lua
opts = {
  -- sidekick tool that receives the comments; nil = sidekick's current tool
  sidekick = { tool = "claude" },
  send = {
    -- Extra header paragraph, or function(default_header) -> header.
    extra = nil, -- e.g. "Keep changes minimal; add no dependencies."
    -- Replace sidekick: receives the markdown payload and calls done once
    -- delivered. done(true) clears the comments; done(false, err) keeps them.
    sink = nil, -- e.g. function(md, done) vim.fn.setreg("+", md); done(true) end
  },
  -- Mute messages and warnings. Errors still show, so a failed send is never silent.
  silent = false,
  -- codediff sessions take focus to the modified pane on open; false leaves it put.
  focus_modified_pane = true,
  -- Past comment texts for <C-p>/<C-n>. `max_entries = false` removes the cap;
  -- `ttl = false` keeps forever; `ttl` also takes "12h", "2w", or seconds.
  history = { max_entries = 50, ttl = "30d" },
  -- Custom picker: function(cb), then cb("path") or cb(nil). nil =
  -- vim.ui.select over repository files; false disables the action.
  reference = nil,
  -- Comment popup keys; omit one to keep its default, false disables it.
  keys = {
    prev_history = "<C-p>", -- older comment
    next_history = "<C-n>", -- newer comment, then the draft
    reference = "<C-f>", -- insert a reference to another file
    preview = "<C-w>", -- focus the code preview to scroll
    toggle_kind = "<C-a>", -- cycle change, question, context
  },
}
```

## Keys

Map the commands yourself; the `keys` table in the spec above keeps the old defaults. They are global: `]n`/`[n` claim the key in every buffer. Use leader keys, or `ft = "fugitive"` for next/prev, to scope them; codediff and diffview panes carry the reviewed file's filetype, so `ft` cannot.

In visual mode ranges are line-based, so a character-wise selection comments every line it touches. The box sits under the last selected line (`RevoirRange`, linked to `Visual`). A selection spanning both sides of a fugitive hunk is refused; inside a hunk, lines map to file lines. Edit/delete find a range from any covered line. Popup keys are configured through `opts.keys`.

### Preview

`:Revoir preview` opens a checklist over the payload it would send: tick with `<Space>` or `x`, `a` ticks all, `n` ticks none, `e` edits the comment on the cursor line in the comment popup (the preview stays open and redraws), `s` or `<CR>` sends the selected comments, `q` or `<Esc>` closes without sending. Unticked comments stay stored for a later send; `:Revoir send` always sends everything. Sending closes the preview even when the send is cancelled or fails; unsent comments stay stored. The preview shows the plain markdown form — the form a `send.sink` receives; sidekick expands its file references only when sending.

### Popup

`<C-s>` (or `<CR>` in normal mode) submits; `<Esc>` or `q` cancels. The preview scrolls to the commented rows above the input in their own syntax while the code behind dims with `RevoirDim` (linked to `Comment`). `<C-w>` focuses the preview to scroll, again to return. `<C-f>` inserts `@path` plus a trailing space for a repository file, highlighted with `RevoirReference` (linked to `Identifier`); `reference` swaps the picker. Comment text is remembered per repository, newest first, and survives sending.

`<C-a>` cycles a change, a question, and context: the popup title switches `Comment`/`Question`/`Context`, and again cycles back to a change. `:Revoir ask` opens the popup in question mode directly, with the same line/range/visual forms as `:Revoir note`. A question asks for the agent's opinion, not a change. It signs with `?` in `RevoirQuestion` (linked to `Question`) instead of `●`; a context signs with `i` in `RevoirContext` (linked to `Identifier`); editing either reopens it in its own mode. On send a question is tagged `[question]` and the header tells the agent to answer questions and not change the code for them, while change comments are applied as before; an all-question send is headed `Questions from a code review. Answer each one; …` instead. A context is background to use while applying the rest — neither applied as a change nor answered: it is tagged `[context]`, and an all-context send is headed `Context from a code review. Use each one as background only; …`.

## Storage

One JSON store per repo and branch: `~/.local/share/nvim/revoir/<hash>-<branch>.json`, where `<hash>` is the first 16 hex digits of the sha256 of the first commit (shallow clones key by their boundary) and `<branch>` is sanitized; a detached HEAD keys to `detached-<short head>` instead, so detached states never share a store. Clones and worktrees share the store; branches never share comments, but codediff, diffview, fugitive, and mini.git reviews of one branch do. `history-<hash>.json` shares history across branches. Stores under older naming hashes (polynomial hash of the root commit or of the repository path) are imported and renamed `.bak`; stores under the older `revue/`/`reviewer/` names move into `revoir/`, newest first, so a newer store is never overwritten. `:Revoir prune` deletes the current repo's stores for branches that no longer exist.

Identity is `file`, `line`, `side`, `scope`; comments are isolated by content, not surface, so a staged line in fugitive and the same index line in codediff are one. Each comment stores its first line's text and the short HEAD (a range: its last line plus up to 12 quote lines); a question or context comment (`<C-a>` in the popup) also stores its kind, absent on every other comment and on stores written before questions existed. Before sending, revoir checks the ends and prompts if a line changed; old-side and revision comments carry no excerpt.

## Send format

`:Revoir send` sends a markdown list: a header, then each comment's reference, text, quoted code, and a blank line. Text and quote are indented three spaces. With a quote and more than one comment, the header names the quote as the anchor; a treesitter parser lets a new-side reference name the enclosing function or class.

```
Comments from a code review (`~` = old side). Apply each one to the code; do not review the code.
Line numbers refer to the reviewed state; match the quoted line, since an earlier edit can move a later line.
Comments were made against HEAD abc1234 on branch main.
Keep changes minimal; add no dependencies.

1. `src/api.ts:23` — `handleRequest`
   endpoint does not handle errors
   > const data = await res.json()

2. `src/utils.ts:~10`
   old implementation was cleaner

3. `src/api.ts`
   whole file needs a pass

4. `src/db.ts:8-19` — `retry`
   this block duplicates the retry logic
   > if (!retry) throw err
   > loader.close()
   > ... (7 more lines)

```

`~` marks the old side, named in the header only when present; inline diffs never produce it. A bare path is file-level; `start-end` is multi-line; comment text keeps its line breaks, indented under the item. `[question]` before a reference marks a comment asking for an opinion (cycled with `<C-a>` in the popup, or started with `:Revoir ask`): the header then says to answer those and not change code for them, instead of applying every comment. `[context]` marks background to use only: the header says to use those as background and neither change code nor answer for them. Sending removes comments and marks.

`sink` replaces sidekick with that markdown for a clipboard, another agent CLI, or a pane. Call `done(true)` once delivered or `done(false, err)` to keep the comments; an async sink clears them when it finishes. `extra` adds a header paragraph, or as a function replaces it. A sink means sidekick is never loaded.

Sidekick expands new-side comments to `@file#L10-20` (Claude) or `@file :L10-L20`; old-side stays `file:~10`. `unstaged`/`untracked` keep the reference; `staged` keeps it only while the file has no unstaged edits. `conflict:N`, `commit:`, and `rev:` stay plain.

## Health check

Run `:checkhealth revoir` after installing or upgrading. It reports Neovim and git versions, codediff/diffview/fugitive/mini.git presence, and whether every function revoir calls still exists, so a rename shows up by name instead of failing later.

## Tests

```bash
make test           # headless unit tests
make test-fugitive  # end-to-end against a real fugitive status buffer
make test-codediff  # end-to-end against a real codediff session
make test-diffview  # end-to-end against a real diffview session
make test-minigit   # end-to-end against real mini.git :Git buffers
```

- `tests/revoir/`: store CRUD, branch paths, scope isolation, fugitive and mini.git positions, marks, popup, send payload, notes, health check. `tests/test_revoir.lua` runs the specs in order.
- `tests/test_fugitive.lua`: real `:Git` buffer; hunk expand, cursor mapping, marks through rebuild. Skips without vim-fugitive.
- `tests/test_codediff.lua`: real `:CodeDiff` session; revision panes. Skips without codediff.nvim.
- `tests/test_diffview.lua`: real `:DiffviewOpen` and `:DiffviewFileHistory` sessions; working, staged, revision, and history panes. Skips without diffview.nvim.
- `tests/test_minigit.lua`: real `:Git diff`, `:Git diff --cached`, `:Git status`, and `:Git log -p` buffers; commands, marks, and jump. Skips without mini.nvim.

## License

MIT — see [LICENSE](LICENSE).
