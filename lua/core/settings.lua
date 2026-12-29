-- ─── Persistent user settings ────────────────────────────────────────────────
-- The storage + apply layer behind :NvSinnerMenu (lua/core/menu.lua). One JSON
-- file in the distro's settings/ folder (stdpath("config")/settings — next to
-- the :NvSinnerPrompts library, so all user-tweakable state sits in one place;
-- this cache is gitignored, prompts.json is committed) holds the user's
-- choices; this module loads it at startup (required from init.lua right after
-- core.options, so the theme flags land BEFORE lazy.setup applies the
-- colorscheme), exposes get/set, and knows how to apply each setting live.
-- A pre-settings/ cache under stdpath("data") is migrated on first load.
--
-- Precedence contract (documented in lua/core/carbon.lua): vim.g wins over the
-- environment. This module only SEEDS vim.g when neither vim.g nor the env var
-- is set, so `NVSINNER_THEME=nord nvsinner` still overrides a persisted
-- choice for that launch.
--
-- Settings that other modules consume:
--   * theme / transparent / accent / folder / notif / variables /
--     strings / functions → carbon flags (theme.lua, colors/carbon.lua)
--   * tree_side → neo-tree position (lua/plugins/navigation/neo-tree.lua)
--   * tree_click → single- vs double-click to open a row in EVERY explorer:
--     neo-tree (same file) and diffview's file panels (lua/plugins/git/diffview.lua)
--   * ai_side   → AI/vertical terminal column side (lua/plugins/terminal/toggleterm.lua)
--   * ai_complete → inline AI completion on/off (lua/core/ai-complete.lua)
--   * inlay_hints → LSP inlay hints on/off (lua/plugins/lsp/lsp-config.lua)
--   * ai_model   → inline-completion model (lua/core/ai-complete.lua; :NvSinnerIA)
--   * key_timeout → 'timeoutlen': the prefix wait on <leader>t/j/jx/f
--   * quiet     → mute info-level vim.notify toasts (warnings/errors still show)
--   * minimap   → code minimap pane on the right edge (lua/core/minimap.lua)
--   * wallpaper_on → the dashboard wallpaper on/off (lua/core/wallpaper.lua)
--   * copy_on_select → mouse selections land in the system clipboard (lua/core/copy-on-select.lua)
--   * font_family → "terminal" (leave the font alone) | a bundled family; the list is core.font.FAMILIES (Ghostty/Neovide only)
--   * italic_family → "match" (italics follow the font) | a family used only for italics: comments, statusline (Ghostty only)
--   * cursor_trail → Ghostty draws a trail behind the cursor with a GPU shader (lua/core/font.lua; Ghostty only)
--   * mode_tint → the current line takes the mode's accent (lua/core/mode-tint.lua)
--   * yank_flash → brief wash over yanked text (lua/core/yank-flash.lua)
--   * animations → ALL decorative motion on/off, off by default: the panel slide (lua/core/slide.lua), mini.animate,
--     the dashboard wallpaper's float (lua/core/wallpaper.lua) and the statusline shimmer (lua/core/statusmark.lua).
--     Off sets vim.g.minianimate_disable, the one flag they all read. The agent activity spinner is information, not
--     decoration, so it ignores this switch.
--   * image_preview → how an opened image shows: "inline" (half-block paint in the buffer) | "quicklook" (lua/core/image-open.lua)
-- Every M.set fires `User NvSinnerSetting` (data = { key, value }) so lazy
-- specs can react without requiring this module eagerly.

local M = {}

