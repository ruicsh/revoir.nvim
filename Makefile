# revoir.nvim Makefile
# Branch-scoped review comments for codediff.nvim

.PHONY: test test-file test-fugitive test-codediff test-diffview test-minigit lint format types check demo help

# Where the end-to-end tests find vim-fugitive and codediff.nvim. CI clones them
# into a temp directory and overrides DEPS_DIR; locally this defaults to
# lazy.nvim's install path.
DEPS_DIR ?= $(HOME)/.local/share/nvim/lazy
export REVOIR_TEST_DEPS := $(DEPS_DIR)

# Default target
.DEFAULT_GOAL := help

# Run the test suite in a throwaway data dir
test:
	@TMP=$$(mktemp -d); \
	XDG_DATA_HOME=$$TMP/data nvim --headless -u NONE --noplugin -l tests/test_revoir.lua; \
	status=$$?; rm -rf $$TMP; exit $$status

# Run one test file (usage: make test-file FILE=tests/test_revoir.lua)
test-file:
	@if [ -z "$(FILE)" ]; then \
		echo "Usage: make test-file FILE=tests/test_revoir.lua"; \
		exit 1; \
	fi
	@TMP=$$(mktemp -d); \
	XDG_DATA_HOME=$$TMP/data nvim --headless -u NONE --noplugin -l $(FILE); \
	status=$$?; rm -rf $$TMP; exit $$status

# Lint Lua code with luacheck
lint:
	@luacheck lua/ plugin/ tests/

# Format Lua code with stylua
format:
	@stylua lua/ plugin/ tests/

# Type-check Lua with EmmyLua; needs emmylua_check on PATH
# (release binary: https://github.com/EmmyLuaLs/emmylua-analyzer-rust/releases)
types:
	@emmylua_check lua/ plugin/ -c ./.emmyrc.json --warnings-as-errors

# Run all checks (format, lint, types, tests, and every review surface end-to-end)
check: format lint types test test-fugitive test-codediff test-diffview test-minigit

# End-to-end fugitive test. Skips when vim-fugitive is not installed.
test-fugitive:
	@TMP=$$(mktemp -d); \
	XDG_DATA_HOME=$$TMP/data nvim --headless -u NONE --noplugin -l tests/test_fugitive.lua; \
	status=$$?; rm -rf $$TMP; exit $$status

# End-to-end codediff test. Skips when codediff.nvim is not installed.
test-codediff:
	@TMP=$$(mktemp -d); \
	XDG_DATA_HOME=$$TMP/data nvim --headless -u NONE --noplugin -l tests/test_codediff.lua; \
	status=$$?; rm -rf $$TMP; exit $$status

# End-to-end diffview test. Skips when diffview.nvim is not installed.
test-diffview:
	@TMP=$$(mktemp -d); \
	XDG_DATA_HOME=$$TMP/data nvim --headless -u NONE --noplugin -l tests/test_diffview.lua; \
	status=$$?; rm -rf $$TMP; exit $$status

# End-to-end mini.git test. Skips when mini.nvim is not installed.
test-minigit:
	@TMP=$$(mktemp -d); \
	XDG_DATA_HOME=$$TMP/data nvim --headless -u NONE --noplugin -l tests/test_minigit.lua; \
	status=$$?; rm -rf $$TMP; exit $$status

# Re-record assets/demo.gif in your own Neovim config. Needs vhs, opencode and
# the plugins the tape drives; see demo/demo.tape.
demo:
	@bash demo/setup.sh
	@vhs demo/demo.tape
	@echo "wrote assets/demo.gif"

# Display help
help:
	@echo "revoir.nvim - Available targets:"
	@echo ""
	@echo "  make test              Run the test suite"
	@echo "  make test-file FILE=   Run a specific test file"
	@echo "  make test-fugitive     End-to-end fugitive status buffer test"
	@echo "  make test-codediff     End-to-end codediff review surface test"
	@echo "  make test-diffview     End-to-end diffview review surface test"
	@echo "  make test-minigit      End-to-end mini.git review surface test"
	@echo "  make lint              Run luacheck linter"
	@echo "  make format            Format code with stylua"
	@echo "  make types             Type-check Lua with EmmyLua"
	@echo "  make check             Run format, lint, types, tests, and every surface end-to-end"
	@echo "  make demo              Re-record the README GIF into assets/demo.gif"
	@echo "  make help              Show this help message"
	@echo ""
	@echo "Examples:"
	@echo "  make test-file FILE=tests/test_revoir.lua"
	@echo "  make check"
