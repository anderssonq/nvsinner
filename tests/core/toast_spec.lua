-- core/toast.lua: the native vim.notify owner. Real floats, real timers.
-- Headless has no UI and the module opens no float then, so these specs say
-- "a UI is attached" through toast._has_ui. Plenary also runs specs from `-c`,
-- before VimEnter, hence the second seam, toast._entered.

describe("core.toast", function()
	local builtin_calls = {}
	local builtin = vim.notify
	vim.notify = function(...)
		builtin_calls[#builtin_calls + 1] = { ... }
	end
	local toast = require("core.toast") -- captures the stub above as the no-UI fallback
	local real_has_ui, real_entered = toast._has_ui, toast._entered
	local function yes()
		return true
	end
	local L = vim.log.levels
	local saved = {}

	local function floats()
		local out = {}
		for _, t in ipairs(toast._visible()) do
			local cfg = vim.api.nvim_win_get_config(t.win)
			out[#out + 1] = {
				win = t.win,
				cfg = cfg,
				lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(t.win), 0, -1, false),
			}
		end
		return out
	end

	local function float_count()
		local n = 0
		for _, w in ipairs(vim.api.nvim_list_wins()) do
			if vim.api.nvim_win_get_config(w).relative ~= "" then
				n = n + 1
			end
		end
		return n
	end

	local function text(i)
		return table.concat(floats()[i].lines, "\n")
	end

	before_each(function()
		for _, k in ipairs({ "LINGER_MS", "STALE_MS", "HISTORY_MAX", "QUEUE_MAX" }) do
			saved[k] = toast[k]
		end
		saved.columns, saved.lines = vim.o.columns, vim.o.lines
		vim.o.columns, vim.o.lines = 120, 40
		toast._has_ui, toast._entered = yes, yes
		toast.dismiss()
		toast.clear_history()
		builtin_calls = {}
	end)

	after_each(function()
		toast.dismiss()
		for _, k in ipairs({ "LINGER_MS", "STALE_MS", "HISTORY_MAX", "QUEUE_MAX" }) do
			toast[k] = saved[k]
		end
		vim.o.columns, vim.o.lines = saved.columns, saved.lines
		toast._has_ui, toast._entered = real_has_ui, real_entered
		vim.g.nvsinner_notif = nil
	end)

	it("owns vim.notify", function()
		assert.are.equal(toast.notify, vim.notify)
		assert.are_not.equal(builtin, vim.notify)
	end)

	describe("look and placement", function()
		it("draws one compact line in a non-focusable top-right float", function()
			local cur = vim.api.nvim_get_current_win()
			vim.notify("saved", L.INFO, { title = "File" })
			local f = floats()
			assert.are.equal(1, #f)
			assert.are.equal(1, #f[1].lines)
			assert.matches("| File: saved", f[1].lines[1], 1, true)
			assert.is_false(f[1].cfg.focusable)
			assert.are.equal("NE", f[1].cfg.anchor)
			assert.are.equal(vim.o.columns, f[1].cfg.col)
			assert.are.equal(cur, vim.api.nvim_get_current_win())
		end)

		it("stacks the newest below, and gives a freed top slot to the next toast", function()
			vim.notify("one", L.INFO, { id = "a" })
			vim.notify("two", L.INFO, { id = "b" })
			local f = floats()
			assert.is_true(f[2].cfg.row >= f[1].cfg.row + f[1].cfg.height + 2, "no overlap")
			local top, second = f[1].cfg.row, f[2].cfg.row
			toast.dismiss({ id = "a" })
			assert.are.equal(second, floats()[1].cfg.row, "a toast being read must not move")
			vim.notify("three", L.INFO)
			assert.are.equal(top, floats()[2].cfg.row)
		end)

		it("keeps the lines of a multi-line message and wraps a long one", function()
			vim.notify("l1\nl2\nl3")
			assert.are.equal(3, #floats()[1].lines)
			vim.notify(("palabra "):rep(40))
			local f = floats()[2]
			assert.is_true(#f.lines > 1)
			for _, l in ipairs(f.lines) do
				assert.is_true(vim.fn.strdisplaywidth(l) <= f.cfg.width)
			end
			assert.is_true(f.cfg.width <= toast.MAX_WIDTH)
		end)

		it("hard-wraps wide characters without exceeding the width", function()
			vim.notify(("漢"):rep(100))
			local f = floats()[1]
			for _, l in ipairs(f.lines) do
				assert.is_true(vim.fn.strdisplaywidth(l) <= f.cfg.width)
			end
		end)

		it("cuts a very long message and says how to read the rest", function()
			local big = {}
			for i = 1, 200 do
				big[i] = "row " .. i
			end
			vim.notify(table.concat(big, "\n"))
			assert.are.equal(toast.MAX_LINES, #floats()[1].lines)
			assert.matches("NvSinnerToasts", text(1))
			assert.matches("row 200", toast.history()[1].message)
		end)

		it("gives each level its own icon and border group", function()
			vim.notify("i", L.INFO)
			vim.notify("w", L.WARN)
			vim.notify("e", L.ERROR)
			local icons, groups = {}, {}
			for _, f in ipairs(floats()) do
				icons[f.lines[1]:match("^ (%S+)")] = true
				groups[vim.wo[f.win].winhighlight] = true
			end
			assert.are.equal(3, vim.tbl_count(icons))
			assert.are.equal(3, vim.tbl_count(groups))
		end)

		it("does not show DEBUG/TRACE but records them", function()
			vim.notify("dbg", L.DEBUG)
			assert.are.equal(0, #floats())
			assert.are.equal("dbg", toast.history()[1].message)
		end)

		it("merges an identical visible toast into a counter", function()
			vim.notify("same", L.WARN)
			vim.notify("same", L.WARN)
			assert.are.equal(1, #floats())
			assert.matches("×2", text(1))
		end)

		it("accepts nil, tables, NULs, tabs and string levels", function()
			vim.notify(nil)
			vim.notify({ "x", "y" }, "error")
			vim.notify("a\0b\tc\r\nd", "WARN")
			vim.notify(42)
			assert.are.equal(4, #floats())
		end)
	end)

	describe("colours", function()
		local function hl(name)
			return vim.api.nvim_get_hl(0, { name = name, link = false })
		end
		local function int(hex)
			return tonumber(hex:sub(2), 16)
		end

		it("uses carbon roles, the notif slot, and re-applies on ColorScheme", function()
			local carbon = require("core.carbon")
			local c = carbon.colors()
			vim.api.nvim_exec_autocmds("ColorScheme", { pattern = "carbon" })
			assert.are.equal(int(c.base10), hl("NvToastERROR").fg)
			assert.are.equal(int(c.base14), hl("NvToastWARN").fg)
			vim.g.nvsinner_notif = "pink"
			vim.cmd("hi clear")
			vim.api.nvim_exec_autocmds("ColorScheme", { pattern = "carbon" })
			assert.are.equal(int(carbon.slot_color("notif")), hl("NvToastINFO").fg)
			assert.are.equal(int(c.base14), hl("NvToastWARN").fg, "the slot recolours INFO only")
		end)
	end)

	describe("lifetime", function()
		it("closes on its own and leaves no window, buffer or timer", function()
			toast.LINGER_MS = 30
			vim.notify("bye", L.INFO, { timeout = 10 })
			local t = toast._visible()[1]
			local win, buf, timer = t.win, vim.api.nvim_win_get_buf(t.win), t.timer
			assert.is_true(vim.wait(1000, function()
				return #toast._visible() == 0
			end, 5))
			assert.is_false(vim.api.nvim_win_is_valid(win))
			assert.is_false(vim.api.nvim_buf_is_valid(buf))
			assert.is_true(timer:is_closing())
			assert.are.equal(0, #toast._toasts)
		end)

		it("keeps warnings longer than info and errors longest", function()
			assert.is_true(toast.DURATION[L.INFO] < toast.DURATION[L.WARN])
			assert.is_true(toast.DURATION[L.WARN] < toast.DURATION[L.ERROR])
		end)

		it("waits while keep() says so, then calls on_close once", function()
			toast.LINGER_MS = 0
			local hold, closed = true, 0
			vim.notify("kept", L.INFO, {
				timeout = 5,
				keep = function()
					return hold
				end,
				on_close = function()
					closed = closed + 1
				end,
			})
			vim.wait(60)
			assert.are.equal(1, #floats())
			hold = false
			vim.wait(1500, function()
				return closed > 0
			end, 5)
			assert.are.equal(1, closed)
		end)

		it("queues what does not fit and shows it when a slot frees", function()
			vim.o.lines = 12
			for i = 1, 8 do
				vim.notify("n" .. i, L.INFO, { id = i })
			end
			local shown = #floats()
			assert.is_true(shown > 0 and shown < 8)
			toast.dismiss({ id = 1 })
			assert.are.equal(shown, #floats())
			assert.matches("n" .. (shown + 1), text(shown))
		end)

		it("bounds the queue", function()
			toast.QUEUE_MAX = 5
			for i = 1, 100 do
				vim.notify("n" .. i, L.INFO, { id = i })
			end
			assert.is_true(#toast._toasts - #floats() <= 5)
		end)

		it("survives its window being closed by someone else", function()
			vim.notify("one", L.INFO, { id = "x", percent = 10 })
			vim.api.nvim_win_close(floats()[1].win, true)
			vim.notify("two", L.INFO, { id = "x", percent = 20 })
			assert.are.equal(1, #floats())
			assert.matches("two", text(1))
		end)
	end)

	describe("in-place updates and progress", function()
		it("replaces the toast with the same id", function()
			local rec = vim.notify("a", L.INFO, { id = "job" })
			local win = floats()[1].win
			vim.notify("b", L.ERROR, { id = "job" })
			assert.are.equal(1, #floats())
			assert.are.equal(win, floats()[1].win)
			assert.matches("b", text(1))
			-- nvim-notify's spelling, which noice uses
			vim.notify("c", L.INFO, { replace = rec })
			assert.are.equal(1, #floats())
			assert.matches("c", text(1))
		end)

		it("draws a bar that follows percent, and drops it on the final update", function()
			local function filled()
				local _, n = floats()[1].lines[2]:gsub("━", "")
				return n
			end
			vim.notify("go", L.INFO, { id = "p", percent = 0 })
			assert.are.equal(0, filled())
			vim.notify("go", L.INFO, { id = "p", percent = 50 })
			local half = filled()
			assert.matches("50%", floats()[1].lines[2], 1, true)
			vim.notify("go", L.INFO, { id = "p", percent = 250 })
			assert.is_true(filled() > half)
			assert.matches("100%", floats()[1].lines[2], 1, true)
			vim.notify("done", L.INFO, { id = "p" })
			assert.are.equal(1, #floats()[1].lines)
		end)

		it("keeps an unfinished progress toast up, but not for ever", function()
			toast.LINGER_MS, toast.STALE_MS = 0, 150
			vim.notify("go", L.INFO, { id = "p", percent = 30 })
			vim.wait(60)
			assert.are.equal(1, #floats())
			assert.is_true(vim.wait(1000, function()
				return #floats() == 0
			end, 5))
		end)

		it("keeps one history entry per updated toast", function()
			for p = 0, 100, 10 do
				vim.notify("step " .. p, L.INFO, { id = "p", percent = p })
			end
			assert.are.equal(1, #toast.history())
			assert.are.equal("step 100", toast.history()[1].message)
		end)

		it("records a new message that takes over a finished toast", function()
			-- noice replaces the previous :echo toast with the next one
			local rec = vim.notify("first echo")
			vim.notify("second echo", L.INFO, { replace = rec })
			assert.are.equal(1, #floats())
			assert.are.equal(2, #toast.history())
		end)

		local function echo(txt, opts)
			return vim.api.nvim_echo(
				{ { txt } },
				false,
				vim.tbl_extend("force", { kind = "progress", source = "spec", title = "Index" }, opts)
			)
		end

		it("shows native Progress events, one toast per id, and finishes on success", function()
			local id = echo("reading", { status = "running", percent = 25 })
			assert.are.equal(1, #floats())
			assert.matches("Index: reading", text(1), 1, true)
			assert.matches("25%", text(1), 1, true)
			echo("other", { status = "running", percent = 5 })
			assert.are.equal(2, #floats())
			echo("all done", { id = id, status = "success", percent = 100 })
			assert.are.equal(2, #floats())
			assert.matches("all done", text(1))
			assert.are.equal(1, #floats()[1].lines, "a finished task has no bar")
			assert.is_false(toast._visible()[1].running)
		end)

		it("shows a failed event as an error and a cancelled one as a warning", function()
			local a = echo("x", { status = "running", percent = 25 })
			echo("boom", { id = a, status = "failed" })
			assert.are.equal(L.ERROR, toast._visible()[1].level)
			local b = echo("y", { status = "running", percent = 25 })
			echo("stop", { id = b, status = "cancel" })
			assert.are.equal(L.WARN, toast._visible()[2].level)
		end)

		it("draws no bar when the event has no percent", function()
			echo("thinking", { status = "running" })
			assert.are.equal(1, #floats()[1].lines)
			assert.is_true(toast._visible()[1].running)
		end)

		it("finishes a visible progress toast even when INFO was muted meanwhile", function()
			local id = echo("x", { status = "running", percent = 25 })
			local live = vim.notify
			vim.notify = function() end -- what settings.apply_quiet does to INFO
			echo("done", { id = id, status = "success" })
			echo("muted", { status = "running", percent = 1 })
			vim.notify = live
			assert.are.equal(1, #floats())
			assert.is_false(toast._visible()[1].running)
		end)
	end)

	describe("hostile contexts", function()
		it("can be called from a fast event", function()
			local rec
			local timer = vim.uv.new_timer()
			timer:start(1, 0, function()
				rec = vim.notify("fast", L.WARN, { title = "uv" })
				timer:close()
			end)
			assert.is_true(vim.wait(1000, function()
				return #floats() == 1
			end, 5))
			assert.is_truthy(rec and rec.id)
			assert.matches("uv: fast", text(1), 1, true)
		end)

		it("can be called under textlock", function()
			local bufs = #vim.api.nvim_list_bufs()
			_G.toast_expr = function()
				vim.notify("locked", L.WARN)
				return ""
			end
			vim.keymap.set("n", "<Plug>(toast-spec)", "v:lua.toast_expr()", { expr = true })
			vim.api.nvim_feedkeys(vim.keycode("<Plug>(toast-spec)"), "xm", false)
			assert.is_true(vim.wait(2000, function()
				return #floats() == 1
			end, 5))
			assert.are.equal("", vim.v.errmsg)
			assert.are.equal(bufs + 1, #vim.api.nvim_list_bufs(), "the refused first attempt left a buffer")
		end)

		it("without a UI opens no float and hands the message to the builtin", function()
			toast._has_ui = real_has_ui
			assert.is_false(toast._has_ui())
			local before = float_count()
			vim.notify("headless", L.ERROR, { id = "h", percent = 5 })
			assert.are.equal(before, float_count())
			assert.are.equal("headless", builtin_calls[1][1])
			assert.are.equal(L.ERROR, builtin_calls[1][2])
			assert.are.equal("headless", toast.history()[1].message)
			assert.are.equal(0, #toast._toasts)
		end)

		it("holds messages sent before VimEnter and shows them after", function()
			toast._entered = function()
				return false
			end
			vim.notify("early", L.WARN)
			assert.are.equal(0, #floats())
			toast._entered = yes
			vim.api.nvim_exec_autocmds("VimEnter", { group = "nv_toast" })
			assert.is_true(vim.wait(1000, function()
				return #floats() == 1
			end, 5))
		end)

		it("never errors on a tiny screen", function()
			for _, size in ipairs({ { 12, 3 }, { 12, 5 }, { 20, 6 }, { 30, 8 } }) do
				vim.o.columns, vim.o.lines = size[1], size[2]
				vim.notify("a rather long message for a tiny screen", L.ERROR, { title = "Title", percent = 5 })
				vim.notify("second\nthird", L.WARN)
				for _, f in ipairs(floats()) do
					assert.is_true(f.cfg.width + 2 <= vim.o.columns)
					assert.is_true(f.cfg.row + f.cfg.height + 2 <= vim.o.lines)
				end
				toast.dismiss()
			end
		end)

		it("follows VimResized", function()
			vim.notify(("palabra "):rep(12), L.WARN)
			vim.notify("x", L.WARN)
			vim.o.columns, vim.o.lines = 50, 20
			vim.api.nvim_exec_autocmds("VimResized", {})
			local f = floats()
			for _, x in ipairs(f) do
				assert.are.equal(50, x.cfg.col)
				assert.is_true(x.cfg.width + 2 <= 50)
			end
			assert.is_true(f[2].cfg.row >= f[1].cfg.row + f[1].cfg.height + 2)
		end)

		it("comes back when its window is closed with a tab or by :only", function()
			for _, cmd in ipairs({ "tabclose", "only" }) do
				vim.cmd(cmd == "only" and "split" or "tabnew")
				vim.notify("still here", L.ERROR)
				assert.are.equal(1, #floats())
				vim.cmd(cmd)
				assert.are.equal(0, #floats())
				assert.is_true(
					vim.wait(1000, function()
						return #floats() == 1
					end, 5),
					"lost on :" .. cmd
				)
				toast.dismiss()
				vim.wait(20)
				assert.are.equal(0, #floats(), "a dismissed toast must stay closed")
			end
		end)

		it("follows the user to another tab", function()
			vim.notify("here", L.ERROR)
			vim.cmd("tabnew")
			assert.is_true(vim.wait(1000, function()
				local t = toast._visible()[1]
				return t and vim.api.nvim_win_get_tabpage(t.win) == vim.api.nvim_get_current_tabpage()
			end, 5))
			assert.are.equal(1, #floats())
			vim.cmd("tabclose")
		end)
	end)

	describe("history", function()
		it("is bounded and newest first", function()
			toast.HISTORY_MAX = 5
			for i = 1, 12 do
				vim.notify("m" .. i, L.INFO, { id = i })
			end
			local h = toast.history()
			assert.are.equal(5, #h)
			assert.are.equal("m12", h[1].message)
		end)

		it("opens in a focused scratch float that q closes", function()
			vim.notify("first\nmore", L.WARN, { title = "T" })
			vim.cmd("NvSinnerToasts")
			local win = vim.api.nvim_get_current_win()
			assert.are.equal("editor", vim.api.nvim_win_get_config(win).relative)
			assert.are.equal("nofile", vim.bo.buftype)
			assert.is_false(vim.bo.modifiable)
			local body = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
			assert.matches("T: first", body, 1, true)
			assert.matches("more", body, 1, true)
			vim.cmd("NvSinnerToasts") -- a second call reuses the window
			assert.are.equal(win, vim.api.nvim_get_current_win())
			vim.api.nvim_feedkeys("q", "xm", false)
			assert.is_false(vim.api.nvim_win_is_valid(win))
		end)

		it("opens with nothing recorded", function()
			vim.cmd("NvSinnerToasts")
			assert.matches("No messages", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
			vim.cmd("close")
		end)
	end)

	it("serves the nvim-notify calls noice makes", function()
		local opened
		local rec = toast("via call", "warn", {
			title = "Messages",
			on_open = function(win)
				opened = win
			end,
			render = function()
				error("custom renders are ignored")
			end,
		})
		assert.are.equal(floats()[1].win, opened)
		toast.notify("again", "info", { replace = rec })
		assert.are.equal(1, #floats())
		toast.dismiss({ pending = true, silent = true })
		assert.are.equal(0, #floats())
	end)
end)
