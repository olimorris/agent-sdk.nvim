.PHONY: docs lint lint_docs

all: format lint test

docs:
	@echo Serving docs...
	@cd doc && env -u THEME mint dev

lint_docs: .vale/styles/Microsoft
	@echo Linting docs...
	@# Vale reads indented text in components as code, so lint a copy without the indents or component tags
	@rm -rf .vale/docs
	@for file in README.md $$(find doc -name '*.mdx'); do \
		mkdir -p .vale/docs/$$(dirname $$file); \
		sed -E -e 's/^ +//' -e 's/^<\/?[A-Z][^>]*>$$//' $$file > .vale/docs/$$file; \
	done
	@cd .vale/docs && vale --config ../../.vale.ini .

.vale/styles/Microsoft:
	vale sync

format:
	@echo Formatting...
	@stylua tests/ lua/ -f ./stylua.toml

lint:
	@nvim --clean -l scripts/lint.lua

test: deps
	@echo Testing...
	LC_ALL=C nvim --headless --noplugin -u ./scripts/minimal_init.lua -c "lua MiniTest.run()"

test_file: deps
	@echo Testing File...
	LC_ALL=C nvim --headless --noplugin -u ./scripts/minimal_init.lua -c "lua MiniTest.run_file('$(FILE)')"

deps: deps/mini.nvim
	@echo Pulling...

deps/mini.nvim:
	@mkdir -p deps
	git clone --filter=blob:none https://github.com/echasnovski/mini.nvim $@
