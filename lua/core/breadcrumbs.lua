-- ─── Breadcrumb winbar: dir > dir > file > symbol > symbol ───────────────────
-- Native replacement for barbecue.nvim (archived upstream) + nvim-navic. Owns
-- the winbar of code windows: the path and the LSP symbols around the cursor on
-- the left, core/filebadge.lua's badge on the right. The other winbars keep
-- their owners: markdown = filebadge, terminals = ui-touch / ai-activity,
-- neo-tree = its source selector, diffview = diffview.
--
-- Two halves, kept apart on purpose:
--   * M.winbar() is evaluated on every redraw of every window, so it only reads
--     tables: the cached path parts and symbol tree, plus the cursor of the
--     window being drawn. No LSP request and no path resolution there.
--   * autocmds fill those tables: a coalesced pass over the tabpage's windows
--     sets the option and resolves the path, and a debounced
--     textDocument/documentSymbol request refreshes the tree.
--
-- Clicking the file crumb or a symbol crumb opens a dropdown with that crumb's
-- siblings; :NvSinnerCrumbs [level] does the same from the keyboard.
local M = {}

local api = vim.api
local badge = require("core.filebadge")
local symbols = require("core.symbols") -- symbol rows, kind icons, NvMenu* groups

M.EXPR = "%{%v:lua.require'core.breadcrumbs'.winbar()%}"
M.DEBOUNCE_MS = 200

local METHOD = "textDocument/documentSymbol"
-- A Vue SFC has two capable clients on purpose. vue_ls understands the whole
-- file, vtsls only its script; everywhere else the first client wins.
local PREFERENCE = { "vue_ls", "vtsls" }
local SKIP_FT = { markdown = true, netrw = true, toggleterm = true }

local SEP = vim.fn.nr2char(0xEAB6) -- codicon chevron-right
local SEP_WIDTH = 3 -- the chevron and a space on each side

local function apply_hl()
	local c = require("core.carbon").colors()
	local set = api.nvim_set_hl
	set(0, "NvCrumbDir", { fg = c.base03 })
	set(0, "NvCrumbFile", { fg = c.base04, bold = true })
	set(0, "NvCrumbSep", { fg = c.base02 }) -- separators and the ellipsis
	set(0, "NvCrumbIcon", { fg = c.base09 })
	set(0, "NvCrumbSymbol", { fg = c.base04 })
end

-- ─── State ───────────────────────────────────────────────────────────────────

-- bufnr -> {
--   path     { dirs = string[], file = string }, nil = resolve on the next pass
--   nodes    symbol tree: core/symbols.lua rows + `range` + `children`
--   encoding position encoding of the client that answered
--   tick     changedtick the latest request was sent for
--   seq      id of the latest request; an older reply is dropped
-- }
local bufs = {}

local function state(buf)
	bufs[buf] = bufs[buf] or { seq = 0 }
	return bufs[buf]
end

local function owns_buf(buf)
	return vim.bo[buf].buftype == "" and not SKIP_FT[vim.bo[buf].filetype] and api.nvim_buf_get_name(buf) ~= ""
end

local function owns_win(win)
	return api.nvim_win_get_config(win).relative == ""
		-- A bar on one side of a diff only would push its rows out of line.
		and not vim.wo[win].diff
		and owns_buf(api.nvim_win_get_buf(win))
end

local function resolve_path(buf)
	local name = api.nvim_buf_get_name(buf)
	local dir = vim.fn.fnamemodify(name, ":~:.:h")
	local dirs = {}
	if dir ~= "." then
		local scheme, rest = dir:match("^(%a[%w+.-]*://)(.*)$")
		if scheme then
			dirs[1], dir = scheme, rest
		elseif dir:sub(1, 1) == "/" then
			dirs[1] = "/"
		end
		vim.list_extend(dirs, vim.split(dir, "/", { trimempty = true }))
	end
	return { dirs = dirs, file = vim.fn.fnamemodify(name, ":t") }
end

-- ─── Symbol tree ─────────────────────────────────────────────────────────────

local function before(a, b)
	return a.line < b.line or (a.line == b.line and a.character < b.character)
end

