# Changelog

## [4.1.0](https://github.com/ruicsh/revoir.nvim/compare/v4.0.0...v4.1.0) (2026-12-30)


### Features

* **marks:** show kind icon in comment boxes ([51ac050](https://github.com/ruicsh/revoir.nvim/commit/51ac050196618a0dd897374d4c7ef8ce934bbc0c))

## [4.0.0](https://github.com/ruicsh/revoir.nvim/compare/v3.4.0...v4.0.0) (2026-12-20)


### ⚠ BREAKING CHANGES

* require Neovim 0.12+

### Features

* **popup:** move keymap hints to bottom border ([b932e0b](https://github.com/ruicsh/revoir.nvim/commit/b932e0bf0390c9bb43ae6d178442843d47aed25d))
* require Neovim 0.12+ ([31c6434](https://github.com/ruicsh/revoir.nvim/commit/31c643439b2b6938fd3e7293805c31b264ee0470))

## [3.4.0](https://github.com/ruicsh/revoir.nvim/compare/v3.3.0...v3.4.0) (2026-12-19)


### Features

* **popup:** add configurable submit and cancel keys ([f4a7abd](https://github.com/ruicsh/revoir.nvim/commit/f4a7abd461edb3b65deeca40fe73d00fb913948e))

## [3.3.0](https://github.com/ruicsh/revoir.nvim/compare/v3.2.0...v3.3.0) (2026-12-18)


### Features

* **comments:** add context comments, rename kind key ([f5049e0](https://github.com/ruicsh/revoir.nvim/commit/f5049e077113e105f214e0a508aae8865bbff768))
* **comments:** add question comments and :Revoir ask ([98782e8](https://github.com/ruicsh/revoir.nvim/commit/98782e843c0208f7a33174025fd451598d2fe804))

## [3.2.0](https://github.com/ruicsh/revoir.nvim/compare/v3.1.1...v3.2.0) (2026-12-11)


### Features

* **diffview:** add diffview.nvim review source ([f6d7b06](https://github.com/ruicsh/revoir.nvim/commit/f6d7b0676b1d72831691c3bd51e6694ee29d7b54))
* **minigit:** add mini.git review source ([f4f263b](https://github.com/ruicsh/revoir.nvim/commit/f4f263bd4c7aa6a1c419bea6a43ba5cc958d1d3c))
* **send:** preserve multi-line comment text in payload ([7ec3628](https://github.com/ruicsh/revoir.nvim/commit/7ec36282759ce10806b8adaf39b4a07defe551b2))
* **setup:** retry session setup and validate options ([16334ed](https://github.com/ruicsh/revoir.nvim/commit/16334ed0bd38a381fcf6387ef1060c8fbf970d65))
* **store:** sha256 store names, detached keys, HEAD cache, prune ([4e23314](https://github.com/ruicsh/revoir.nvim/commit/4e233144c59985c4deda28c358470dcf5fc40077))

## [3.1.1](https://github.com/ruicsh/revoir.nvim/compare/v3.1.0...v3.1.1) (2026-12-11)


### Bug Fixes

* **store:** replace existing JSON on Windows writes ([68e3aa4](https://github.com/ruicsh/revoir.nvim/commit/68e3aa4e95fad37cf89ec95af4bb177bc69f6eb0))

## [3.1.0](https://github.com/ruicsh/revoir.nvim/compare/v3.0.1...v3.1.0) (2026-12-10)


### Features

* **preview:** add :Revoir preview to send a chosen subset ([8a8b5a1](https://github.com/ruicsh/revoir.nvim/commit/8a8b5a190e9efb8136e4f41946e4cf6250102559))
* **preview:** edit comments from preview with e ([d634e00](https://github.com/ruicsh/revoir.nvim/commit/d634e008ae109b860cb9e63c517bdbfd1de6d3cd))

## [3.0.1](https://github.com/ruicsh/revoir.nvim/compare/v3.0.0...v3.0.1) (2026-12-05)


### Bug Fixes

* **hooks:** detect the closed review tab on Neovim 0.10 ([e67d240](https://github.com/ruicsh/revoir.nvim/commit/e67d24022b4ac8b8c13f84048127afed5ff2ddca))

## [3.0.0](https://github.com/ruicsh/revoir.nvim/compare/v2.6.0...v3.0.0) (2026-12-04)


### ⚠ BREAKING CHANGES

* **command:** opts.keys no longer configures surface keymaps; map the :Revoir commands in your own config instead

### Features

* **command:** add :Revoir edit, delete, list, next, and prev ([4201340](https://github.com/ruicsh/revoir.nvim/commit/4201340b7030526c64cfb927a64af2b596889eb9))
* **command:** install no keymaps and add :Revoir close ([d5c9cc7](https://github.com/ruicsh/revoir.nvim/commit/d5c9cc711c1c160f3d62dcca52300427e51b08f2))

## [2.6.0](https://github.com/ruicsh/revoir.nvim/compare/v2.5.0...v2.6.0) (2026-12-04)


### Features

* **command:** add :Revoir file and :Revoir clear ([5271555](https://github.com/ruicsh/revoir.nvim/commit/52715556468204a448bf4498bf8860a92e0ae4fe))

## [2.5.0](https://github.com/ruicsh/revoir.nvim/compare/v2.4.0...v2.5.0) (2026-12-04)


### Features

* **command:** note the selection range with :Revoir note ([be8485a](https://github.com/ruicsh/revoir.nvim/commit/be8485a52830fba00f5db68489615c10ed73818f))

## [2.4.0](https://github.com/ruicsh/revoir.nvim/compare/v2.3.0...v2.4.0) (2026-12-04)


### Features

* **command:** add :Revoir send ([95b4f24](https://github.com/ruicsh/revoir.nvim/commit/95b4f2488b0fc1aa2ba0c64ea35763eb2eb9dd3b))

## [2.3.0](https://github.com/ruicsh/revoir.nvim/compare/v2.2.0...v2.3.0) (2026-12-04)


### Features

* **send:** anchor comments to symbols and quote ranges ([4bcdc79](https://github.com/ruicsh/revoir.nvim/commit/4bcdc798bcdd27dec1485ba764495d1f7bb212e9))

## [2.2.0](https://github.com/ruicsh/revoir.nvim/compare/v2.1.1...v2.2.0) (2026-12-03)


### Features

* **popup:** widen the popup and show more preview rows ([c798e2b](https://github.com/ruicsh/revoir.nvim/commit/c798e2b64cf242a9dc49c31d0b4bc2df2ecadd27))
* **store:** key the store by the repository's first commit ([01d0cf1](https://github.com/ruicsh/revoir.nvim/commit/01d0cf1303d76dd872b430c4fbb3bd72b3162712))


### Bug Fixes

* **send:** keep each comment one list item and anchor quoted lines ([14541ab](https://github.com/ruicsh/revoir.nvim/commit/14541abdc560e2de6070229a39b1b2fb53cbc511))

## [2.1.1](https://github.com/ruicsh/revoir.nvim/compare/v2.1.0...v2.1.1) (2026-12-03)


### Bug Fixes

* **comments:** keep adding comments reliable ([e0a4486](https://github.com/ruicsh/revoir.nvim/commit/e0a448667ba46ff002bdf02199246535a2434f8b))

## [2.1.0](https://github.com/ruicsh/revoir.nvim/compare/v2.0.0...v2.1.0) (2026-12-02)


### Features

* **popup:** dim the code behind the comment popup ([4205b88](https://github.com/ruicsh/revoir.nvim/commit/4205b888b342803eea116db1307958f9f12c58cb))

## [2.0.0](https://github.com/ruicsh/revoir.nvim/compare/v1.0.0...v2.0.0) (2026-12-02)


### ⚠ BREAKING CHANGES

* rename revue.nvim to revoir.nvim

### Features

* **popup:** preview the reviewed code above the comment input ([87fc889](https://github.com/ruicsh/revoir.nvim/commit/87fc889c48dd639344f718febce717a057b6950d))
* rename revue.nvim to revoir.nvim ([de90998](https://github.com/ruicsh/revoir.nvim/commit/de90998c1df92219cae2182819924243ea4107f4))
