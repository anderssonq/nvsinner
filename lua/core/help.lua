-- ─── :NvSinnerHelp — command palette for the distro's own commands ───────────
-- A Mason-style floating panel listing every NvSinner command (title + muted
-- description); picking one RUNS it and auto-closes the modal, so this doubles
-- as the discoverability entry point for the whole :NvSinner* surface.
-- Keyboard-driven like :NvSinnerMenu (j/k move, <CR>/<Space>/l run, 1-9 jump,
-- q/<Esc> close) AND mouse-driven (hover moves the selection, click runs).
--
-- The list is built on every open by scanning nvim_get_commands() for names
-- starting with "NvSinner" (their `definition` carries the desc for Lua
-- commands on 0.12; 0.13 moved it to `desc`), so future commands show up here without
-- touching this file; EXTRAS appends non-command entry points (:checkhealth
-- nvsinner). DESCS overrides a discovered desc where a keymap hint helps.
-- Styling reuses the NvMenu* groups (re-declared so the module stands alone).

local M = {}

local version = require("core.version") -- title version ("v1.0.0") + update-check state

-- Highlight groups: same names + roles as core/menu.lua on purpose (identical
-- values, so double-applying is harmless). Fg-only, so they inherit the float
-- surface and survive transparent mode.
local function apply_hl()
	local c = require("core.carbon").colors()
	local set = vim.api.nvim_set_hl
	set(0, "NvMenuKey", { fg = c.base09, bold = true }) -- the 1-9 shortcut digits
	set(0, "NvMenuLabel", { fg = c.base04 })
	set(0, "NvMenuMuted", { fg = c.base03, italic = true }) -- descriptions, hints
	set(0, "NvMenuSel", { bg = c.base01 }) -- selected row wash (solid on purpose)
	set(0, "NvMenuSection", { fg = c.base03, bold = true }) -- section headers + rules
	-- Solid modal surface, darker than the editor AND the regular floats, so the
	-- modal reads as its own layer (solid on purpose — same rationale as
	-- NvMenuSel: contrast must survive transparent mode).
	set(0, "NvMenuNormal", { fg = c.base04, bg = c.shade })
	set(0, "NvMenuBorder", { fg = c.base02, bg = c.shade })
end
apply_hl()
vim.api.nvim_create_autocmd("ColorScheme", {
	group = vim.api.nvim_create_augroup("nv_help_hl", { clear = true }),
	pattern = "*",
	callback = apply_hl,
})

-- ─── The command list ────────────────────────────────────────────────────────

-- Description overrides for discovered commands (keymap hints and phrasing the
-- command's own desc can't carry). Anything not listed falls back to the desc
-- registered with nvim_create_user_command.
local DESCS = {
	NvSinnerAgentMode = "Agent mode — git diff beside the AI column, following its edits (<leader>ga)",
	NvSinnerIA = "AI hub — completion on/off, model, Ask-AI, prompts (<leader>xi)",
	NvSinnerMenu = "Settings modal — theme, accent, panel sides (<leader>xm)",
	NvSinnerMinimap = "Code minimap — braille overview on the right edge (<leader>xn)",
	NvSinnerReplace = "Replace a word — this file, one by one, or the whole project (<leader>rw)",
	NvSinnerSymbols = "Document symbols — jump to one (<leader>cs / <leader>xo)",
	NvSinnerSync = "Float plugins + Mason to latest — rewrites lockfile (<leader>xS)",
	NvSinnerCrumbs = "Breadcrumb dropdown — siblings of the current symbol; 0 = top level",
	NvSinnerToasts = "Recent notifications of this session",
	NvSinnerUpdate = "git pull + restore pinned plugins + checkhealth (<leader>xu)",
	NvSinnerWallpaper = "Dashboard wallpaper — toggle, or :NvSinnerWallpaper on | off",
}

-- Commands NOT listed here: they live inside the :NvSinnerIA hub modal, so the
-- palette shows a single "NvSinnerIA" AI entry instead of scattered rows.
local EXCLUDE = {
	NvSinnerAgents = true,
	NvSinnerAIClear = true,
	NvSinnerAskAI = true,
	NvSinnerComplete = true,
	NvSinnerCompleteToggle = true,
	NvSinnerPrompts = true,
}

