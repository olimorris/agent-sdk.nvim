.PHONY: check_contracts docs lint lint_docs vimdoc

all: format lint check_contracts test

docs:
	@echo Serving docs...
	@cd doc && env -u THEME mint dev

vimdoc: deps/panvimdoc
	@echo Generating the vimdoc...
	@pandoc \
		--metadata="project:agentsdk" \
		--metadata="vimversion:NVIM v0.13" \
		--metadata="titledatepattern:%Y %B %d" \
		--metadata="toc:true" \
		--metadata="incrementheadinglevelby:0" \
		--metadata="treesitter:true" \
		--metadata="dedupsubheadings:true" \
		--metadata="ignorerawblocks:true" \
		--metadata="docmapping:false" \
		--metadata="docmappingproject:true" \
		--lua-filter scripts/panvimdoc-mdx.lua \
		--lua-filter deps/panvimdoc/scripts/include-files.lua \
		--lua-filter deps/panvimdoc/scripts/skip-blocks.lua \
		--lua-filter scripts/panvimdoc-cleanup.lua \
		-t deps/panvimdoc/scripts/panvimdoc.lua \
		scripts/vimdoc.md \
		-o doc/agentsdk.txt
	@# Neovim ignores a tag with no space before it, which is how panvimdoc writes one after a long heading
	@# The first line gains an *agentsdk* tag, so `:h agentsdk` opens at the top
	@sed -E -i.bak -e '1s/^(\*agentsdk\.txt\*) {11}/\1 *agentsdk* /' -e 's/([^ ])([*|]agentsdk-[^ ]+[*|])$$/\1 \2/' doc/agentsdk.txt && rm doc/agentsdk.txt.bak

lint_docs: .vale/styles/Microsoft
	@echo Linting docs...
	@# Vale reads indented text in components as code, so lint a copy without the indents or component tags
	@rm -rf .vale/docs
	@for file in README.md $$(find doc -name '*.mdx'); do \
		mkdir -p .vale/docs/$$(dirname $$file); \
		sed -E -e 's/^ +//' -e 's/^<\/?[A-Z][^>]*>$$//' $$file > .vale/docs/$$file; \
	done
	@# Vale only fails on errors, so check for warnings too
	@cd .vale/docs && out=$$(vale --no-color --config ../../.vale.ini .); echo "$$out"; \
		echo "$$out" | grep -q ' 0 errors, 0 warnings'

.vale/styles/Microsoft:
	vale sync

format:
	@echo Formatting...
	@stylua tests/ lua/ -f ./stylua.toml

lint:
	@nvim --clean -l scripts/lint.lua

check_contracts:
	@nvim --clean -l scripts/check_contracts.lua

test: deps
	@echo Testing...
	LC_ALL=C nvim --headless --noplugin -u ./scripts/minimal_init.lua -c "lua MiniTest.run()"

test_file: deps
	@echo Testing File...
	LC_ALL=C nvim --headless --noplugin -u ./scripts/minimal_init.lua -c "lua MiniTest.run_file('$(FILE)')"

deps: deps/mini.nvim
	@echo Pulling...

deps/panvimdoc:
	@mkdir -p deps
	git clone --filter=blob:none https://github.com/kdheepak/panvimdoc --branch v4.0.1 $@

deps/mini.nvim:
	@mkdir -p deps
	git clone --filter=blob:none https://github.com/echasnovski/mini.nvim $@