M.defaults = {
	theme = "carbon", -- background theme: key into require("core.carbon").themes
	transparent = false, -- drop full-surface backgrounds
	accent = "blue", -- key into require("core.carbon").accents
	folder = "accent", -- neo-tree folder color: key into require("core.carbon").folders
	notif = "default", -- info-toast accent: "default" | key into carbon.slot_choices
	variables = "default", -- syntax variables/params/fields accent (same choices)
	strings = "default", -- syntax strings accent (same choices)
	functions = "default", -- syntax functions/methods accent (same choices)
	tree_side = "left", -- neo-tree column: "left" | "right"
	tree_click = "single", -- explorer mouse (neo-tree + diffview panels): "single" (one click opens) | "double" (stock)
	ai_side = "right", -- AI / vertical terminal columns: "left" | "right"
	ai_complete = true, -- inline AI completion (ghost text) on/off; no-ops without $OPENCODE_API_KEY
	inlay_hints = false, -- LSP inlay hints; off by default because they change how every line reads
	ai_model = "minimax-m2.5", -- inline-completion model (:NvSinnerIA picker; fastest verified OpenCode Zen id); $OPENCODE_MODEL still overrides
	key_timeout = 300, -- 'timeoutlen' ms: the prefix wait on <leader>t/j/jx/f (core/options.lua sets the same baseline)
	quiet = false, -- true → hide INFO/DEBUG notifications (WARN+ still show)
	minimap = false, -- code minimap (braille overview) on the right edge of the focused window
	herdr = true, -- report the AI columns' state to herdr (a herdr server, or the Herdr app's herdr-core); no-ops unless one owns this terminal
	herdr_detail = "tokens", -- how much detail herdr gets: "state" | "tokens" (+ per-column) | "full" (+ title/labels)
	wallpaper_on = true, -- the dashboard wallpaper (lua/core/wallpaper.lua); on by default
	copy_on_select = true, -- herdr-style: a mouse selection is copied to the + register on release
	image_preview = "inline", -- opened images: "inline" (painted in the buffer, macOS sips) | "quicklook" (placeholder + Quick Look)
	font_family = "terminal", -- "terminal" (NvSinner leaves the font alone) | a member of core.font.FAMILIES
	italic_family = "match", -- "match" (follow font_family) | a member of core.font.ITALICS; Ghostty only
	cursor_trail = false, -- Ghostty GPU shader behind the cursor; applies to every Ghostty window
	mode_tint = true, -- the current line + its number take the mode's accent
	yank_flash = true, -- brief accent wash over yanked text
	animations = false, -- decorative motion (slide, mini.animate, wallpaper float, shimmer); off sets vim.g.minianimate_disable
}

local legacy_file = vim.fn.stdpath("data") .. "/nvsinner-settings.json" -- pre-settings/ location
local file = vim.fn.stdpath("config") .. "/settings/nvsinner-settings.json"
local data = vim.deepcopy(M.defaults)

-- ─── Persistence ─────────────────────────────────────────────────────────────

-- Load the JSON file (missing/corrupt → defaults). `opts.file` is a test seam
-- (mirrors update.lua's { dir = … } and health.lua's { marker = … }).
function M.load(opts)
	if opts and opts.file then
		file = opts.file
	end
	data = vim.deepcopy(M.defaults)
	local fd = io.open(file, "r")
	local migrating = false
	if not fd and not (opts and opts.file) then
		-- One-time migration: fall back to the old stdpath("data") cache and
		-- re-save it into settings/ below (never when a test seam is in play).
		fd = io.open(legacy_file, "r")
		migrating = fd ~= nil
	end
	if not fd then
		return data
	end
	local raw = fd:read("*a")
	fd:close()
	local ok, decoded = pcall(vim.json.decode, raw)
	if ok and type(decoded) == "table" then
		for k in pairs(M.defaults) do
			if decoded[k] ~= nil then
				data[k] = decoded[k]
			end
		end
		-- Migration: the pre-themes "background" ("dark"|"light") key becomes
		-- the equivalent named theme; the stale key drops on the next save.
		if decoded.theme == nil and decoded.background ~= nil then
			data.theme = (decoded.background == "light") and "carbon-light" or "carbon"
		end
	end
	-- Migration: the invented theme names ("kyoto", "moon", …) became the real
	-- scheme names they ported. carbon.theme() resolves an alias on every read
	-- anyway, but healing the value here means the JSON stops carrying a dead
	-- name and :NvSinnerMenu's cycle lands on the right row.
	data.theme = require("core.carbon").resolve_theme(data.theme) or M.defaults.theme
	if migrating then
		M.save()
	end
	return data
