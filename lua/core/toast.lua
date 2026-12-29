-- ─── Toasts — the native owner of vim.notify ────────────────────────────────
-- Stacked, non-focusable, top-right floats. Replaces nvim-notify and keeps its
-- "compact" look: `<icon> | <title>: <message>`, extra lines kept as they are.
--
--   vim.notify(msg, level, opts)
--     opts.title    short origin shown before the message
--     opts.id       a toast with this id is updated in place instead of stacked
--     opts.percent  0..100: draws a thin bar. The toast then stays until an
--                   update WITHOUT percent finishes it (or STALE_MS passes)
--     opts.running  same "stays until finished", with no known percent
--     opts.timeout  ms; false = stay until replaced or dismissed. See LINGER_MS
--     opts.icon, opts.keep, opts.on_open, opts.on_close, opts.replace:
--     as in nvim-notify. opts.render is ignored.
--
-- Neovim's own `Progress` event (nvim_echo kind = "progress") feeds the same
-- toasts, one per message id. `:NvSinnerToasts` lists the session's messages.
--
-- Four rules worth knowing before editing:
--   * Only dismiss(), an update or its own timer ends a toast. A window closed any
--     other way (:only, :tabclose, :fclose) comes back, with its full time.
--   * A toast never moves while it is on screen, except when it has to (a
--     resize, or a neighbour that grew). A new toast takes the first free slot
--     from the top, so the newest is below the others unless a slot freed up.
--   * With no UI attached nothing is drawn: the message goes to the builtin
--     vim.notify, so headless runs still print it.
--   * Nothing here animates. Toasts appear and disappear.
--
-- The module is callable (`toast(msg, level, opts)`) and has notify / dismiss /
-- history because lua/plugins/ui/noice.lua serves it as `require("notify")`.

local M = {}

local L = vim.log.levels
local ns = vim.api.nvim_create_namespace("nvsinner_toast")

-- ─── Tunables ────────────────────────────────────────────────────────────────

-- nvim-notify's `timeout = 250` was never the time on screen: its fade ran on
-- top. Measured with the old settings, a toast lived 2.6 s and was at least half
-- opaque for 2.1 s. LINGER_MS is that difference, so every caller that passes
-- `timeout = 250` keeps the reading time it always had.
M.LINGER_MS = 1800
-- WARN: the longest warnings here are ~15 words, about 4 s at reading speed.
-- ERROR: twice that, because an error is often several lines and is the one
-- message the user must not miss. All of them stay in :NvSinnerToasts.
M.DURATION = { [L.INFO] = 250 + M.LINGER_MS, [L.WARN] = 4000, [L.ERROR] = 8000 }
M.STALE_MS = 120000 -- an unfinished progress toast with no update for this long is abandoned
M.RETRY_MS = 250 -- re-check cadence for keep(), textlock and the command-line window
M.MAX_WIDTH = 80
M.MAX_LINES = 12
M.PROGRESS_WIDTH = 36 -- minimum, so the bar has a useful length
M.HISTORY_MAX = 200
M.QUEUE_MAX = 20 -- toasts waiting for a slot; the oldest is dropped beyond this
M.ZINDEX = 60 -- above the NvSinner modals (50), below noice's cmdline (200)

local MIN_WIDTH = 8 -- narrower than this is unreadable: record only
local MAX_BYTES = 20000 -- per history entry
local MAX_TRIES = 20

local NAMES = { [L.TRACE] = "TRACE", [L.DEBUG] = "DEBUG", [L.INFO] = "INFO", [L.WARN] = "WARN", [L.ERROR] = "ERROR" }
local ICONS = {
	[L.TRACE] = "✎",
	[L.DEBUG] = "",
	[L.INFO] = "",
	[L.WARN] = "",
	[L.ERROR] = "",
}
local ICON_DONE = ""

-- ─── State ───────────────────────────────────────────────────────────────────

-- Every live toast in creation order: on screen (valid `win`) or `waiting`.
M._toasts = {}
local records = {} -- history, oldest first
local next_id = 0
local builtin = vim.notify

-- Test seam: a headless spec has no UI, so it overrides this to get real floats.
M._has_ui = function()
	return #vim.api.nvim_list_uis() > 0
end
-- Test seam: false until startup is over; toasts sent before that wait.
M._entered = function()
	return vim.v.vim_did_enter == 1
end

local function on_screen(t)
	return t.win ~= nil and vim.api.nvim_win_is_valid(t.win)
end

