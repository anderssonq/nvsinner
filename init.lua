-- Enable Neovim's bytecode/require cache before anything else is required, so
-- every core module and plugin spec below loads from the compiled cache.
vim.loader.enable()

-- Bootstrap lazy.nvim
local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not (vim.uv or vim.loop).fs_stat(lazypath) then
	local lazyrepo = "https://github.com/folke/lazy.nvim.git"
	local out = vim.fn.system({ "git", "clone", "--filter=blob:none", "--branch=stable", lazyrepo, lazypath })
	if vim.v.shell_error ~= 0 then
		vim.api.nvim_echo({
			{ "Failed to clone lazy.nvim:\n", "ErrorMsg" },
			{ out, "WarningMsg" },
			{ "\nPress any key to exit..." },
		}, true, {})
		vim.fn.getchar()
		os.exit(1)
	end
	-- `--branch=stable` clones whatever stable is TODAY, and `Lazy! restore`
	-- cannot roll lazy.nvim back while it is itself running. Pin the fresh clone
	-- to the lockfile's commit so a new install matches the tested set. A missing
	-- or invalid lockfile just keeps the stable clone.
	local f = io.open(vim.fn.stdpath("config") .. "/lazy-lock.json", "r")
	if f then
		local ok, lock = pcall(vim.json.decode, f:read("*a"))
		f:close()
		local commit = ok and type(lock) == "table" and type(lock["lazy.nvim"]) == "table" and lock["lazy.nvim"].commit
		if type(commit) == "string" then
			vim.fn.system({ "git", "-C", lazypath, "checkout", "--quiet", commit })
			if vim.v.shell_error ~= 0 then
				vim.api.nvim_echo(
					{ { "lazy.nvim: could not pin to " .. commit .. "; continuing on stable", "WarningMsg" } },
					true,
					{}
				)
			end
		end
	end
end
vim.opt.rtp:prepend(lazypath)

