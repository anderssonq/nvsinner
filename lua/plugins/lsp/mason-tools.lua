-- Auto-install the external formatter/linter binaries none-ls consumes
-- (stylua, prettier, eslint_d, shfmt) via Mason, so a fresh NvSinner install
-- needs no manual `brew install` / `npm i -g` for formatting. Mason prepends
-- its bin dir to PATH in setup(), so none-ls and :checkhealth nvsinner resolve
-- the binaries once mason.nvim has loaded (VeryLazy, see lsp-config.lua).
--
-- No startup event: after VeryLazy the init below loads this plugin only when
-- one of its packages is missing (core/mason-missing.lua), so a complete
-- install pays nothing for it. A fresh install still installs everything, even
-- from the dashboard with no file open.
local tools = { "stylua", "prettier", "eslint_d", "shfmt" }

return {
	"WhoIsSethDaniel/mason-tool-installer.nvim",
	cmd = {
		"MasonToolsInstall",
		"MasonToolsInstallSync",
		"MasonToolsUpdate",
		"MasonToolsUpdateSync",
		"MasonToolsClean",
	},
	dependencies = { "williamboman/mason.nvim" },
	init = function()
		vim.api.nvim_create_autocmd("User", {
			pattern = "VeryLazy",
			once = true,
			callback = function()
				require("core.mason-missing").load_missing({
					{
						plugin = "mason-tool-installer.nvim",
						packages = tools,
						-- The plugin's own plugin/ file starts the install from a
						-- VimEnter autocmd, which has already fired by the time a
						-- lazy load happens here. Start it ourselves. Not done in
						-- config(): a :MasonTools* command load already runs its own
						-- check, and a second one would install twice.
						after = function()
							require("mason-tool-installer").run_on_start()
						end,
					},
				})
			end,
		})
	end,
	config = function()
		require("mason-tool-installer").setup({
			ensure_installed = tools,
			-- Install what's missing on start, but never auto-UPDATE: package
			-- updates are the explicit opt-in :NvSinnerSync path, mirroring the
			-- lazy-lock restore doctrine (ship pinned, float on request).
			run_on_start = true,
			auto_update = false,
			-- Every name above is already a Mason package name. The default
			-- mason-lspconfig integration does `pcall(require, "mason-lspconfig")`,
			-- and lazy.nvim's module loader answers that by loading the plugin,
			-- which would defeat its lazy check. mason-null-ls / mason-nvim-dap
			-- are not installed, so those pcalls are free.
			integrations = { ["mason-lspconfig"] = false },
		})
	end,
}