function M._visible()
	return vim.tbl_filter(on_screen, M._toasts)
end

local function find(id)
	for _, t in ipairs(M._toasts) do
		if t.id == id then
			return t
		end
	end
end

-- ─── Colours ─────────────────────────────────────────────────────────────────

local function apply_hl()
	local carbon = require("core.carbon")
	local c = carbon.colors()
	local bg = carbon.transparent() and c.none or c.blend
	local fg = {
		ERROR = c.base10,
		WARN = c.base14,
		INFO = carbon.slot_color("notif") or c.base05, -- the slot recolours INFO only
		DEBUG = c.base13,
		TRACE = c.base13,
	}
	for name, color in pairs(fg) do
		vim.api.nvim_set_hl(0, "NvToast" .. name, { fg = color, bg = bg })
	end
	vim.api.nvim_set_hl(0, "NvToastBody", { fg = c.base04, bg = bg })
	vim.api.nvim_set_hl(0, "NvToastTrack", { fg = c.base02, bg = bg })
end

-- ─── Text ────────────────────────────────────────────────────────────────────

local function to_level(level)
	if type(level) == "string" then
		level = L[level:upper()]
	end
	return NAMES[level] and level or L.INFO
end

-- Plain text with "\n" as the only control character that matters. NUL has to
-- go: vim.fn turns a Lua string that contains one into a Blob.
local function to_text(msg)
	if type(msg) == "table" then
		msg = table.concat(vim.tbl_map(tostring, msg), "\n")
	end
	msg = msg == nil and "" or tostring(msg)
	if #msg > MAX_BYTES then
		msg = msg:sub(1, MAX_BYTES + vim.str_utf_start(msg, MAX_BYTES + 1)) .. "…"
	end
	return (msg:gsub("%z", "^@"):gsub("\r", ""):gsub("\t", "    "))
end

local function one_line(s)
	return (to_text(s):gsub("\n", " "))
end

local width_of = vim.fn.strdisplaywidth

