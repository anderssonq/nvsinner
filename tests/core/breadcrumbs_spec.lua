-- Tests for the native breadcrumb winbar (lua/core/breadcrumbs.lua), the
-- in-repo replacement for barbecue.nvim + nvim-navic. Symbols come from REAL
-- LSP clients talking to an in-process server (vim.lsp.start with a `cmd`
-- function), and the bar is read back through nvim_eval_statusline. Clicks on
-- the `%@…%X` regions run in an `--embed` child over RPC, because
-- nvim_input_mouse only QUEUES input and a spec never yields to the main loop.

local api = vim.api

describe("core.breadcrumbs", function()
	require("core.options")
	require("core.filebadge")
	local crumbs = require("core.breadcrumbs")
	crumbs.DEBOUNCE_MS = 10
	local SEP = " " .. vim.fn.nr2char(0xEAB6) .. " " -- codicon chevron-right

	local function range(l1, c1, l2, c2)
		return { start = { line = l1, character = c1 }, ["end"] = { line = l2, character = c2 } }
	end

	local function sym(name, kind, r, children)
		return { name = name, kind = kind, range = r, selectionRange = r, children = children }
	end

	-- class Foo (1-5) { bar (2-3), baz (4) }, function qux (7-8). 1-based lines.
	local function tree()
		return {
			sym("Foo", 5, range(0, 0, 4, 10), {
				sym("bar", 6, range(1, 2, 2, 10)),
				sym("baz", 6, range(3, 2, 3, 10)),
			}),
			sym("qux", 12, range(6, 0, 7, 10)),
		}
	end

	--- In-process LSP server. `answer(callback, n)` handles documentSymbol.
	local function serve(name, buf, answer)
		local server = { requests = 0 }
		server.id = vim.lsp.start({
			name = name,
			root_dir = vim.fn.getcwd(),
			cmd = function()
				local closing, id = false, 0
				return {
					request = function(method, _, callback)
						id = id + 1
						if method == "initialize" then
							callback(nil, {
								capabilities = {
									documentSymbolProvider = answer ~= nil,
									textDocumentSync = { openClose = true, change = 1 },
								},
							})
						elseif method == "textDocument/documentSymbol" then
							server.requests = server.requests + 1
							answer(callback, server.requests)
						else
							callback(nil, nil)
						end
						return true, id
					end,
					notify = function()
						return true
					end,
					is_closing = function()
						return closing
					end,
					terminate = function()
						closing = true
					end,
				}
			end,
		}, {
			bufnr = buf,
			reuse_client = function()
				return false
			end,
		})
		return server
	end

	local function reply(result)
		return function(callback)
			callback(nil, result)
		end
	end

	local function bar(win, maxwidth)
		win = win or api.nvim_get_current_win()
		return api.nvim_eval_statusline(vim.wo[win].winbar, {
			winid = win,
			use_winbar = true,
			maxwidth = maxwidth,
		}).str
	end

	local function settle()
		vim.wait(30)
	end

	local function wait_bar(text)
		local ok = vim.wait(2000, function()
			return bar():find(text, 1, true) ~= nil
		end, 5)
		assert.is_true(ok, ("winbar never showed %q: %s"):format(text, bar()))
	end

	local function open(name)
		vim.cmd("enew")
		local buf = api.nvim_get_current_buf()
		api.nvim_buf_set_name(buf, vim.fn.getcwd() .. "/" .. name)
		local lines = {}
		for i = 1, 10 do
			lines[i] = "  line " .. i .. " text"
		end
		api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.bo[buf].modified = false
		settle()
		return buf
	end

	local saved_columns = vim.o.columns
	before_each(function()
		vim.o.columns = 160
	end)

	after_each(function()
		crumbs.close()
		vim.cmd("silent! only!")
		for _, client in ipairs(vim.lsp.get_clients()) do
			client:stop(true)
		end
		vim.wait(500, function()
			return #vim.lsp.get_clients() == 0
		end, 5)
		vim.cmd("silent! %bwipeout!")
		vim.o.columns = saved_columns
	end)

	-- ── Rendering ───────────────────────────────────────────────────────────

	it("shows the relative path on the left and the file badge on the right", function()
		open("one/two/file.lua")
		local s = bar()
		assert.equals(1, s:find(" one" .. SEP .. "two" .. SEP .. "file.lua ", 1, true), s)
		assert.matches("file%.lua$", s)
		assert.equals(2, select(2, s:gsub("file%.lua", "")))
	end)

	it("uses carbon roles and re-applies them on ColorScheme", function()
		local function check()
			local c = require("core.carbon").colors()
			for group, role in pairs({
				NvCrumbDir = "base03",
				NvCrumbFile = "base04",
				NvCrumbSep = "base02",
				NvCrumbIcon = "base09",
				NvCrumbSymbol = "base04",
			}) do
				local hl = api.nvim_get_hl(0, { name = group })
				assert.equals(c[role]:lower(), ("#%06x"):format(hl.fg), group)
			end
			assert.is_true(api.nvim_get_hl(0, { name = "NvCrumbFile" }).bold)
		end
		check()
		api.nvim_set_hl(0, "NvCrumbDir", {})
		api.nvim_exec_autocmds("ColorScheme", { pattern = "carbon" })
		check()
	end)

	it("renders '%' in directory, file and symbol names literally", function()
		local buf = open("d%f/100%_x.lua")
		serve("lua_ls", buf, reply({ sym("a%=b\nc", 12, range(0, 0, 9, 0)) }))
		wait_bar("a%=b c")
		local s = bar()
		assert.is_truthy(s:find("d%f", 1, true))
		assert.is_truthy(s:find("100%_x.lua", 1, true))
	end)

	it("follows the cursor of each window through the symbol tree", function()
		local buf = open("follow.lua")
		serve("lua_ls", buf, reply(tree()))
		api.nvim_win_set_cursor(0, { 2, 3 })
		wait_bar("bar")
		assert.matches("Foo.*bar", bar())
		vim.cmd("split")
		settle()
		api.nvim_win_set_cursor(0, { 8, 0 })
		assert.is_truthy(bar():find("qux", 1, true))
		assert.is_nil(bar():find("Foo", 1, true))
		assert.is_truthy(bar(vim.fn.win_getid(vim.fn.winnr("#"))):find("bar", 1, true))
		api.nvim_win_set_cursor(0, { 6, 0 })
		assert.is_nil(bar():find("qux", 1, true))
	end)

	it("compares columns in the server's UTF-16 encoding, not in bytes", function()
		local buf = open("utf.lua")
		api.nvim_buf_set_lines(buf, 0, 1, false, { "ééé ab" })
		-- "a" is UTF-16 column 4 but byte column 7.
		serve(
			"lua_ls",
			buf,
			reply({
				sym("first", 13, range(0, 0, 0, 4)),
				sym("second", 13, range(0, 4, 0, 6)),
			})
		)
		api.nvim_win_set_cursor(0, { 1, 4 })
		wait_bar("first")
		api.nvim_win_set_cursor(0, { 1, 7 })
		assert.is_truthy(bar():find("second", 1, true))
		crumbs.open()
		crumbs.jump()
		assert.are.same({ 1, 7 }, api.nvim_win_get_cursor(0))
	end)

	it("nests a flat SymbolInformation reply by containment", function()
		local buf = open("flat.lua")
		serve(
			"lua_ls",
			buf,
			reply({
				{ name = "inner", kind = 6, location = { range = range(1, 0, 2, 5) } },
				{ name = "Outer", kind = 5, location = { range = range(0, 0, 5, 5) } },
			})
		)
		api.nvim_win_set_cursor(0, { 2, 1 })
		wait_bar("inner")
		assert.matches("Outer.*inner", bar())
	end)

	it("shows the path only without a capable client or without symbols", function()
		local buf = open("dir/plain.lua")
		serve("incapable", buf, nil)
		local empty = serve("lua_ls", buf, reply({}))
		assert.is_true(vim.wait(1000, function()
			return empty.requests > 0
		end, 5))
		settle()
		assert.equals(1, bar():find(" dir" .. SEP .. "plain.lua   ", 1, true), bar())
	end)

	it("drops directories first, then outer symbols, never the file or badge", function()
		local buf = open("aaaaaaaaaa/bbbbbbbbbb/keep.lua")
		serve("lua_ls", buf, reply(tree()))
		api.nvim_win_set_cursor(0, { 2, 3 })
		wait_bar("bar")
		local seen_symbol_without_dirs = false
		for width = 100, 24, -1 do
			vim.o.columns = width
			local s = bar()
			assert.matches("keep%.lua$", s, ("badge lost at %d: %s"):format(width, s))
			assert.is_nil(s:find("<", 1, true), ("native truncation at %d: %s"):format(width, s))
			assert.equals(2, select(2, s:gsub("keep%.lua", "")), ("file crumb lost at %d: %s"):format(width, s))
			if not s:find("aaaa", 1, true) and not s:find("bbbb", 1, true) and s:find("bar", 1, true) then
				seen_symbol_without_dirs = true
				assert.is_truthy(s:find("…", 1, true))
			end
		end
		assert.is_true(seen_symbol_without_dirs)
		vim.o.columns = 14
		assert.matches("keep%.lua$", bar())
	end)

	it("does no LSP request and no path resolution while the bar is evaluated", function()
		local buf = open("cheap/file.lua")
		local server = serve("lua_ls", buf, reply(tree()))
		wait_bar("Foo")
		settle()
		local before, calls = server.requests, 0
		local fnamemodify, fs_stat = vim.fn.fnamemodify, vim.uv.fs_stat
		vim.fn.fnamemodify = function(name, mods)
			-- ":t" is pure text; anything else resolves against the cwd.
			calls = calls + (mods == ":t" and 0 or 1)
			return fnamemodify(name, mods)
		end
		vim.uv.fs_stat = function(...)
			calls = calls + 1
			return fs_stat(...)
		end
		for _ = 1, 20 do
			bar()
		end
		vim.fn.fnamemodify, vim.uv.fs_stat = fnamemodify, fs_stat
		settle()
		assert.equals(0, calls)
		assert.equals(before, server.requests)
	end)

	it("refreshes the path after a rename and a directory change", function()
		open("one/old.lua")
		vim.cmd("silent file " .. vim.fn.getcwd() .. "/one/new.lua")
		settle()
		assert.is_truthy(bar():find("new.lua", 1, true))
		assert.is_nil(bar():find("old.lua", 1, true))
		local cwd = vim.fn.getcwd()
		vim.cmd("cd lua")
		settle()
		local moved = bar()
		vim.cmd("cd " .. vim.fn.fnameescape(cwd))
		assert.is_nil(moved:match("^ one"), moved)
	end)

	-- ── LSP lifecycle ───────────────────────────────────────────────────────

	it("prefers vue_ls over vtsls whatever the attach order", function()
		local buf = open("App.vue")
		serve("vtsls", buf, reply({ sym("fromTs", 12, range(0, 0, 9, 0)) }))
		wait_bar("fromTs")
		serve("vue_ls", buf, reply({ sym("fromVue", 12, range(0, 0, 9, 0)) }))
		wait_bar("fromVue")
		assert.is_nil(bar():find("fromTs", 1, true))
	end)

	it("drops a stale reply that lands after a newer one", function()
		local buf = open("stale.lua")
		local held
		local server = serve("lua_ls", buf, function(callback, n)
			if n == 1 then
				held = callback
			else
				callback(nil, { sym("fresh", 12, range(0, 0, 9, 0)) })
			end
		end)
		assert.is_true(vim.wait(1000, function()
			return held ~= nil
		end, 5))
		api.nvim_buf_set_lines(buf, 0, 1, false, { "changed" })
		wait_bar("fresh")
		held(nil, { sym("outdated", 12, range(0, 0, 9, 0)) })
		settle()
		assert.is_truthy(bar():find("fresh", 1, true))
		assert.is_nil(bar():find("outdated", 1, true))
		assert.is_true(server.requests >= 2)
	end)

	it("collapses a burst of edits into one request", function()
		local buf = open("burst.lua")
		local server = serve("lua_ls", buf, reply(tree()))
		wait_bar("Foo")
		vim.wait(300)
		local before = server.requests
		for i = 1, 10 do
			api.nvim_buf_set_lines(buf, 0, 1, false, { "edit " .. i })
		end
		vim.wait(500)
		assert.equals(before + 1, server.requests)
	end)

	it("refreshes a visible buffer that is edited while focus is elsewhere", function()
		local buf = open("away.lua")
		local win = api.nvim_get_current_win()
		serve("srv", buf, function(callback, n)
			callback(nil, { sym(n == 1 and "before" or "after", 12, range(0, 0, 7, 10)) })
		end)
		wait_bar("before")
		vim.cmd("botright new") -- as when the agent's column has the focus
		settle()
		api.nvim_buf_set_lines(buf, 1, 2, false, { "changed" })
		assert.is_true(
			vim.wait(2000, function()
				return bar(win):find("after", 1, true) ~= nil
			end, 5),
			"stale crumbs: " .. bar(win)
		)
	end)

	it("clears the symbols when the client detaches", function()
		local buf = open("detach.lua")
		local server = serve("lua_ls", buf, reply(tree()))
		wait_bar("Foo")
		vim.lsp.buf_detach_client(buf, server.id)
		assert.is_true(vim.wait(1000, function()
			return not bar():find("Foo", 1, true)
		end, 5))
	end)

	-- ── Ownership ───────────────────────────────────────────────────────────

	it("leaves markdown to the file badge, and takes the window back", function()
		open("a.lua")
		assert.equals(crumbs.EXPR, vim.wo.winbar)
		open("b.md")
		vim.bo.filetype = "markdown"
		settle()
		assert.equals(require("core.filebadge").EXPR, vim.wo.winbar)
		open("c.lua")
		assert.equals(crumbs.EXPR, vim.wo.winbar)
	end)

	it("skips terminals, special buffers, nameless buffers and floats", function()
		open("code.lua")
		vim.cmd("vsplit | enew")
		settle()
		assert.equals("", vim.wo.winbar, "nameless")

		vim.bo.buftype = "nofile"
		api.nvim_buf_set_name(0, "scratch-panel")
		settle()
		assert.equals("", vim.wo.winbar, "nofile")
		vim.wo.winbar = "someone else"
		api.nvim_exec_autocmds("BufWinEnter", {})
		settle()
		assert.equals("someone else", vim.wo.winbar, "a foreign bar on a skipped window stays")

		vim.cmd("only! | enew | terminal")
		settle()
		assert.is_nil(vim.wo.winbar:find("breadcrumbs", 1, true), "terminal")

		vim.cmd("enew")
		open("float.lua")
		local float = api.nvim_open_win(0, true, { relative = "editor", row = 1, col = 1, width = 20, height = 5 })
		settle()
		assert.is_nil(vim.wo[float].winbar:find("breadcrumbs", 1, true), "float")
		api.nvim_win_close(float, true)
	end)

	-- ── Dropdown ────────────────────────────────────────────────────────────

	local function ready()
		local buf = open("drop.lua")
		serve("lua_ls", buf, reply(tree()))
		api.nvim_win_set_cursor(0, { 4, 3 })
		wait_bar("baz")
		return api.nvim_get_current_win(), buf
	end

	local function lines()
		return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
	end

	it(":NvSinnerCrumbs lists the siblings of the current symbol, preselected", function()
		local src = ready()
		vim.cmd("NvSinnerCrumbs")
		local win = api.nvim_get_current_win()
		assert.are_not.equal(src, win)
		assert.equals("editor", api.nvim_win_get_config(win).relative)
		assert.equals("nvsinner_crumbs", vim.bo.filetype)
		assert.is_false(vim.bo.modifiable)
		assert.matches("bar \n.*baz", lines())
		assert.is_nil(lines():find("Foo", 1, true))
		assert.equals(2, api.nvim_win_get_cursor(win)[1])
	end)

	it(":NvSinnerCrumbs 0 lists the top-level symbols", function()
		ready()
		vim.cmd("NvSinnerCrumbs 0")
		assert.matches("Foo \n.*qux", lines())
	end)

	it("opens below the bar, or above it in a low split, never over it", function()
		ready()
		local function span()
			crumbs.open(0)
			local top = api.nvim_win_get_position(0)[1]
			local bottom = top + api.nvim_win_get_height(0) + 1 -- both borders
			crumbs.close()
			return top, bottom
		end
		assert.equals(1, (span()))
		vim.cmd("botright split | resize 2")
		settle()
		local bar_row = api.nvim_win_get_position(0)[1]
		local _, bottom = span()
		assert.equals(bar_row - 1, bottom)
	end)

	it("opens under its crumb, also when the bar had to be cut", function()
		ready()
		vim.cmd("vsplit")
		settle()
		-- Against the bar as drawn while the list is open: the window has lost the
		-- focus by then, and with it the badge's focus dot, so more crumbs may fit.
		local function offset()
			local win = api.nvim_get_current_win()
			crumbs.open(2)
			local shown = bar(win, api.nvim_win_get_width(win))
			local col = api.nvim_win_get_position(0)[2]
			crumbs.close()
			local at = assert(shown:find("baz", 1, true), shown)
			return api.nvim_strwidth(shown:sub(1, at - 1)) + api.nvim_win_get_position(win)[2] - col, shown
		end
		vim.cmd("vertical resize 78")
		local wide = (offset())
		local cuts = 0
		for width = 60, 30, -1 do
			vim.cmd("vertical resize " .. width)
			local at, shown = offset()
			assert.equals(wide, at, "width " .. width .. ": " .. shown)
			cuts = cuts + (shown:find("…", 1, true) and 1 or 0)
		end
		assert.is_true(cuts > 0, "no width cut the bar")
	end)

	it("moves with j/k, jumps with <CR> through the jumplist", function()
		local src = ready()
		vim.cmd("NvSinnerCrumbs 0")
		local win = api.nvim_get_current_win()
		vim.cmd("normal j")
		vim.cmd([[execute "normal \<CR>"]])
		assert.is_false(api.nvim_win_is_valid(win))
		assert.equals(src, api.nvim_get_current_win())
		assert.are.same({ 7, 0 }, api.nvim_win_get_cursor(src))
		vim.cmd([[execute "normal! \<C-o>"]])
		assert.are.same({ 4, 3 }, api.nvim_win_get_cursor(src))
	end)

	it("closes on q, on <Esc> and when focus leaves it", function()
		local src = ready()
		for _, key in ipairs({ "q", [[\<Esc>]] }) do
			crumbs.open()
			local win = api.nvim_get_current_win()
			vim.cmd(('execute "normal %s"'):format(key))
			assert.is_false(api.nvim_win_is_valid(win), key)
			assert.equals(src, api.nvim_get_current_win())
		end
		crumbs.open()
		local win = api.nvim_get_current_win()
		api.nvim_set_current_win(src)
		settle()
		assert.is_false(api.nvim_win_is_valid(win))
		assert.are.same({ 4, 3 }, api.nvim_win_get_cursor(src))
	end)

	it("maps a click to its row, and ignores the border and other windows", function()
		local src = ready()
		crumbs.open(0)
		local win = api.nvim_get_current_win()
		-- getmousepos().winrow counts the float's top border as row 1.
		assert.is_nil(crumbs._row_at({ winid = win, winrow = 1, line = 0 }))
		assert.equals(1, crumbs._row_at({ winid = win, winrow = 2, line = 1 }))
		assert.equals(2, crumbs._row_at({ winid = win, winrow = 3, line = 2 }))
		assert.is_nil(crumbs._row_at({ winid = win, winrow = 4, line = 0 }))
		assert.is_nil(crumbs._row_at({ winid = src, winrow = 2, line = 1 }))
	end)

	it("warns instead of opening when there is nothing to list", function()
		open("nothing.lua")
		local warned
		local notify = vim.notify
		vim.notify = function(msg, level)
			warned = { msg, level }
		end
		vim.cmd("NvSinnerCrumbs")
		vim.notify = notify
		assert.equals(vim.log.levels.WARN, warned[2])
		assert.equals("", api.nvim_win_get_config(0).relative)
	end)
end)

