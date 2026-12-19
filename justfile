# revoir.nvim justfile
# Branch-scoped review comments for codediff.nvim

# Where the end-to-end tests find vim-fugitive and codediff.nvim. CI clones them
# into a temp directory and overrides DEPS_DIR; locally this defaults to
# lazy.nvim's install path.
deps_dir := env_var_or_default("DEPS_DIR", home_directory() + "/.local/share/nvim/lazy")
export REVOIR_TEST_DEPS := deps_dir

# Show help
help:
    @just --list

# Run the test suite in a throwaway data dir
test: (_run-test "tests/test_revoir.lua")

# Run one test file (usage: just test-file tests/test_revoir.lua)
test-file file="tests/test_revoir.lua": (_run-test file)

# Lint Lua code with luacheck
lint:
    luacheck lua/ plugin/ tests/

# Format Lua code with stylua
format:
    stylua lua/ plugin/ tests/

# emmylua_check release binary:
# https://github.com/EmmyLuaLs/emmylua-analyzer-rust/releases

# Type-check Lua with EmmyLua; needs emmylua_check on PATH
types:
    emmylua_check lua/ plugin/ -c ./.emmyrc.json --warnings-as-errors

# Run all checks (format, lint, types, tests, and every review surface end-to-end)
check: format lint types test test-fugitive test-codediff test-diffview test-minigit

# End-to-end fugitive test. Skips when vim-fugitive is not installed.
test-fugitive: (_run-test "tests/test_fugitive.lua")

# End-to-end codediff test. Skips when codediff.nvim is not installed.
test-codediff: (_run-test "tests/test_codediff.lua")

# End-to-end diffview test. Skips when diffview.nvim is not installed.
test-diffview: (_run-test "tests/test_diffview.lua")

# End-to-end mini.git test. Skips when mini.nvim is not installed.
test-minigit: (_run-test "tests/test_minigit.lua")

# Re-recording happens in your own Neovim config. Needs vhs, opencode and
# the plugins the tape drives; see demo/demo.tape.

# Re-record assets/demo.gif
demo:
    bash demo/setup.sh
    vhs demo/demo.tape
    @echo "wrote assets/demo.gif"

_run-test file:
    #!/usr/bin/env bash
    set -euo pipefail
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    XDG_DATA_HOME="$tmp/data" nvim --headless -u NONE --noplugin -l "{{ file }}"