-- Section per command; anything unlisted lands in "other". SECTIONS fixes the
-- display order; each present section renders as a muted rule header.
local SECTIONS = { "ai", "editor", "settings", "maintenance", "other" }
local SECTION_OF = {
	NvSinnerIA = "ai",
	NvSinnerAgentMode = "editor",
	NvSinnerReplace = "editor",
	NvSinnerMinimap = "editor",
	NvSinnerSymbols = "editor",
	NvSinnerMenu = "settings",
	NvSinnerWallpaper = "settings",
	NvSinnerSync = "maintenance",
	NvSinnerCrumbs = "editor",
	NvSinnerToasts = "maintenance",
	NvSinnerUpdate = "maintenance",
}

-- Entry points that are not :NvSinner* user commands but belong in the palette.
local EXTRAS = {
	{
		title = ":checkhealth nvsinner",
		cmd = "checkhealth nvsinner",
		desc = "Report missing external tools (<leader>xc)",
		section = "maintenance",
	},
	-- Neovim 0.12's bundled undo-history browser. `cmd` is run through a bare
	-- vim.cmd() (see M.run), so the bar chains the packadd with the command it
	-- registers; packadd is idempotent, so re-running it costs nothing.
	{
		title = ":Undotree",
		cmd = "packadd nvim.undotree | Undotree",
		desc = "Undo-history browser — Neovim 0.12 builtin (<leader>u)",
		section = "editor",
	},
}

local WIDTH = 64
local HINT = "j/k move · ⏎ run · 1-9 jump · q close"
local DESC_PAD = 6 -- indent under the title, past the "  ▸ N  " head
local TOP_PAD = 1
local ns = vim.api.nvim_create_namespace("nvsinner_help")

local items = {}