local function build(list)
	local nodes = {}
	for _, s in ipairs(list or {}) do
		local node = symbols.row(s, 0)
		if node then
			node.name = node.name:gsub("%c+", " ")
			node.range = s.range or s.selectionRange or s.location.range
			node.children = build(s.children)
			nodes[#nodes + 1] = node
		end
	end
	return nodes
end

-- SymbolInformation[] has no hierarchy: rebuild it from range containment.
local function nest(nodes)
	table.sort(nodes, function(a, b)
		if before(a.range.start, b.range.start) then
			return true
		end
		return not before(b.range.start, a.range.start) and before(b.range["end"], a.range["end"])
	end)
	local top, stack = {}, {}
	for _, node in ipairs(nodes) do
		while #stack > 0 and before(stack[#stack].range["end"], node.range["end"]) do
			stack[#stack] = nil
		end
		table.insert(#stack > 0 and stack[#stack].children or top, node)
		stack[#stack + 1] = node
	end
	return top
end

local function buf_line(buf, lnum)
	return api.nvim_buf_get_lines(buf, lnum, lnum + 1, false)[1] or ""
end

--- Path through the tree to the cursor of `win`: a list of { node, siblings },
--- outermost first.
local function chain(win, st)
	local out, nodes = {}, st.nodes
	if not nodes or #nodes == 0 then
		return out
	end
	local cursor = api.nvim_win_get_cursor(win)
	local lnum, col = cursor[1] - 1, cursor[2]
	if col > 0 and st.encoding ~= "utf-8" then
		col = vim.str_utfindex(buf_line(api.nvim_win_get_buf(win), lnum), st.encoding, col, false)
	end
	local pos = { line = lnum, character = col }
	while nodes do
		local hit
		for _, node in ipairs(nodes) do
			local r = node.range
			if
				-- Lines first: it rejects nearly every sibling without a call,
				-- which matters because this runs on every redraw.
				r.start.line <= lnum
				and r["end"].line >= lnum
				and not before(pos, r.start)
				and before(pos, r["end"])
				and not (hit and before(r.start, hit.range.start)) -- innermost start wins
			then
				hit = node
			end
		end
		if not hit then
			break
		end
		out[#out + 1] = { node = hit, siblings = nodes }
		nodes = hit.children
	end
	return out
end

-- ─── Rendering ───────────────────────────────────────────────────────────────

-- A crumb is { level?, width, parts = { { text, highlight }, … } }. `level` makes
-- it clickable: 0 = the file, n = the nth symbol.
local function crumb(level, ...)
	local c = { level = level, width = 0, parts = { ... } }
	for _, p in ipairs(c.parts) do
		c.width = c.width + api.nvim_strwidth(p[1])
	end
	return c
end

local function ellipsis()
	return crumb(nil, { "…", "NvCrumbSep" })
end

--- The crumbs of `win` that fit in `room` columns. Directories go first, from
--- the left, then the outer symbols; the file crumb goes last, and only where
--- the badge (which repeats the name) leaves no space for it.
local function fit(win, st, room)
	local dirs, syms = {}, {}
	for i, dir in ipairs(st.path.dirs) do
		dirs[i] = crumb(nil, { dir, "NvCrumbDir" })
	end
	local icon, group = badge.icon(st.path.file)
	local name = { st.path.file, "NvCrumbFile" }
	local file = icon and crumb(0, { icon .. " ", group }, name) or crumb(0, name)
	for i, link in ipairs(chain(win, st)) do
		syms[i] = crumb(i, { symbols.icon(link.node.kind) .. " ", "NvCrumbIcon" }, { link.node.name, "NvCrumbSymbol" })
	end

	local function attempt(cut_dirs, cut_syms)
		local out = {}
		if cut_dirs > 0 then
			out[1] = ellipsis()
		end
		vim.list_extend(out, dirs, cut_dirs + 1)
		out[#out + 1] = file
		if cut_syms > 0 then
			out[#out + 1] = ellipsis()
		end
		vim.list_extend(out, syms, cut_syms + 1)
		local width = SEP_WIDTH * (#out - 1)
		for _, c in ipairs(out) do
			width = width + c.width
		end
		return width <= room and out or nil
	end

	for cut = 0, #dirs do
		local out = attempt(cut, 0)
		if out then
			return out
		end
	end
	for cut = 1, #syms do
		local out = attempt(#dirs, cut)
		if out then
			return out
		end
	end
	return file.width <= room and { file } or {}
end

--- Evaluator behind M.EXPR. During winbar evaluation the current window is the
--- one being drawn.
function M.winbar()
	local win = api.nvim_get_current_win()
	local st = bufs[api.nvim_win_get_buf(win)]
	local right, badge_width = badge.fragment()
	local out = { " " }
	if st and st.path then
		-- 2 = the leading space and the minimum gap before the badge.
		for i, c in ipairs(fit(win, st, api.nvim_win_get_width(win) - badge_width - 2)) do
			if i > 1 then
				out[#out + 1] = "%#NvCrumbSep# " .. SEP .. " "
			end
			if c.level then
				out[#out + 1] = "%" .. c.level .. "@v:lua.require'core.breadcrumbs'.click@"
			end
			for _, p in ipairs(c.parts) do
				out[#out + 1] = "%#" .. p[2] .. "#" .. p[1]:gsub("%%", "%%%%")
			end
			if c.level then
				out[#out + 1] = "%X"
			end
		end
	end
	out[#out + 1] = "%*%=" .. right
	return table.concat(out)
end

-- Same call as core/ai-activity.lua: :redrawstatus leaves winbars stale while
-- focus is inside a terminal, which is where an agent's edits arrive.
local function redraw()
	if not pcall(api.nvim__redraw, { winbar = true, flush = true }) then
		vim.cmd("redrawstatus!")
	end
end

-- ─── Symbols from the LSP ────────────────────────────────────────────────────

local function pick_client(buf)
	local clients = vim.lsp.get_clients({ bufnr = buf, method = METHOD })
	for _, name in ipairs(PREFERENCE) do
		for _, client in ipairs(clients) do
			if client.name == name then
				return client
			end
		end
	end
	return clients[1]
end

local debounce

local function request(buf)
	-- A hidden buffer is asked again by BufWinEnter, once it is shown.
	if not api.nvim_buf_is_loaded(buf) or not owns_buf(buf) or #vim.fn.win_findbuf(buf) == 0 then
		return
	end
	local st = state(buf)
	local client = pick_client(buf)
	st.seq = st.seq + 1
	if not client then
		if st.nodes then
			st.nodes = nil
			redraw()
		end
		return
	end
	local seq, tick = st.seq, api.nvim_buf_get_changedtick(buf)
	-- Set before the request: sending it flushes pending changes, and the
	-- LspNotify that causes must not schedule a second request.
	st.tick = tick
	local params = { textDocument = vim.lsp.util.make_text_document_params(buf) }
	client:request(METHOD, params, function(err, result)
		if bufs[buf] ~= st or st.seq ~= seq or not api.nvim_buf_is_valid(buf) then
			return
		end
		if err then
			st.tick = nil -- keep the last good tree; the next event asks again
			return
		end
		if api.nvim_buf_get_changedtick(buf) ~= tick then
			debounce.trigger(buf) -- these ranges describe text that is gone
			return
		end
		local flat = result and result[1] and result[1].location ~= nil
		local nodes = build(result)
		st.nodes = flat and nest(nodes) or nodes
		st.encoding = client.offset_encoding
		redraw()
	end, buf)
end

debounce = require("core.debounce").per_buffer({
	name = "breadcrumbs",
	delay = function()
		return M.DEBOUNCE_MS
	end,
	fn = request,
})

local function refresh_if_stale(buf)
	if not api.nvim_buf_is_loaded(buf) or not owns_buf(buf) then
		return
	end
	if (bufs[buf] or {}).tick ~= api.nvim_buf_get_changedtick(buf) then
		debounce.trigger(buf)
	end
end

-- ─── Winbar ownership ────────────────────────────────────────────────────────

local function update_win(win)
	local buf = api.nvim_win_get_buf(win)
	local current = vim.wo[win].winbar
	if owns_win(win) then
		local st = state(buf)
		st.path = st.path or resolve_path(buf)
		if current ~= M.EXPR then
			pcall(function() -- E36 in a window with no room for a bar
				vim.wo[win].winbar = M.EXPR
			end)
		end
	elseif current == M.EXPR then
		-- Only ever remove our own bar, never another owner's.
		vim.wo[win].winbar = ""
	end
end

-- One pass per event-loop turn. Deferred because a panel sets its buftype,
-- filetype or 'diff' only after the window events have fired.
local pending = false
local function update()
	if pending then
		return
	end
	pending = true
	vim.schedule(function()
		pending = false
		for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
			update_win(win)
		end
	end)
end

-- ─── Dropdown ────────────────────────────────────────────────────────────────

local MAX_ROWS, MAX_WIDTH = 15, 60
local ns = api.nvim_create_namespace("nvsinner_crumbs")
local ui = {} -- { win, src, buf (source), items, encoding } while open

function M.close()
	local win = ui.win
	ui = {} -- first: closing fires WinLeave, which calls this again
	if win and api.nvim_win_is_valid(win) then
		pcall(api.nvim_win_close, win, true)
	end
end

--- Jump the source window to the selected symbol. Returns it, or nil.
function M.jump()
	if not (ui.win and api.nvim_win_is_valid(ui.win)) then
		return nil
	end
	local src, buf, encoding = ui.src, ui.buf, ui.encoding
	local item = ui.items[api.nvim_win_get_cursor(ui.win)[1]]
	M.close()
	if not item or not api.nvim_win_is_valid(src) or api.nvim_win_get_buf(src) ~= buf then
		return nil
	end
	api.nvim_set_current_win(src)
	vim.cmd("normal! m'")
	local lnum = math.min(item.lnum, api.nvim_buf_line_count(buf) - 1)
	local col = vim.str_byteindex(buf_line(buf, lnum), encoding, item.col, false)
	api.nvim_win_set_cursor(src, { lnum + 1, col })
	vim.cmd("normal! zvzz")
	return item
end

--- Dropdown row under a getmousepos()-shaped position, or nil off the rows.
function M._row_at(mp)
	local win = ui.win
	if not win or mp.winid ~= win then
		return nil
	end
	-- winrow counts the top border, which core.mouse's callers do not have. The
	-- bottom border of a scrolled list would otherwise read as the next row.
	local row = mp.winrow - 1
	if row > api.nvim_win_get_height(win) then
		return nil
	end
	return require("core.mouse").clicked_line(win, vim.tbl_extend("force", mp, { winrow = row }))
end

local function select_under_pointer()
	local row = M._row_at(vim.fn.getmousepos())
	if row then
		api.nvim_win_set_cursor(ui.win, { row, 0 })
	end
	return row
end

-- Column where the crumb of `level` starts, or 0 when truncation hid it.
local function crumb_col(win, st, level)
	local badge_width = api.nvim_win_call(win, function() -- passes on one value only
		return (select(2, badge.fragment()))
	end)
	local col = 1
	for _, c in ipairs(fit(win, st, api.nvim_win_get_width(win) - badge_width - 2)) do
		if c.level == level then
			return col
		end
		col = col + c.width + SEP_WIDTH
	end
	return 0
end

local function show(src, st, level, link)
	local buf = api.nvim_create_buf(false, true)
	local rows, spans, width, selected = {}, {}, 1, 1
	for i, node in ipairs(link.siblings) do
		local icon = " " .. symbols.icon(node.kind) .. " "
		rows[i] = symbols.fit(icon .. node.name, math.min(MAX_WIDTH, vim.o.columns - 4) - 1) .. " "
		spans[i] = #icon
		width = math.max(width, api.nvim_strwidth(rows[i]))
		if node == link.node then
			selected = i
		end
	end
	api.nvim_buf_set_lines(buf, 0, -1, false, rows)
	for i, icon_end in ipairs(spans) do
		api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { end_col = icon_end, hl_group = "NvCrumbIcon" })
	end
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].modifiable = false
	vim.bo[buf].filetype = "nvsinner_crumbs"

	-- Below the bar, or above it when a low split leaves more room there. The
	-- float must never cover the clicked crumb: the release would hit a row.
	local top, left = unpack(api.nvim_win_get_position(src)) -- `top` is the bar's row
	local below = vim.o.lines - vim.o.cmdheight - top - 1 - 3 -- bar, statusline, borders
	local above = top - 2
	local height = math.min(#rows, MAX_ROWS)
	local up = below < height and above > below
	height = math.max(1, math.min(height, up and above or below))

	-- Editor-relative with explicit rows: a south anchor on a bordered float lands
	-- one row low, on top of the bar.
	local win = api.nvim_open_win(buf, true, {
		relative = "editor",
		row = up and top - height - 2 or top + 1,
		col = left + math.max(0, crumb_col(src, st, level) - 1),
		width = width,
		height = height,
		style = "minimal",
		border = "rounded",
	})
	ui = { win = win, src = src, buf = api.nvim_win_get_buf(src), items = link.siblings, encoding = st.encoding }
	vim.wo[win].winhighlight = "Normal:NvMenuNormal,FloatBorder:NvMenuBorder,CursorLine:NvMenuSel"
	vim.wo[win].cursorline = true
	vim.wo[win].wrap = false
	vim.wo[win].winbar = ""
	api.nvim_win_set_cursor(win, { selected, 0 })

	local function map(lhs, rhs)
		vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true })
	end
	map("<CR>", M.jump)
	map("q", M.close)
	map("<Esc>", M.close)
	map("<LeftRelease>", function()
		if select_under_pointer() then
			M.jump()
		end
	end)
	-- Also shadows ui-touch's global map, so no LSP hover opens over the list.
	map("<MouseMove>", select_under_pointer)
	require("core.mouse").lock_selection(buf)
	-- No backdrop here: this is a dropdown, so a click elsewhere dismisses it.
	api.nvim_create_autocmd({ "WinLeave", "VimResized" }, {
		buffer = buf,
		callback = function()
			vim.schedule(function()
				if ui.win == win then
					M.close()
				end
			end)
		end,
	})
end

--- Open the dropdown of a crumb: 0 = the file (top-level symbols), n = the nth
--- symbol, nil = the innermost symbol around the cursor. `win` defaults to the
--- current window.
function M.open(level, win)
	win = win or api.nvim_get_current_win()
	M.close()
	local st = bufs[api.nvim_win_get_buf(win)]
	if not owns_win(win) or not (st and st.path and st.nodes and #st.nodes > 0) then
		vim.notify("Breadcrumbs: no document symbols in this window", vim.log.levels.WARN)
		return
	end
	local links = chain(win, st)
	level = math.max(0, math.min(level or #links, #links))
	show(win, st, level, links[math.max(level, 1)] or { siblings = st.nodes })
end

--- `%@…@` click handler: (minwid = level, clicks, button, modifiers).
function M.click(level, clicks, button)
	-- The second press of a double-click would close and reopen the list.
	if button ~= "l" or clicks ~= 1 then
		return
	end
	local win = vim.fn.getmousepos().winid
	if not api.nvim_win_is_valid(win) then
		return
	end
	vim.cmd("stopinsert")
	M.open(level, win)
end

api.nvim_create_user_command("NvSinnerCrumbs", function(args)
	local level = tonumber(args.args)
	if args.args ~= "" and not level then
		vim.notify("NvSinnerCrumbs: the level must be a number", vim.log.levels.WARN)
		return
	end
	M.open(level and math.floor(level))
end, {
	nargs = "?",
	desc = "Breadcrumb dropdown — sibling symbols of the current one (0 = top level)",
})

-- ─── Wiring ──────────────────────────────────────────────────────────────────

apply_hl()
local grp = api.nvim_create_augroup("NvBreadcrumbs", { clear = true })
local function on(event, opts)
	opts.group = grp
	api.nvim_create_autocmd(event, opts)
end

on("ColorScheme", { callback = apply_hl })
on({ "BufWinEnter", "BufEnter", "WinEnter", "WinNew", "FileType", "TermOpen" }, { callback = update })
on("OptionSet", { pattern = { "diff", "buftype" }, callback = update })
on("BufFilePost", {
	callback = function(ev)
		if bufs[ev.buf] then
			bufs[ev.buf].path = nil
		end
		update()
	end,
})
on("DirChanged", {
	callback = function()
		for _, st in pairs(bufs) do
			st.path = nil
		end
		update()
	end,
})
on("BufWipeout", {
	callback = function(ev)
		bufs[ev.buf] = nil
	end,
})

on({ "BufWinEnter", "BufEnter" }, {
	callback = function(ev)
		refresh_if_stale(ev.buf)
	end,
})
on({ "LspAttach", "LspDetach" }, {
	callback = function(ev)
		debounce.trigger(ev.buf)
	end,
})
-- Fires for every synced change of every buffer, so it also covers a disk
-- reload in a window without focus, which TextChanged misses.
on("LspNotify", {
	callback = function(ev)
		local method = ev.data.method
		if method ~= "textDocument/didChange" and method ~= "textDocument/didOpen" then
			return
		end
		-- Not ev.buf: 0.12 leaves it at the CURRENT buffer, which is the terminal
		-- while an agent edits a file. bufexists() first, as bufadd() would create
		-- a buffer that was wiped before this ran.
		local name = vim.uri_to_fname(ev.data.params.textDocument.uri)
		if vim.fn.bufexists(name) == 1 then
			refresh_if_stale(vim.fn.bufadd(name))
		end
	end,
})

update()

return M