end

function M.save()
	vim.fn.mkdir(vim.fn.fnamemodify(file, ":h"), "p")
	local fd = io.open(file, "w")
	if not fd then
		return false
	end
	fd:write(vim.json.encode(data))
	fd:close()
	return true
end

function M.get(key)
	return data[key]
end

-- ─── Appliers ────────────────────────────────────────────────────────────────

-- Re-apply the colorscheme so colors/carbon.lua + every ColorScheme-hooked
-- consumer (ui-touch, ai-activity, chrome specs) re-resolve the carbon roles.
local function reapply_theme()
	vim.o.background = require("core.carbon").background()
	pcall(vim.cmd.colorscheme, "carbon")
end

-- Mute or restore vim.notify. Installed lazily (User VeryLazy) so it wraps
-- whatever ends up being the live notify — noice replaces vim.notify when it
-- loads, and wrapping earlier would be clobbered. WARN and ERROR always pass.
local wrapped_inner = nil
function M.apply_quiet()
	if data.quiet and not wrapped_inner then
		wrapped_inner = vim.notify
		vim.notify = function(msg, level, o)
			if (level or vim.log.levels.INFO) >= vim.log.levels.WARN then
				return wrapped_inner(msg, level, o)
			end
		end
	elseif not data.quiet and wrapped_inner then
		vim.notify = wrapped_inner
		wrapped_inner = nil
	end
end

local apply = {
	theme = function(v)
		vim.g.nvsinner_theme = v
		reapply_theme()
	end,
	transparent = function(v)
		vim.g.nvsinner_transparent = v
		reapply_theme()
	end,
	accent = function(v)
		vim.g.nvsinner_accent = v
		reapply_theme()
	end,
	folder = function(v)
		vim.g.nvsinner_folder = v
		reapply_theme()
	end,
	notif = function(v)
		vim.g.nvsinner_notif = v
		reapply_theme()
	end,
	variables = function(v)
		vim.g.nvsinner_variables = v
		reapply_theme()
	end,
	strings = function(v)
		vim.g.nvsinner_strings = v
		reapply_theme()
	end,
	functions = function(v)
		vim.g.nvsinner_functions = v
		reapply_theme()
	end,
	quiet = function()
		M.apply_quiet()
	end,
	-- No applier: neo-tree's click mappings are installed once at setup() and
	-- their handlers read this value live on every click, so a change takes
	-- effect on the next click without re-running neo-tree's setup.
	tree_click = function() end,
	tree_side = function()
		-- The <leader>e keymap reads the side on every open; just close a tree
		-- that is already showing on the old side.
		if package.loaded["neo-tree"] then
			pcall(vim.cmd, "Neotree close")
		end
	end,
	ai_side = function() end, -- toggleterm listens on User NvSinnerSetting
	ai_complete = function(v)
		pcall(function()
			require("core.ai-complete").set_enabled(v)
		end)
	end,
	ai_model = function() end, -- read at request time by ai-complete.M.model(); nothing to apply live
	inlay_hints = function(v)
		-- Apply to every buffer that already has a capable client attached;
		-- buffers attached later pick the value up in the LspAttach handler.
		pcall(vim.lsp.inlay_hint.enable, v, {})
	end,
	key_timeout = function(v)
		vim.opt.timeoutlen = v
	end,
	minimap = function(v)
		pcall(function()
			require("core.minimap").set_enabled(v)
		end)
	end,
	herdr = function(v)
		pcall(function()
			require("core.herdr").set_enabled(v)
		end)
	end,
	herdr_detail = function() end, -- read at report time by herdr.flush(); nothing to apply live
	-- The wallpaper reads the key on every paint; repaint open dashboards.
	wallpaper_on = function()
		pcall(function()
			require("core.wallpaper").refresh()
		end)
	end,
	copy_on_select = function() end, -- read on every mouse release by core/copy-on-select.lua
	image_preview = function() end, -- read when an image buffer is opened by core/image-open.lua
	font_family = function(v)
		pcall(function()
			require("core.font").apply(v, data.italic_family, data.cursor_trail)
		end)
	end,
	italic_family = function(v)
		pcall(function()
			require("core.font").apply_italic(data.font_family, v, data.cursor_trail)
		end)
	end,
	cursor_trail = function(v)
		pcall(function()
			require("core.font").apply_trail(data.font_family, data.italic_family, v)
		end)
	end,
	mode_tint = function(v)
		pcall(function()
			require("core.mode-tint").set_enabled(v)
		end)
	end,
	yank_flash = function() end, -- read on every yank by core/yank-flash.lua
	-- Every decorative animation honors this global flag; nil (not false) when
	-- on, so the flag is truly unset like a stock session. The slide and
	-- mini.animate read it per animation; the two loops (wallpaper, statusmark)
	-- stop or restart on the `User NvSinnerSetting` event M.set fires afterwards.
	animations = function(v)
		if not v then
			if vim.g.minianimate_disable == nil then
				vim.g.minianimate_disable = true
				vim.g.nvsinner_animations_off_by_menu = true
			end
		elseif vim.g.nvsinner_animations_off_by_menu then
			-- Only clear a flag NvSinner itself set; a user's own stays.
			vim.g.minianimate_disable = nil
			vim.g.nvsinner_animations_off_by_menu = nil
		end
	end,
}