-- Rebuild the list: every NvSinner* user command (except this modal's own)
-- plus the EXTRAS, grouped by section (SECTIONS order, then by name). Also
-- computes the layout (each item's buffer line + the section header lines),
-- since headers make the rows non-uniform. Returns the items (test seam).
local headers = {} -- { line = <1-based buffer line>, text = "AI" }
local line_map = {} -- buffer line → item index (both of an item's rows)
local content_lines = 0

function M.refresh()
	items = {}
	for name, def in pairs(vim.api.nvim_get_commands({})) do
		if name:match("^NvSinner") and name ~= "NvSinnerHelp" and not EXCLUDE[name] then
			-- nvim_get_commands' `definition` mangles multi-byte chars and
			-- <...> keycodes for Lua commands (raw <e2><80>… bytes in the
			-- modal); strtrans() changing the string is the corruption tell —
			-- fall back to blank rather than render garbage.
			local desc = DESCS[name] or def.desc or def.definition or ""
			if vim.fn.strtrans(desc) ~= desc then
				desc = ""
			end
			table.insert(items, {
				title = ":" .. name,
				cmd = name,
				desc = desc,
				section = SECTION_OF[name] or "other",
			})
		end
	end
	vim.list_extend(items, vim.deepcopy(EXTRAS))
	local order = {}
	for i, s in ipairs(SECTIONS) do
		order[s] = i
	end
	table.sort(items, function(a, b)
		local sa, sb = order[a.section] or #SECTIONS, order[b.section] or #SECTIONS
		if sa ~= sb then
			return sa < sb
		end
		return a.title < b.title
	end)

	-- Layout: a header line before each section's first item, two lines per item.
	headers, line_map = {}, {}
	local line = TOP_PAD
	local prev
	for i, it in ipairs(items) do
		if it.section ~= prev then
			line = line + 1
			table.insert(headers, { line = line, text = it.section:upper() })
			prev = it.section
		end
		line = line + 1
		it.line = line
		line_map[line] = i
		line = line + 1
		line_map[line] = i
	end
	content_lines = line
	return items
end

-- ─── Rendering ───────────────────────────────────────────────────────────────
-- Two buffer lines per command (title row + muted description row) plus a
-- header line before each section, so rows are NON-uniform: the line→item math
-- lives in the layout computed by refresh() (items[i].line + line_map).

local ui = { win = nil, buf = nil, sel = 1, hover_line = -1 }

local function is_open()
	return ui.win and vim.api.nvim_win_is_valid(ui.win)
end

-- Border title: distro version via core/version.display() ("v1.0.0"), plus
-- the update-check status once known; the middle-dot idiom matches ia.lua's
-- "NvSinner · AI". Nothing reads the title length (title_pos centers it,
-- padding keys off WIDTH), so it can grow.
local function win_title()
	local suffix = ""
	local st = version.status()
	if st == "outdated" then
		suffix = " · update available"
	elseif st == "checking" then
		suffix = " · checking…"
	elseif st == "latest" then
		suffix = " · up to date"
	end
	return "  NvSinner commands · " .. version.display() .. suffix .. " "
end

-- Retitle the open modal when the version check resolves (open() is one of
-- the check's two triggers, so "· checking…" can be on screen when the result
-- lands). A closed modal is skipped — the next open() rebuilds the title from
-- current state; pcall covers a teardown race.
version.on_change(function()
	if is_open() then
		pcall(vim.api.nvim_win_set_config, ui.win, { title = win_title(), title_pos = "center" })
	end
end)

local function title_line(i) -- buffer line (1-based) of item i's title row
	return items[i] and items[i].line or TOP_PAD + 1
end

local function line_to_item(line) -- both of an item's rows map back; headers → nil
	return line_map[line]
end

-- Truncate to the modal width without splitting a multi-byte char.
local function fit(s, max)
	if vim.fn.strdisplaywidth(s) <= max then
		return s
	end
	return vim.fn.strcharpart(s, 0, max - 1) .. "…"
end

local function render()
	local lines, spans = {}, {}
	for l = 1, content_lines do
		lines[l] = ""
	end
	for _, h in ipairs(headers) do
		-- " ─ AI ────────…" — a muted rule that carries the section name.
		local label = " ─ " .. h.text .. " "
		lines[h.line] = label .. string.rep("─", math.max(0, WIDTH - vim.fn.strdisplaywidth(label) - 2))
	end
	for i, it in ipairs(items) do
		-- Built in segments so the highlight byte offsets are exact (the ▸
		-- marker is multi-byte, so fixed columns would drift).
		local head = string.format(" %s %d  ", (i == ui.sel) and "▸" or " ", i)
		local title = fit(it.title, WIDTH - vim.fn.strdisplaywidth(head) - 1)
		spans[i] = { head = #head, total = #head + #title }
		lines[it.line] = head .. title
		lines[it.line + 1] = string.rep(" ", DESC_PAD) .. fit(it.desc, WIDTH - DESC_PAD - 1)
	end
	table.insert(lines, "")
	local pad = math.max(0, math.floor((WIDTH - vim.fn.strdisplaywidth(HINT)) / 2))
	table.insert(lines, string.rep(" ", pad) .. HINT)

	vim.bo[ui.buf].modifiable = true
	vim.api.nvim_buf_set_lines(ui.buf, 0, -1, false, lines)
	vim.bo[ui.buf].modifiable = false

	vim.api.nvim_buf_clear_namespace(ui.buf, ns, 0, -1)
	local ext = vim.api.nvim_buf_set_extmark
	for _, h in ipairs(headers) do
		ext(ui.buf, ns, h.line - 1, 0, { end_col = #lines[h.line], hl_group = "NvMenuSection" })
	end
	for i in ipairs(items) do
		local row = title_line(i) - 1 -- extmarks are 0-based
		local s = spans[i]
		ext(ui.buf, ns, row, 0, { end_col = s.head, hl_group = "NvMenuKey" })
		ext(ui.buf, ns, row, s.head, { end_col = s.total, hl_group = "NvMenuLabel" })
		ext(ui.buf, ns, row + 1, 0, { end_col = #lines[row + 2], hl_group = "NvMenuMuted" })
		if i == ui.sel then
			ext(ui.buf, ns, row, 0, { line_hl_group = "NvMenuSel" })
			ext(ui.buf, ns, row + 1, 0, { line_hl_group = "NvMenuSel" })
		end
	end
	ext(ui.buf, ns, #lines - 1, 0, { end_col = #lines[#lines], hl_group = "NvMenuMuted" })

	if is_open() and #items > 0 then
		vim.api.nvim_win_set_cursor(ui.win, { title_line(ui.sel), 1 })
	end
end

function M.close()
	if is_open() then
		pcall(vim.api.nvim_win_close, ui.win, true)
	end
	if ui.buf and vim.api.nvim_buf_is_valid(ui.buf) then
		pcall(vim.api.nvim_buf_delete, ui.buf, { force = true })
	end
	ui.win, ui.buf = nil, nil
end

-- Move the selection by delta (clamped).
function M.move(delta)
	if #items == 0 then
		return
	end
	ui.sel = math.min(#items, math.max(1, ui.sel + delta))
	render()
end

-- Run the selected command and auto-close. Closing FIRST matters: the target
-- may open its own modal (:NvSinnerMenu, :NvSinnerPrompts) or window
-- (:checkhealth) and must not land inside this float. Returns the command it
-- ran (test seam; nil when nothing selected).
function M.run()
	local it = items[ui.sel]
	if not it then
		return nil
	end
	M.close()
	vim.cmd(it.cmd)
	return it.cmd
end

-- Mouse: click a command (either of its two rows) → select it and run.
local function on_click()
	local mp = vim.fn.getmousepos()
	if mp.winid ~= ui.win then
		return
	end
	local i = line_to_item(mp.line)
	if i then
		ui.sel = i
		M.run()
	end
end

-- Mouse hover: move the selection pill onto the command under the pointer
-- (same feel as :NvSinnerMenu; the buffer-local map also shadows ui-touch's
-- LSP-hover handler over the modal).
local function on_hover()
	local mp = vim.fn.getmousepos()
	if mp.winid ~= ui.win or mp.line == ui.hover_line then
		return
	end
	ui.hover_line = mp.line
	local i = line_to_item(mp.line)
	if i and i ~= ui.sel then
		ui.sel = i
		render()
	end
end

function M.open()
	if is_open() then
		vim.api.nvim_set_current_win(ui.win)
		return
	end
	version.check() -- once-per-session; headless no-op, so tests stay deterministic
	M.refresh() -- re-scan so commands registered after boot show up
	ui.sel = math.min(ui.sel, math.max(1, #items))
	ui.hover_line = -1
	ui.buf = vim.api.nvim_create_buf(false, true)
	vim.bo[ui.buf].buftype = "nofile"
	vim.bo[ui.buf].bufhidden = "wipe"
	vim.bo[ui.buf].filetype = "nvsinner-help"

	local height = math.min(content_lines + 2, vim.o.lines - 4)
	ui.win = vim.api.nvim_open_win(ui.buf, true, {
		relative = "editor",
		style = "minimal",
		border = "rounded",
		title = win_title(),
		title_pos = "center",
		width = WIDTH,
		height = height,
		row = math.max(1, math.floor((vim.o.lines - height) / 2) - 1),
		col = math.max(0, math.floor((vim.o.columns - WIDTH) / 2)),
	})
	vim.wo[ui.win].winhighlight = "Normal:NvMenuNormal,FloatBorder:NvMenuBorder"
	vim.wo[ui.win].cursorline = false
	require("core.backdrop").attach(ui.win) -- dim the editor behind the modal

	local function map(lhs, rhs)
		vim.keymap.set("n", lhs, rhs, { buffer = ui.buf, nowait = true, silent = true })
	end
	map("j", function()
		M.move(1)
	end)
	map("k", function()
		M.move(-1)
	end)
	map("<Down>", function()
		M.move(1)
	end)
	map("<Up>", function()
		M.move(-1)
	end)
	map("<CR>", M.run)
	map("<Space>", M.run)
	map("l", M.run)
	map("<Right>", M.run)
	for i = 1, math.min(9, #items) do
		map(tostring(i), function()
			ui.sel = i
			render()
		end)
	end
	map("<LeftRelease>", on_click)
	map("<MouseMove>", on_hover)
	map("q", M.close)
	map("<Esc>", M.close)

	render()
end

vim.api.nvim_create_user_command("NvSinnerHelp", M.open, {
	desc = "NvSinner command palette (pick a command to run it)",
})

return M
