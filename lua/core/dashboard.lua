-- ─── Start screen (native) ───────────────────────────────────────────────────
-- The NvSinner dashboard: shown on an empty `nvim`, reopened with
-- :NvSinnerDashboard. Replaces alpha-nvim with the same identity (logo, buttons,
-- version line, attribution, wallpaper behind) and answers one more question,
-- "what do I resume?":
--   * Resume — the cwd's saved session (branch · age, from core/sessions.lua)
--     and up to 5 recent files under the cwd, on the keys 1-5;
--   * Agents — the live AI columns and their status, from the same snapshot the
--     :NvSinnerAgents cockpit shows. A row opens or focuses its column.
-- Both appear only when they have something to show, and are the first things to
-- go when the window is small (see SHRINK); the buttons never go.
--
-- No timer and no process: everything is read from memory plus a handful of
-- stats, and later changes arrive as events (`User NvSinnerAgentState`,
-- core/version.lua's on_change, resizes, DirChanged). One draw rewrites the
-- buffer, so consecutive events are coalesced and an unchanged screen is left
-- alone — repainting the wallpaper is the expensive part.

local M = {}

M.FILETYPE = "nvsinner-dashboard"
M.WIDTH = 50 -- the menu column
M.RECENTS = 5

M.hover_ns = vim.api.nvim_create_namespace("nvsinner_dashboard_hover")
local ns = vim.api.nvim_create_namespace("nvsinner_dashboard")

-- ─── Content ─────────────────────────────────────────────────────────────────

-- The distressed shade-block mark — the same ASCII art as the README header.
local LOGO = {
	[[██▄   ██ ░▒    ░      ▄███▓▒░ ░█ ██▄   ██ ██▄   ██ ░▒▓██ ▒▄   █████░▄]],
	[[█▓░▒▄ ▀█ ▒▓    ▒░    ▀█▀ ▄    ██ █▓░▒▄ ▀█ █▓░▒▄ ▀█    ░  ▀▓░▄ ██   ▀░▒▄]],
	[[▓▒ ▀▓▒▄░ ▐█▌   ▓▒       ▀░▒▄  ██ ▓▒ ▀▓▒▄░ ▓▒ ▀▓▒▄░   ░▒▀  ▀▀  ▓█▄█▄░▄▒▓▀]],
	[[▒░   ▀▓█  ░▒▄ ▄█▌        ▄▒▓▀ █▓ ▒░   ▀▓█ ▒░   ▀▓█   ▒▓   ▄▀▀ ▒▓ ▀██░▀]],
	[[░     ▒▓   ▀▓▒░▀  ░▒▓███░░▀   ▓▒ ░     ▒▓ ░     ▒▓ ░▒▓███ ░▀▀ ░▒   ▀██▄]],
	[[      ░▒     ▀                ▒░       ░▒       ░▒             ░     ▀█▀]],
	[[                              ░]],
}
local LOGO_WIDTH = 0
for _, line in ipairs(LOGO) do
	LOGO_WIDTH = math.max(LOGO_WIDTH, vim.fn.strdisplaywidth(line))
end

local BUTTONS = {
	{ "f", "Find file", "Telescope find_files" },
	{ "n", "New file", "ene | startinsert" },
	{ "r", "Recent files", "Telescope oldfiles" },
	{ "g", "Find text", "Telescope live_grep" },
	{ "e", "File explorer", "Neotree toggle left" },
	{ "s", "Restore session", "NvSinnerSessionLoad" },
	{ "c", "Configuration", "Telescope find_files cwd=" .. vim.fn.fnameescape(vim.fn.stdpath("config")) },
	{ "l", "Plugins (Lazy)", "Lazy" },
	{ "q", "Quit", "qa" },
}

local STATUS = {
	working = { "working", "NvSinnerAgentWorking" },
	awaiting = { "needs input", "NvSinnerAgentAwaiting" },
	idle = { "idle", "NvSinnerVersion" },
}

-- Logo ramp: base05, then base04 → base03 in even steps.
local function apply_hl()
	local carbon = require("core.carbon")
	local c = carbon.colors()
	local set = vim.api.nvim_set_hl
	set(0, "NvSinnerLogo1", { fg = c.base05, bold = true })
	for i = 2, #LOGO do
		set(0, "NvSinnerLogo" .. i, { fg = carbon.mix(c.base04, c.base03, (i - 2) / (#LOGO - 2)), bold = true })
	end
	set(0, "NvSinnerKey", { fg = c.base09, italic = true })
	set(0, "NvSinnerItem", { fg = c.base04 })
	set(0, "NvSinnerSubtitle", { fg = c.base04, italic = true })
	set(0, "NvSinnerAttrib", { fg = c.base03, italic = true })
	set(0, "NvSinnerHover", { fg = c.base05, bg = c.base02, bold = true })
	set(0, "NvSinnerVersion", { fg = c.base03, italic = true })
	set(0, "NvSinnerUpdateAvail", { fg = c.base10, italic = true })
	-- Same roles as the winbar chips of core/ai-activity.lua, as plain text.
	set(0, "NvSinnerAgentWorking", { fg = c.base12, italic = true })
	set(0, "NvSinnerAgentAwaiting", { fg = c.base10, italic = true })
end

-- Recent files under the cwd that still exist: { path, rel }, newest first.
function M._recents()
	local cwd = vim.fn.getcwd()
	local prefix = cwd:sub(-1) == "/" and cwd or cwd .. "/"
	local out = {}
	for _, path in ipairs(vim.v.oldfiles) do
		if vim.startswith(path, prefix) and not path:find("/.git/", 1, true) then
			local stat = vim.uv.fs_stat(path)
			if stat and stat.type == "file" then
				out[#out + 1] = { path = path, rel = path:sub(#prefix + 1) }
				if #out == M.RECENTS then
					break
				end
			end
		end
	end
	return out
end

local function live_agents()
	return vim.tbl_filter(function(row)
		return row.alive
	end, require("core.agents").snapshot())
end

local function age(mtime)
	local s = os.time() - mtime
	if s < 60 then
		return "just now"
	elseif s < 3600 then
		return math.floor(s / 60) .. "m ago"
	elseif s < 86400 then
		return math.floor(s / 3600) .. "h ago"
	end
	return math.floor(s / 86400) .. "d ago"
end

local function version_line(v, width)
	if v.status == "checking" then
		return "checking for updates…", "NvSinnerVersion"
	elseif v.status == "latest" then
		return "NvSinner is up to date", "NvSinnerVersion"
	elseif v.status == "outdated" then
		local new = require("core.version").display(v.latest)
		local long = "A new version of NvSinner is available (" .. new .. ") — update with :NvSinnerUpdate"
		if vim.fn.strdisplaywidth(long) > width then
			long = new .. " available — :NvSinnerUpdate"
		end
		return long, "NvSinnerUpdateAvail"
	end
	return "", "NvSinnerVersion" -- idle, or an error core/version.lua already reported
end

-- ─── Layout ──────────────────────────────────────────────────────────────────

-- `s` cut to `max` cells with an ellipsis; `keep_end` cuts the front instead (a
-- path's file name is the part worth reading). Control characters become "?":
-- a newline in a file name would otherwise make nvim_buf_set_lines fail.
local function clip(s, max, keep_end)
	s = s:gsub("%c", "?")
	if vim.fn.strdisplaywidth(s) <= max then
		return s
	end
	local n = vim.fn.strchars(s)
	repeat
		n = n - 1
		s = vim.fn.strcharpart(s, keep_end and 1 or 0, n)
	until n <= 0 or vim.fn.strdisplaywidth(s) < max
	return keep_end and "…" .. s or s .. "…"
end

-- Screen rows a plan takes. Must agree with what _layout emits.
local function rows(p)
	local n = p.top + p.logo + p.subtitle + p.after + #BUTTONS + p.gap * (#BUTTONS - 1)
	if p.session or p.recents > 0 then
		n = n + 2 + p.recents
	end
	if p.agents > 0 then
		n = n + 2 + p.agents
	end
	return n + (p.version and p.tail + 1 or 0) + (p.attrib and 2 or 0)
end

-- What to give up while the window is too short, in order; each step is
-- repeated down to its floor before the next one starts.
local SHRINK = {
	{ "recents", 0 },
	{ "agents", 0 },
	{ "top", 1 },
	{ "tail", 1 },
	{ "after", 1 },
	{ "gap", 0 },
	{ "session", false },
	{ "attrib", false },
	{ "version", false },
	{ "subtitle", 0 },
	{ "logo", 0 },
	{ "after", 0 },
	{ "top", 0 },
}

local function plan(data, width, height)
	local p = {
		top = 4,
		logo = width >= LOGO_WIDTH and #LOGO or 1, -- narrow: a one-line wordmark
		subtitle = 2, -- blank + text
		after = 2,
		gap = 1,
		session = data.session ~= nil,
		recents = width >= M.WIDTH and #data.recents or 0,
		agents = width >= 40 and #data.agents or 0,
		tail = 2,
		version = true,
		attrib = true,
	}
	for _, step in ipairs(SHRINK) do
		local key, floor = step[1], step[2]
		while rows(p) > height and p[key] ~= floor do
			if floor == false or key == "logo" or key == "subtitle" then
				p[key] = floor -- all or nothing
			else
				p[key] = p[key] - 1
			end
		end
	end
	return p
end

-- Pure: the screen for `data` in a `width`×`height` window.
--   lines  buffer lines
--   hls    { row0, start_byte, end_byte, group }
--   items  selectable rows, top to bottom: { id, kind, row, col, s, e, … }
--          (1-based row; cursor byte column; the pill's byte span)
function M._layout(data, width, height)
	local p = plan(data, width, height)
	local out = { lines = {}, hls = {}, items = {} }
	local grid = math.min(M.WIDTH, width)
	local grid_pad = string.rep(" ", math.floor((width - grid) / 2))

	local function blank(n)
		for _ = 1, n do
			out.lines[#out.lines + 1] = ""
		end
	end

	-- One line from { text, group } chunks.
	local function push(chunks)
		local line = ""
		for _, c in ipairs(chunks) do
			if c[2] and c[1] ~= "" then
				out.hls[#out.hls + 1] = { #out.lines, #line, #line + #c[1], c[2] }
			end
			line = line .. c[1]
		end
		out.lines[#out.lines + 1] = line
	end

	local function centered(s, group, w)
		push({ { string.rep(" ", math.floor((width - (w or vim.fn.strdisplaywidth(s))) / 2)) }, { s, group } })
	end

	-- A menu row: indented label chunks, then `right` flush with the grid's edge.
	-- The chunks must already fit.
	local function row(label, right, item)
		local w = 2
		local chunks = { { grid_pad .. "  " } }
		for _, c in ipairs(label) do
			w = w + vim.fn.strdisplaywidth(c[1])
			chunks[#chunks + 1] = c
		end
		if right then
			chunks[#chunks + 1] = { string.rep(" ", grid - w - vim.fn.strdisplaywidth(right[1])) }
			chunks[#chunks + 1] = right
		end
		if item then
			item.row = #out.lines + 1
			item.s = #grid_pad + 2
			item.e = item.s
			for _, c in ipairs(label) do
				item.e = item.e + #c[1]
			end
			item.col = item.s + 1
			out.items[#out.items + 1] = item
		end
		push(chunks)
	end

	blank(p.top)
	if p.logo == #LOGO then
		for i, line in ipairs(LOGO) do
			centered(line, "NvSinnerLogo" .. i, LOGO_WIDTH)
		end
	elseif p.logo == 1 then
		centered("NVSINNER", "NvSinnerLogo1")
	end
	if p.subtitle > 0 then
		blank(1)
		centered(clip("‹ the sinner's neovim ide ›", width), "NvSinnerSubtitle")
	end
	blank(p.after)

	for i, b in ipairs(BUTTONS) do
		if i > 1 then
			blank(p.gap)
		end
		local item = { id = b[1], kind = "button", rhs = "<cmd>" .. b[3] .. "<cr>" }
		row({ { clip(b[2], grid - 5), "NvSinnerItem" } }, { b[1], "NvSinnerKey" }, item)
	end

	if p.session or p.recents > 0 then
		blank(1)
		if p.session then
			local s = data.session
			local when = (s.branch and s.branch .. " · " or "") .. age(s.mtime)
			row(
				{ { "Resume  ", "NvSinnerItem" }, { clip(when, grid - 13), "NvSinnerVersion" } },
				{ "s", "NvSinnerKey" },
				{ id = "session", kind = "session", rhs = "<cmd>NvSinnerSessionLoad<cr>" }
			)
		else
			row({ { "Resume", "NvSinnerVersion" } })
		end
		for i = 1, p.recents do
			local f = data.recents[i]
			local rel = clip(f.rel, grid - 5, true)
			local dir, name = rel:match("^(.*/)([^/]*)$")
			row(
				{ { dir or "", "NvSinnerVersion" }, { name or rel, "NvSinnerItem" } },
				{ tostring(i), "NvSinnerKey" },
				{ id = "file:" .. f.path, kind = "recent", path = f.path, digit = i }
			)
		end
	end

	if p.agents > 0 then
		blank(1)
		local cut = p.agents < #data.agents and (" · %d of %d"):format(p.agents, #data.agents) or ""
		row({ { "Agents" .. cut, "NvSinnerVersion" } })
		for i = 1, p.agents do
			local a = data.agents[i]
			local label = clip(a.label, 18)
			local room = grid - 2 - vim.fn.strdisplaywidth(label) - 2 - 13 -- gap + widest status
			row(
				{ { label .. "  ", "NvSinnerItem" }, { clip(a.kind, room), "NvSinnerVersion" } },
				STATUS[a.status],
				{ id = "agent:" .. a.n, kind = "agent", n = a.n }
			)
		end
	end

	if p.version then
		blank(p.tail)
		local s, group = version_line(data.version, width)
		centered(clip(s, width), group)
	end
	if p.attrib then
		blank(1)
		centered(clip("andersoftware.com · github.com/anderssonq/nvsinner", width), "NvSinnerAttrib")
	end
	return out
end

-- ─── Drawing ─────────────────────────────────────────────────────────────────

-- Live dashboards: buf → { data, screen (last _layout + its size), sel (item id) }
local states = {}

function M._state(buf) -- test seam
	return states[buf]
end

local function current_item(st)
	for _, it in ipairs(st.screen and st.screen.items or {}) do
		if it.id == st.sel then
			return it
		end
	end
end

local function window_of(buf)
	local cur = vim.api.nvim_get_current_win()
	return vim.api.nvim_win_get_buf(cur) == buf and cur or vim.fn.win_findbuf(buf)[1]
end

-- Put the cursor and the hover pill on the selected item.
local function show_selection(win, buf, st)
	local it = current_item(st)
	vim.api.nvim_buf_clear_namespace(buf, M.hover_ns, 0, -1)
	if it then
		pcall(vim.api.nvim_win_set_cursor, win, { it.row, it.col })
		vim.api.nvim_buf_set_extmark(buf, M.hover_ns, it.row - 1, it.s, {
			end_col = it.e,
			hl_group = "NvSinnerHover",
			priority = 1000,
		})
	end
end

local function draw(buf, force)
	local st = states[buf]
	local win = st and window_of(buf)
	if not win then
		return
	end
	local version = require("core.version")
	st.data.version = { status = version.status(), latest = version.latest() }
	local width, height = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
	local screen = M._layout(st.data, width, height)
	screen.width, screen.height = width, height
	if not force and vim.deep_equal(screen, st.screen) then
		return
	end
	st.screen = screen
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, screen.lines)
	vim.bo[buf].modifiable = false
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	for _, h in ipairs(screen.hls) do
		vim.api.nvim_buf_set_extmark(buf, ns, h[1], h[2], { end_col = h[3], hl_group = h[4] })
	end
	if not current_item(st) then
		st.sel = screen.items[1].id
	end
	show_selection(win, buf, st)
	-- A window that was too small may still be scrolled; the wallpaper paints
	-- from the first visible row, so settle the view before it.
	if #screen.lines <= height then
		vim.api.nvim_win_call(win, function()
			vim.fn.winrestview({ topline = 1 })
		end)
	end
	pcall(require("core.wallpaper").paint, win, buf)
end

local function draw_all(force)
	for buf in pairs(states) do
		draw(buf, force)
	end
end

local function read_places(data)
	data.session = require("core.sessions").info()
	data.recents = M._recents()
end

-- Run `refresh(data)` on every dashboard and redraw, once per event-loop turn
-- however many events asked for it.
local pending = {}
local function later(key, refresh)
	if pending[key] or next(states) == nil then
		return
	end
	pending[key] = true
	vim.schedule(function()
		pending[key] = nil
		for _, st in pairs(states) do
			refresh(st.data)
		end
		draw_all()
	end)
end

-- ─── Selection and actions ───────────────────────────────────────────────────

-- Snap the cursor to an item: the one on its row, else the next one in the
-- direction it was travelling (so j/k step over the blank rows).
local function snap(buf)
	local st = states[buf]
	local win = vim.api.nvim_get_current_win()
	if not (st and st.screen) or vim.api.nvim_win_get_buf(win) ~= buf then
		return
	end
	local row, from = vim.api.nvim_win_get_cursor(win)[1], current_item(st)
	local items = st.screen.items
	local target
	if from and row < from.row then
		target = items[1]
		for _, it in ipairs(items) do
			if it.row <= row then
				target = it
			end
		end
	else
		target = items[#items]
		for i = #items, 1, -1 do
			if items[i].row >= row then
				target = items[i]
			end
		end
	end
	st.sel = target.id
	show_selection(win, buf, st)
end

local function run(it)
	if it.rhs then
		vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(it.rhs, true, false, true), "t", false)
	elseif it.path then
		vim.cmd.edit(vim.fn.fnameescape(it.path))
	else
		-- Read the session live: its column may have been opened or hidden since
		-- the last draw.
		local sessions = require("core.ai-sessions")
		for _, s in ipairs(sessions.sessions()) do
			if s.n == it.n then
				return sessions.reveal(s)
			end
		end
	end
end

--- Run the selected item.
function M.press()
	local st = states[vim.api.nvim_get_current_buf()]
	local it = st and current_item(st)
	if it then
		run(it)
	end
end

local function item_under_mouse()
	local win = vim.api.nvim_get_current_win()
	local st = states[vim.api.nvim_win_get_buf(win)]
	local row = st and require("core.mouse").clicked_line(win)
	for _, it in ipairs(row and st.screen.items or {}) do
		if it.row == row then
			return it, st, win
		end
	end
end

function M._on_hover()
	local it, st, win = item_under_mouse()
	if it and it.id ~= st.sel then
		st.sel = it.id
		show_selection(win, vim.api.nvim_win_get_buf(win), st)
	end
end

function M._on_click()
	local it, st, win = item_under_mouse()
	if it then
		st.sel = it.id
		show_selection(win, vim.api.nvim_win_get_buf(win), st)
		run(it)
	end
end

local function set_keymaps(buf)
	local function map(lhs, rhs, desc)
		vim.keymap.set("n", lhs, rhs, { buffer = buf, silent = true, nowait = true, desc = "Dashboard: " .. desc })
	end
	for _, b in ipairs(BUTTONS) do
		map(b[1], "<cmd>" .. b[3] .. "<cr>", b[2])
	end
	-- All five digits: rows come and go while the screen is up.
	for i = 1, M.RECENTS do
		map(tostring(i), function()
			for _, it in ipairs(states[buf].screen.items) do
				if it.digit == i then
					return run(it)
				end
			end
		end, "open recent file " .. i)
	end
	map("<CR>", M.press, "run the selected item")
	map("<LeftRelease>", M._on_click, "run the item under the mouse")
	map("<MouseMove>", M._on_hover, "hover the item under the mouse")
end

-- ─── Opening ─────────────────────────────────────────────────────────────────

-- Is the alpha-nvim tombstone (lua/plugins/ui/dashboard.lua) switched back on?
-- Then it owns the start screen. lazy keeps disabled specs out of `plugins`.
local function alpha_enabled()
	local config = package.loaded["lazy.core.config"]
	return config ~= nil and config.plugins ~= nil and config.plugins["alpha-nvim"] ~= nil
end

-- Registered with the first dashboard; idle while none is open.
local wired = false
local function wire_events()
	if wired then
		return
	end
	wired = true
	apply_hl()
	local group = vim.api.nvim_create_augroup("nv_dashboard", { clear = true })
	local function on(event, callback, pattern)
		vim.api.nvim_create_autocmd(event, { group = group, pattern = pattern, callback = callback })
	end
	on({ "VimResized", "WinResized" }, function()
		draw_all()
	end)
	on("ColorScheme", function()
		apply_hl()
		draw_all(true) -- the wallpaper's own groups were cleared with the scheme
	end)
	on("DirChanged", function()
		later("places", read_places)
	end)
	on("User", function()
		later("agents", function(data)
			data.agents = live_agents()
		end)
	end, "NvSinnerAgentState")
	require("core.version").on_change(function()
		draw_all()
	end)
end

local function show(win, buf)
	wire_events()
	local function set(name, value)
		vim.api.nvim_set_option_value(name, value, { scope = "local", win = win })
	end
	for name, value in pairs({
		wrap = false,
		colorcolumn = "",
		foldlevel = 999,
		foldcolumn = "0",
		cursorcolumn = false,
		cursorline = false,
		number = false,
		relativenumber = false,
		list = false,
		spell = false,
		signcolumn = "no",
		winhighlight = "", -- reopened over a file: drop that pane's focus tint
	}) do
		set(name, value)
	end
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].buflisted = false
	vim.bo[buf].matchpairs = ""
	vim.bo[buf].swapfile = false
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].synmaxcol = 0
	vim.bo[buf].filetype = M.FILETYPE

	local st = { data = { agents = live_agents() } }
	read_places(st.data)
	states[buf] = st
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = buf,
		callback = function()
			states[buf] = nil
		end,
	})
	vim.api.nvim_create_autocmd("CursorMoved", {
		buffer = buf,
		callback = function()
			snap(buf)
		end,
	})
	set_keymaps(buf)
	-- Before the draw, so the first frame already says "checking"; the once-guard
	-- makes reopening free.
	require("core.version").check()
	draw(buf)
end

--- Open the start screen in an ordinary editor window, or go to the one already
--- on this tab.
function M.open()
	if alpha_enabled() then
		vim.cmd("Alpha")
		return
	end
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if states[vim.api.nvim_win_get_buf(win)] then
			vim.api.nvim_set_current_win(win)
			return
		end
	end
	-- Never over a terminal column, the file tree or a float.
	local win = require("core.window-picker").editable_win(0)
	if win then
		vim.api.nvim_set_current_win(win)
	else
		vim.cmd("topleft vnew")
		win = vim.api.nvim_get_current_win()
	end
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_win_set_buf(win, buf)
	show(win, buf)
end

-- ─── Startup ─────────────────────────────────────────────────────────────────

M._stdin = false -- `… | nvim -`
M._headless = function()
	return #vim.api.nvim_list_uis() == 0
end
M._argv = function()
	return vim.v.argv
end

-- Only an empty, interactive `nvim`: alpha's guards, plus stdin and headless.
function M._should_open()
	if alpha_enabled() or M._stdin or M._headless() or vim.fn.argc() > 0 or not vim.o.modifiable then
		return false
	end
	local lines = vim.api.nvim_buf_get_lines(0, 0, 2, false)
	if #lines > 1 or (lines[1] or "") ~= "" then
		return false
	end
	local cur = vim.api.nvim_get_current_buf()
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		local buf = vim.api.nvim_win_get_buf(win)
		if buf ~= cur and vim.bo[buf].buflisted then
			return false
		end
	end
	-- Commands on the command line usually mean scripting; a --startuptime run
	-- opens regardless, so it measures the real thing.
	for _, arg in ipairs(M._argv()) do
		if arg == "--startuptime" then
			return true
		elseif arg == "-b" or arg == "-c" or arg == "-S" or vim.startswith(arg, "+") then
			return false
		end
	end
	return true
end

local startup = vim.api.nvim_create_augroup("nv_dashboard_start", { clear = true })
vim.api.nvim_create_autocmd("StdinReadPre", {
	group = startup,
	callback = function()
		M._stdin = true
	end,
})
vim.api.nvim_create_autocmd("VimEnter", {
	group = startup,
	once = true,
	nested = true, -- so FileType and friends fire for the new screen
	callback = function()
		if M._should_open() then
			-- Reuse the empty startup buffer instead of leaving it in the list.
			show(vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf())
		end
	end,
})

vim.api.nvim_create_user_command("NvSinnerDashboard", M.open, {
	desc = "Start screen: resume the session, recent files and agents",
})

return M