-- Core config: options FIRST (sets the leaders before lazy reads `keys` specs),
-- then keymaps, the AI-workflow autoreload, and the native touch/focus layer.
require("core.options")
require("core.project") -- project name behind 'titlestring' (terminal tab) + the lualine component
require("core.settings") -- persisted :NvSinnerMenu settings; seeds the carbon flags BEFORE lazy/theme
require("core.toast") -- owns vim.notify: stacked toasts, progress bars, :NvSinnerToasts history (replaces nvim-notify)
require("core.keymaps")
require("core.autoreload")
require("core.ai-edits") -- underline AI-written lines after a disk reload, until the user takes over
require("core.ui-touch")
require("core.mode-tint") -- current line + number take the mode's accent (after ui-touch: both write CursorLine)
require("core.yank-flash") -- brief accent wash over yanked text (and put text on 0.13+)
require("core.copy-on-select") -- herdr-style: a mouse selection is copied to the system clipboard on release
require("core.neotree-hover") -- mouse-hover row wash on neo-tree rows (driven from ui-touch's <MouseMove>)
require("core.filebadge") -- native per-window file badge (winbar): focus dot + filename (+ "Open view" chip on markdown)
require("core.ai-activity") -- start polling so the terminal winbar shows agent activity
require("core.ai-sessions") -- AI session registry + send-to-AI bridge (<leader>as/ab/ad, <leader>ja)
require("core.ai-ask") -- :NvSinnerAskAI + visual <leader>x — Ask-AI action modal over the selection
require("core.ai-complete") -- inline AI completion (ghost text), manual insert <C-l> / :NvSinnerComplete trigger; reads $OPENCODE_API_KEY at request time
require("core.agents") -- :NvSinnerAgents — agent cockpit: every AI column, its status, a chat preview, focus + close
require("core.herdr") -- reports the AI columns' state to a herdr server; inert unless herdr owns this pane
require("core.ia") -- :NvSinnerIA — AI hub modal (completion on/off, model picker, Ask-AI, prompts)
require("core.update") -- defines :NvSinnerUpdate (git pull + restore plugins + checkhealth)
require("core.sync") -- defines :NvSinnerSync (opt-in :Lazy sync + Mason package updates)
require("core.version") -- version state: current/display + once-per-session remote check (dashboard footer, :NvSinnerHelp title)
require("core.health") -- :checkhealth nvsinner + a one-time first-run "missing tools" toast
require("core.image-open") -- open images: inline paint, Quick Look fallback
require("core.menu") -- :NvSinnerMenu — the settings modal over core/settings.lua
require("core.prompts") -- :NvSinnerPrompts — prompt library modal (settings/prompts.json → clipboard)
require("core.help") -- :NvSinnerHelp — command palette listing every NvSinner command (pick → run)
require("core.symbols") -- :NvSinnerSymbols — document-symbols modal (<leader>cs, pick → jump)
require("core.breadcrumbs") -- native breadcrumb winbar on code windows: path + LSP symbols + file badge, click = sibling dropdown (:NvSinnerCrumbs) (replaces barbecue.nvim + nvim-navic)
require("core.replace") -- :NvSinnerReplace — word replace modal (<leader>rw): file, confirm, cgn, project-wide
require("core.git-blame") -- native inline git blame for the cursor line (replaces git-blame.nvim)
require("core.illuminate") -- native symbol-occurrence highlight: LSP document_highlight + TS fallback (replaces vim-illuminate)
require("core.sessions") -- native :mksession sessions — :NvSinnerSession*, <leader>Sc/Sl/SQ (replaces persistence.nvim)
require("core.indent") -- native current-scope indent guide (replaces indentmini.nvim)
require("core.colorizer") -- native #hex color chips on the visible range (replaces nvim-colorizer)
require("core.todo") -- native TODO/FIXME keyword chips (replaces todo-comments.nvim)
require("core.window-picker") -- native letter-overlay window picker; serves neo-tree's require("window-picker") (replaces nvim-window-picker)
require("core.markdown") -- native markdown reading view: <leader>m / winbar "Open view" chip (replaces render-markdown.nvim)
require("core.minimap") -- native code minimap: braille overview on the right edge (:NvSinnerMinimap, <leader>xn)
require("core.wallpaper") -- dashboard wallpaper painted behind the start screen (pure Lua; on/off via :NvSinnerWallpaper / :NvSinnerMenu)
require("core.dashboard") -- native start screen: resume the session, recent files, live agents (:NvSinnerDashboard) (replaces alpha-nvim)
-- Setup lazy.nvim
require("lazy").setup({
	spec = {
		-- Categorized plugin specs. lazy.nvim's import does NOT recurse into
		-- subfolders, so each category folder must be imported explicitly.
		{ import = "plugins.ui" },
		{ import = "plugins.lsp" },
		{ import = "plugins.git" },
		{ import = "plugins.editor" },
		{ import = "plugins.navigation" },
		{ import = "plugins.terminal" },
	},
	-- Colorscheme that will be used when installing plugins (carbon ships in
	-- this repo's colors/, so it's available even on a fresh install).
	install = { colorscheme = { "carbon", "habamax" } },
	-- No background update checker: plugin versions are pinned to the committed
	-- lazy-lock.json (:NvSinnerUpdate restores to it; :NvSinnerSync is the
	-- explicit opt-in float-to-latest path), so a boot-time "updates available"
	-- check would only run network fetches this config never acts on.
	checker = { enabled = false },
	performance = {
		rtp = {
			-- Stock runtime plugins this config never uses. netrwPlugin is
			-- deliberately NOT disabled: neo-tree is cmd/keys-lazy with no
			-- hijack_netrw, so netrw still owns `nvim <dir>`. matchit/matchparen,
			-- osc52 (SSH clipboard), man, editorconfig, and spellfile stay for
			-- the same reason: they carry behavior this config relies on.
			disabled_plugins = { "gzip", "tarPlugin", "zipPlugin", "tohtml", "tutor", "rplugin" },
		},
	},
})