-- Set + persist + apply live + broadcast.
function M.set(key, value)
	if M.defaults[key] == nil then
		return
	end
	data[key] = value
	M.save()
	apply[key](value)
	vim.api.nvim_exec_autocmds("User", {
		pattern = "NvSinnerSetting",
		data = { key = key, value = value },
	})
end

-- ─── Startup ─────────────────────────────────────────────────────────────────

-- Seed the carbon vim.g flags from the persisted values — but only when the
-- flag is not already set by the user (vim.g) or the launch environment, so
-- the documented precedence (vim.g > env > persisted) holds.
local function seed_flag(g, env, value)
	if vim.g[g] == nil and vim.env[env] == nil then
		vim.g[g] = value
	end
end

function M.setup(opts)
	M.load(opts)
	-- 'timeoutlen' has no vim.g/env flag layer (unlike the carbon flags below),
	-- so seed_flag does not apply — apply the persisted value straight over
	-- core/options.lua's baseline.
	vim.opt.timeoutlen = data.key_timeout
	-- The legacy NVSINNER_BACKGROUND env var still overrides (carbon.theme()
	-- falls back to it when the theme flag is unset), so don't seed over it.
	if vim.env.NVSINNER_BACKGROUND == nil then
		seed_flag("nvsinner_theme", "NVSINNER_THEME", data.theme)
	end
	seed_flag("nvsinner_transparent", "NVSINNER_TRANSPARENT", data.transparent)
	seed_flag("nvsinner_accent", "NVSINNER_ACCENT", data.accent)
	seed_flag("nvsinner_folder", "NVSINNER_FOLDER", data.folder)
	seed_flag("nvsinner_notif", "NVSINNER_NOTIF", data.notif)
	seed_flag("nvsinner_variables", "NVSINNER_VARIABLES", data.variables)
	seed_flag("nvsinner_strings", "NVSINNER_STRINGS", data.strings)
	seed_flag("nvsinner_functions", "NVSINNER_FUNCTIONS", data.functions)
	-- Animations: "off" (the default) lands before any panel can open. Never
	-- overrides a flag the user already set in their own config.
	if data.animations == false then
		apply.animations(false)
	end
	-- Neovide has no terminal config to defer to: re-apply the persisted
	-- family to 'guifont' (a no-op everywhere else; never spawns anything).
	pcall(function()
		require("core.font").boot(data.font_family)
	end)
	-- Defer the notify wrap until noice/notify have installed their handlers.
	vim.api.nvim_create_autocmd("User", {
		pattern = "VeryLazy",
		once = true,
		group = vim.api.nvim_create_augroup("nv_settings_quiet", { clear = true }),
		callback = function()
			M.apply_quiet()
		end,
	})
end

M.setup()

return M