-- Cases that need a fully started Neovim: real input, and OptionSet, which does
-- not fire while the harness still runs inside startup (`-c`).
describe("core.breadcrumbs in a running editor", function()
	it("gives up its bar while a window is in diff mode", function()
		local chan = vim.fn.jobstart({
			vim.v.progpath,
			"--embed",
			"--headless",
			"--noplugin",
			"-u",
			"tests/minimal_init.lua",
		}, { rpc = true })
		local function winbar_after(command)
			vim.rpcrequest(chan, "nvim_command", command)
			vim.wait(50)
			return vim.rpcrequest(chan, "nvim_eval", "&winbar")
		end
		vim.rpcrequest(chan, "nvim_exec_lua", "require('core.breadcrumbs')", {})
		local seen = { winbar_after("edit diff_me.lua"), winbar_after("diffthis"), winbar_after("diffoff") }
		vim.fn.jobstop(chan)
		local expr = require("core.breadcrumbs").EXPR
		assert.are.same({ expr, "", expr }, seen, "one bar would push the diff rows out of line")
	end)

	it("opens the clicked crumb's dropdown from a real click", function()
		local chan = vim.fn.jobstart({
			vim.v.progpath,
			"--embed",
			"--headless",
			"--noplugin",
			"-u",
			"tests/minimal_init.lua",
		}, { rpc = true })
		local function lua(code, ...)
			return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
		end
		lua([[
			vim.o.columns, vim.o.lines, vim.o.mouse = 120, 30, "a"
			require("core.options")
			require("core.breadcrumbs")
			vim.api.nvim_buf_set_name(0, vim.fn.getcwd() .. "/dir/click.lua")
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a", "b", "c", "d", "e" })
			local function r(a, b)
				return { start = { line = a, character = 0 }, ["end"] = { line = b, character = 1 } }
			end
			vim.lsp.start({
				name = "lua_ls",
				cmd = function()
					return {
						request = function(method, _, cb)
							if method == "initialize" then
								cb(nil, { capabilities = { documentSymbolProvider = true } })
							else
								cb(nil, {
									{ name = "Klass", kind = 5, range = r(0, 3), selectionRange = r(0, 0), children = {
										{ name = "meth", kind = 6, range = r(0, 1), selectionRange = r(0, 0) },
									} },
									{ name = "other", kind = 12, range = r(4, 4), selectionRange = r(4, 4) },
								})
							end
							return true, 1
						end,
						notify = function() return true end,
						is_closing = function() return false end,
						terminate = function() end,
					}
				end,
			})
		]])
		local function screen()
			return lua([[
				vim.cmd("redraw")
				local out = {}
				for c = 1, vim.o.columns do out[c] = vim.fn.screenstring(1, c) end
				return out
			]])
		end
		local function column_of(text) -- 0-based screen column
			local cells = screen()
			for c = 1, #cells - #text + 1 do
				if table.concat(cells, "", c, c + #text - 1) == text then
					return c - 1
				end
			end
		end
		assert.is_true(vim.wait(3000, function()
			return column_of("meth") ~= nil
		end, 20))

		local function click(text)
			local col = assert(column_of(text), text .. " is not on the bar")
			vim.rpcrequest(chan, "nvim_input_mouse", "left", "press", "", 0, 0, col)
			vim.rpcrequest(chan, "nvim_input_mouse", "left", "release", "", 0, 0, col)
			local got
			vim.wait(1000, function()
				got = lua([[
					if vim.bo.filetype ~= "nvsinner_crumbs" then return "" end
					return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
				]])
				return got ~= ""
			end, 10)
			lua([[require("core.breadcrumbs").close()]])
			return got
		end
		local file, meth = click("click.lua"), click("meth")
		vim.fn.jobstop(chan)
		assert.matches("Klass \n.*other", file)
		assert.is_truthy(meth:find("meth", 1, true))
		assert.is_nil(meth:find("other", 1, true))
	end)
end)