-- Wrap one line to `width` cells, at a space when there is one. Stops after
-- `limit` + 1 rows: the caller never shows more.
local function wrap(line, width, limit)
	if width_of(line) <= width then
		return { line }
	end
	local rows, row, cells, space = {}, {}, 0, nil
	for _, ch in ipairs(vim.fn.split(vim.fn.strcharpart(line, 0, width * (limit + 1)), "\\zs")) do
		local w = width_of(ch)
		if cells + w > width and #row > 0 then
			local rest = {}
			if ch ~= " " and space and space > 1 then
				rest = vim.list_slice(row, space + 1)
				row = vim.list_slice(row, 1, space - 1)
			end
			rows[#rows + 1] = table.concat(row)
			if #rows > limit then
				return rows
			end
			row, cells, space = rest, width_of(table.concat(rest)), nil
		end
		if not (ch == " " and #row == 0 and #rows > 0) then
			row[#row + 1] = ch
			cells = cells + w
			if ch == " " then
				space = #row
			end
		end
	end
	rows[#rows + 1] = table.concat(row)
	return rows
end

local function prefix_of(t)
	return t.icon .. " | " .. (t.title ~= "" and (t.title .. ": ") or "")
end

-- What a toast says, in full; also the history's text.
local function text_of(t)
	return prefix_of(t) .. t.message .. (t.count > 1 and (" ×" .. t.count) or "")
end

-- The rows toasts may use: below the tabline and winbar, above the statusline.
local function area()
	local top = (vim.o.showtabline == 2 or (vim.o.showtabline == 1 and #vim.api.nvim_list_tabpages() > 1)) and 1 or 0
	if vim.wo.winbar ~= "" then
		top = top + 1
	end
	return top, vim.o.lines - vim.o.cmdheight - (vim.o.laststatus > 0 and 1 or 0)
end

-- Lay the message out for the current screen into t.lines / t.width. False when
-- the screen cannot hold even one line.
local function build(t)
	local top, bottom = area()
	local max_lines = math.min(M.MAX_LINES, bottom - top - 2)
	local max_width = math.min(M.MAX_WIDTH, vim.o.columns - 2, math.max(40, math.floor(vim.o.columns * 0.6)))
	if max_lines < 1 or max_width < MIN_WIDTH then
		return false
	end
	local bar = t.percent and max_lines > 1
	local room = bar and max_lines - 1 or max_lines
	local inner = max_width - 2 -- one blank column on each side

	local source, rows = vim.split(text_of(t), "\n"), {}
	for i, line in ipairs(source) do
		vim.list_extend(rows, wrap(line, inner, room))
		if #rows > room or (#rows == room and i < #source) then
			rows = vim.list_slice(rows, 1, room)
			if room > 1 then
				rows[room] = vim.fn.strcharpart("… more in :NvSinnerToasts", 0, inner)
			else
				-- Half the cells in characters: safe even if all are double-width.
				rows[1] = vim.fn.strcharpart(rows[1], 0, math.floor(inner / 2) - 1) .. "…"
			end
			break
		end
	end

	local width = 0
	for _, row in ipairs(rows) do
		width = math.max(width, width_of(row))
	end
	if t.running then
		-- A changing message must not make the box breathe.
		width = math.max(width, M.PROGRESS_WIDTH - 2, (t.width or 0) - 2)
	end
	width = math.min(width, inner)
	t.width = width + 2
	t.lines = vim.tbl_map(function(row)
		return " " .. row
	end, rows)

	t.fill = nil
	if bar then
		local cells = math.max(1, width - 5) -- " 100%"
		local done = math.floor(cells * t.percent / 100 + 0.5)
		t.fill = { done = done, cells = cells }
		t.lines[#t.lines + 1] = (" %s%s %3d%%"):format(("━"):rep(done), ("─"):rep(cells - done), t.percent)
	end
	return true
end

local function paint(t)
	local buf, group = t.buf, "NvToast" .. NAMES[t.level]
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, t.lines)
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, {
		end_col = math.min(#t.lines[1], 1 + #prefix_of(t)),
		hl_group = group,
	})
	if t.fill then
		local row, split = #t.lines - 1, 1 + t.fill.done * #"━"
		vim.api.nvim_buf_set_extmark(buf, ns, row, 0, { end_col = split, hl_group = group })
		vim.api.nvim_buf_set_extmark(buf, ns, row, split, {
			end_col = split + (t.fill.cells - t.fill.done) * #"─",
			hl_group = "NvToastTrack",
		})
	end
	if on_screen(t) then
		vim.api.nvim_set_option_value(
			"winhighlight",
			("Normal:NvToastBody,NormalNC:NvToastBody,FloatBorder:%s"):format(group),
			{ win = t.win, scope = "local" }
		)
	end
end

-- ─── Placement ───────────────────────────────────────────────────────────────

local function box(t)
	return #t.lines + 2 -- the border
end

-- Rows taken by the other toasts, top to bottom.
local function taken_by_others(t)
	local out = {}
	for _, o in ipairs(M._toasts) do
		if o ~= t and o.row and on_screen(o) then
			out[#out + 1] = { from = o.row, to = o.row + box(o) }
		end
	end
	table.sort(out, function(a, b)
		return a.from < b.from
	end)
	return out
end

-- First free row for `t`, or nil when the stack is full.
local function free_row(t)
	local row, bottom = area()
	for _, s in ipairs(taken_by_others(t)) do
		if row + box(t) <= s.from then
			break
		end
		row = math.max(row, s.to)
	end
	return row + box(t) <= bottom and row or nil
end

local function still_fits(t)
	local top, bottom = area()
	if t.row < top or t.row + box(t) > bottom then
		return false
	end
	for _, s in ipairs(taken_by_others(t)) do
		if t.row < s.to and s.from < t.row + box(t) then
			return false
		end
	end
	return true
end

local function win_config(t)
	return {
		relative = "editor",
		anchor = "NE",
		row = t.row,
		col = vim.o.columns,
		width = t.width,
		height = #t.lines,
		style = "minimal",
		border = "rounded",
		focusable = false,
		zindex = M.ZINDEX,
	}
end

-- ─── Lifecycle ───────────────────────────────────────────────────────────────

local close, drain

local function call(fn, ...)
	if type(fn) == "function" then
		local ok, res = pcall(fn, ...)
		return ok and res
	end
end

-- False when Neovim refuses to close it now (textlock, command-line window).
local function drop_window(t)
	if on_screen(t) then
		pcall(vim.api.nvim_win_close, t.win, true)
		if on_screen(t) then
			return false
		end
	end
	local buf = t.buf
	if buf and vim.api.nvim_buf_is_valid(buf) and not pcall(vim.api.nvim_buf_delete, buf, { force = true }) then
		vim.schedule(function() -- textlock refuses it now
			pcall(vim.api.nvim_buf_delete, buf, { force = true })
		end)
	end
	t.win, t.buf, t.row = nil, nil, nil
	return true
end

-- Forget whatever `after` scheduled, also when the timer already fired and its
-- scheduled half has not run yet.
local function cancel(t)
	t.gen = (t.gen or 0) + 1
	if t.timer then
		t.timer:stop()
	end
end

local function after(t, ms, fn)
	cancel(t)
	local gen = t.gen
	t.timer = t.timer or vim.uv.new_timer()
	t.timer:start(
		ms,
		0,
		vim.schedule_wrap(function()
			if t.gen == gen then
				fn()
			end
		end)
	)
end

close = function(t)
	if not drop_window(t) then
		return after(t, M.RETRY_MS, function()
			close(t)
		end)
	end
	for i, o in ipairs(M._toasts) do
		if o == t then
			table.remove(M._toasts, i)
			cancel(t)
			if t.timer then
				t.timer:close()
			end
			call(t.on_close)
			break
		end
	end
	drain()
end

local function arm(t)
	if t.timeout == false then
		return cancel(t)
	end
	local ms = M.DURATION[t.level]
	if t.running then
		ms = M.STALE_MS
	elseif type(t.timeout) == "number" then
		ms = math.max(0, t.timeout) + M.LINGER_MS
	end
	local function expire()
		if call(t.keep) then
			return after(t, M.RETRY_MS, expire)
		end
		close(t)
	end
	after(t, ms, expire)
end

-- Draw `t`, reusing its window. Returns true, or false + why:
-- "full" (no slot yet) | "small" (this screen can never show it).
local function draw(t)
	if not build(t) then
		return false, "small"
	end
	if on_screen(t) then
		if not still_fits(t) then
			return false, "full"
		end
		paint(t)
		vim.api.nvim_win_set_config(t.win, win_config(t))
		return true
	end
	drop_window(t)
	local row = free_row(t)
	if not row then
		return false, "full"
	end
	t.buf = vim.api.nvim_create_buf(false, true)
	vim.bo[t.buf].bufhidden = "wipe"
	vim.api.nvim_buf_set_lines(t.buf, 0, -1, false, t.lines) -- under textlock this throws before a window exists
	t.row = row
	t.win = vim.api.nvim_open_win(t.buf, false, vim.tbl_extend("error", win_config(t), { noautocmd = true }))
	for opt, value in pairs({ wrap = false, winblend = 0, foldenable = false }) do
		vim.api.nvim_set_option_value(opt, value, { win = t.win, scope = "local" })
	end
	paint(t)
	call(t.on_open, t.win)
	return true
end

-- Put every toast on screen back in a valid place, in order. One that no longer
-- fits goes back to waiting.
local function relayout()
	local shown = M._visible()
	for _, t in ipairs(shown) do
		t.row = nil
	end
	for _, t in ipairs(shown) do
		t.row = build(t) and free_row(t) or nil
		if t.row then
			pcall(paint, t)
			pcall(vim.api.nvim_win_set_config, t.win, win_config(t))
		elseif drop_window(t) then
			t.waiting = true
		end
	end
end

local function show(t)
	if not M._entered() then
		t.waiting = true
		return
	end
	local ok, drawn, why = pcall(draw, t)
	if not ok then
		-- Textlock (an <expr> mapping, for example): try again shortly. The message
		-- is in the history either way, so giving up loses nothing.
		drop_window(t)
		t.waiting = true
		t.tries = (t.tries or 0) + 1
		if t.tries > MAX_TRIES then
			return close(t)
		end
		return after(t, t.tries == 1 and 0 or M.RETRY_MS, function()
			show(t)
			drain()
		end)
	end
	if why == "small" then
		return close(t)
	end
	if why == "full" and on_screen(t) then
		relayout() -- it grew into its neighbour
		drawn = on_screen(t)
	end
	t.waiting = not drawn
	if drawn then
		t.tries = 0
		arm(t)
	end
end

-- Give free slots to the waiting toasts, oldest first.
local draining = false
drain = function()
	if draining or not M._entered() then
		return
	end
	draining = true
	for _, t in ipairs(vim.list_slice(M._toasts)) do
		if t.waiting and find(t.id) == t then
			show(t)
			if t.waiting then
				break
			end
		end
	end
	draining = false
end

-- ─── History ─────────────────────────────────────────────────────────────────

local function record(t)
	if not t.record then
		t.record = { time = os.time() }
		records[#records + 1] = t.record
		while #records > M.HISTORY_MAX do
			table.remove(records, 1)
		end
	end
	local r = t.record
	r.level, r.title, r.message, r.icon, r.count = t.level, t.title, t.message, t.icon, t.count
end

-- The session's messages, newest first.
function M.history()
	local out = {}
	for i = #records, 1, -1 do
		out[#out + 1] = records[i]
	end
	return out
end

function M.clear_history()
	records = {}
end

local history_win

function M.open_history()
	if history_win and vim.api.nvim_win_is_valid(history_win) then
		vim.api.nvim_set_current_win(history_win)
		return
	end
	local lines, marks, width = {}, {}, 40
	for _, r in ipairs(M.history()) do
		local head = os.date("%H:%M:%S", r.time) .. "  "
		marks[#marks + 1] = { row = #lines, from = #head + 1, to = #head + 1 + #prefix_of(r), level = r.level }
		for i, line in ipairs(vim.split(text_of(r), "\n")) do
			lines[#lines + 1] = " " .. (i == 1 and head or (" "):rep(#head)) .. line
			width = math.max(width, width_of(lines[#lines]) + 1)
		end
	end
	if #lines == 0 then
		lines = { " No messages in this session yet" }
	end

	width = math.max(1, math.min(width, 110, vim.o.columns - 4))
	local height = math.max(1, math.min(#lines, math.floor(vim.o.lines * 0.7), vim.o.lines - 4))
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = "wipe"
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	for _, m in ipairs(marks) do
		vim.api.nvim_buf_set_extmark(buf, ns, m.row, 0, { end_col = m.from, hl_group = "Comment" })
		vim.api.nvim_buf_set_extmark(buf, ns, m.row, m.from, {
			end_col = m.to,
			hl_group = "NvToast" .. NAMES[m.level],
		})
	end
	vim.bo[buf].modifiable = false

	history_win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
		col = math.max(0, math.floor((vim.o.columns - width) / 2)),
		width = width,
		height = height,
		style = "minimal",
		border = "rounded",
		title = " Toasts ",
		title_pos = "center",
	})
	vim.wo[history_win].wrap = true
	vim.wo[history_win].breakindent = true
	require("core.backdrop").attach(history_win)
	for _, key in ipairs({ "q", "<Esc>" }) do
		vim.keymap.set("n", key, "<cmd>close<cr>", { buffer = buf, nowait = true, desc = "Close the toast history" })
	end
end

-- ─── API ─────────────────────────────────────────────────────────────────────

local function clean_percent(p)
	p = tonumber(p)
	if not p or p ~= p then
		return nil
	end
	return math.floor(math.max(0, math.min(100, p)))
end

-- Fill a new or existing toast. An update may leave out what it does not change.
local function fill(t, msg, level, opts)
	local title = opts.title
	if type(title) == "table" then
		title = title[1]
	end
	if msg ~= nil or not t.message then
		t.message = to_text(msg)
	end
	if level ~= nil or not t.level then
		t.level = to_level(level)
	end
	if title ~= nil or not t.title then
		t.title = one_line(title)
	end
	t.icon = opts.icon and one_line(opts.icon) or ICONS[t.level]
	t.percent = clean_percent(opts.percent)
	t.running = t.percent ~= nil or opts.running == true
	t.timeout, t.keep, t.on_open, t.on_close = opts.timeout, opts.keep, opts.on_open, opts.on_close
	t.count = 1
end

-- An identical toast that is still up: it gets a counter instead of a copy.
local function find_same(t)
	for _, o in ipairs(M._toasts) do
		if not o.running and o.level == t.level and o.title == t.title and o.message == t.message then
			return o
		end
	end
end

-- Returns the id of the toast that ended up carrying the message.
local function push(msg, level, opts, id, anonymous)
	local old = find(id)
	local t = old or { id = id }
	if not t.running then
		t.record = nil -- a new message in an old toast; only progress updates share an entry
	end
	fill(t, msg, level, opts)

	if not M._has_ui() then
		record(t)
		pcall(builtin, t.message, t.level, opts)
		return id
	end
	if t.level < L.INFO then -- recorded, not shown (nvim-notify's default too)
		record(t)
		if old then
			close(old)
		end
		return id
	end

	local same = anonymous and not t.running and find_same(t)
	if same then
		same.count = same.count + 1
		same.on_open, same.on_close = t.on_open, t.on_close
		record(same)
		show(same)
		return same.id
	end

	record(t)
	if not old then
		local waiting = vim.tbl_filter(function(o)
			return o.waiting
		end, M._toasts)
		M._toasts[#M._toasts + 1] = t
		if #waiting > 0 then -- first come, first shown
			t.waiting = true
			if #waiting >= M.QUEUE_MAX then
				close(waiting[1])
			end
			return id
		end
	end
	show(t)
	if t.running and on_screen(t) then
		-- Work that blocks the main loop still gets its progress drawn.
		pcall(vim.api.nvim__redraw, { win = t.win, flush = true })
	end
	return id
end

---@param msg any
---@param level? integer|string
---@param opts? table see the header
---@return { id: any } record pass it back as opts.replace, or its id as opts.id
function M.notify(msg, level, opts)
	opts = type(opts) == "table" and opts or {}
	local id = opts.id
	if id == nil and opts.replace then
		id = type(opts.replace) == "table" and opts.replace.id or opts.replace
	end
	local anonymous = id == nil
	if anonymous then
		next_id = next_id + 1
		id = "toast:" .. next_id -- a string: never equal to a caller's own number
	end
	if vim.in_fast_event() then
		vim.schedule(function()
			push(msg, level, opts, id, anonymous)
		end)
		return { id = id }
	end
	return { id = push(msg, level, opts, id, anonymous) }
end

-- Close one toast (`{ id = … }`) or all of them, waiting ones included.
function M.dismiss(opts)
	if opts and opts.id ~= nil then
		local t = find(opts.id)
		if t then
			close(t)
		end
		return
	end
	draining = true -- a closing toast must not hand its slot to the next one
	for _, t in ipairs(vim.list_slice(M._toasts)) do
		close(t)
	end
	draining = false
end

-- ─── Neovim's Progress event ─────────────────────────────────────────────────

local FINAL_LEVEL = { success = L.INFO, failed = L.ERROR, cancel = L.WARN }

local function on_progress(data)
	local id = "progress:" .. tostring(data.id)
	local text = type(data.text) == "table" and table.concat(data.text) or data.text
	local running = data.status == "running"
	-- 0.12 reports a missing percent as 0 (0.13 leaves it out), so 0 is "unknown".
	local percent = running and data.percent ~= 0 and data.percent or nil
	-- Through the live vim.notify, so the "quiet" setting mutes it; straight to
	-- the toast when it is already up, or muting halfway would strand it.
	local send = find(id) and M.notify or vim.notify
	send(text ~= "" and text or nil, FINAL_LEVEL[data.status] or L.INFO, {
		id = id,
		title = data.title,
		percent = percent,
		running = running,
		icon = data.status == "success" and ICON_DONE or nil,
	})
end

-- ─── Setup ───────────────────────────────────────────────────────────────────

function M.setup()
	apply_hl()
	vim.notify = M.notify

	local group = vim.api.nvim_create_augroup("nv_toast", { clear = true })
	local function on(event, callback)
		vim.api.nvim_create_autocmd(event, {
			group = group,
			callback = function(ev)
				callback(ev) -- drop the return value: a truthy one deletes the autocmd
			end,
		})
	end
	on("ColorScheme", apply_hl)
	on("VimEnter", vim.schedule_wrap(drain))
	on("VimResized", function()
		relayout()
		drain()
	end)
	-- A float belongs to one tabpage, and :tabclose or :only take it along: reopen
	-- what is still up in the tab the user is in. Scheduled, so a toast that
	-- closed itself has already forgotten its window.
	local reopen = vim.schedule_wrap(function()
		local tab = vim.api.nvim_get_current_tabpage()
		for _, t in ipairs(M._toasts) do
			local lost = t.win and (not on_screen(t) or vim.api.nvim_win_get_tabpage(t.win) ~= tab)
			if lost and drop_window(t) then
				t.waiting = true
			end
		end
		drain()
	end)
	on("TabEnter", reopen)
	on("WinClosed", reopen)
	on("Progress", function(ev)
		if not M._has_ui() then
			return -- nvim_echo already printed it
		end
		-- 0.13 fires this in the middle of a slow file read, where a handler must
		-- not touch buffers (:help Progress).
		if tostring(ev.data.id):find("^nvim%.bufread") then
			vim.schedule(function()
				on_progress(ev.data)
			end)
		else
			on_progress(ev.data)
		end
	end)
	on("VimLeavePre", function()
		M.dismiss()
	end)

	vim.api.nvim_create_user_command("NvSinnerToasts", M.open_history, { desc = "List this session's notifications" })
end

setmetatable(M, {
	__call = function(_, ...)
		return M.notify(...)
	end,
})

M.setup()

return M
