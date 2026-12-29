-- Tests for the native start screen (lua/core/dashboard.lua): the identity kept
-- from the alpha one (logo, buttons, version line, attribution), the Resume and
-- Agents blocks, the order things are dropped in when the window is small, the
-- startup guards, the live updates, and the mouse/keyboard selection. Real
-- buffers and windows; only the pointer, the network and the CLIs are faked.

-- Palette-dependent: pin the theme so the user's real settings can't leak in.
vim.g.nvsinner_theme = "carbon"

require("core.options")
local settings = require("core.settings")
local sessions = require("core.sessions")
local ai_sessions = require("core.ai-sessions")
local version = require("core.version")
local wallpaper = require("core.wallpaper")
local dashboard = require("core.dashboard")

local FT = "nvsinner-dashboard"
local KEYS = { "f", "n", "r", "g", "e", "s", "c", "l", "q" }

local function text(buf)
	return table.concat(vim.api.nvim_buf_get_lines(buf or 0, 0, -1, false), "\n")
end

local function has(needle, buf)
	return text(buf):find(needle, 1, true) ~= nil
end

local function row_of(needle)
	for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
		if l:find(needle, 1, true) then
			return i
		end
	end
end

local function data(over)
	return vim.tbl_extend("force", { recents = {}, agents = {}, version = { status = "latest" } }, over or {})
end

local function recents(n)
	local out = {}
	for i = 1, n do
		out[i] = { path = "/p/dir/file" .. i .. ".lua", rel = "dir/file" .. i .. ".lua" }
	end
	return out
end

local function agents(n)
	local out = {}
	for i = 1, n do
		out[i] = { n = i, label = "AI · " .. i, kind = "claude", status = "idle" }
	end
	return out
end

describe("core.dashboard", function()
	local saved_cwd, root, saved_getmousepos, saved_oldfiles

	before_each(function()
		saved_cwd = vim.fn.getcwd()
		saved_getmousepos = vim.fn.getmousepos
		saved_oldfiles = vim.v.oldfiles
		root = vim.fn.resolve(vim.fn.tempname())
		vim.fn.mkdir(root .. "/sub", "p")
		vim.cmd.cd(root)
		vim.v.oldfiles = {}
		sessions._reset({ dir = root .. "/.sessions" })
		settings.load({ file = vim.fn.tempname() })
		settings.set("wallpaper_on", false)
		version._reset()
		vim.o.columns, vim.o.lines = 120, 60
		vim.cmd("silent! only | enew!")
	end)

	after_each(function()
		vim.fn.getmousepos = saved_getmousepos
		vim.v.oldfiles = saved_oldfiles
		for _, s in ipairs(ai_sessions.sessions()) do
			ai_sessions.unregister(s.n)
		end
		vim.wait(20) -- drain scheduled redraws before the buffer goes away
		vim.cmd("silent! tabonly | silent! only | enew!")
		vim.cmd.cd(saved_cwd)
		vim.fn.delete(root, "rf")
	end)

	local function write(rel)
		local path = root .. "/" .. rel
		vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
		vim.fn.writefile({ rel }, path)
		return path
	end

	local function fake_agent(n)
		local buf = vim.api.nvim_create_buf(false, true)
		ai_sessions.register(n, {
			bufnr = buf,
			cmd = "claude",
			is_open = function()
				return false
			end,
		})
		return buf
	end

	describe("identity", function()
		it("draws the logo, subtitle, nine buttons and attribution in its own buffer", function()
			dashboard.open()
			assert.are.equal(FT, vim.bo.filetype)
			assert.are.equal("nofile", vim.bo.buftype)
			assert.are.equal("wipe", vim.bo.bufhidden)
			assert.is_false(vim.bo.buflisted)
			assert.is_false(vim.bo.modifiable)
			assert.is_true(has("██▄   ██ ░▒"))
			assert.is_true(has("‹ the sinner's neovim ide ›"))
			assert.is_true(has("andersoftware.com · github.com/anderssonq/nvsinner"))
			for _, label in ipairs({
				"Find file",
				"New file",
				"Recent files",
				"Find text",
				"File explorer",
				"Restore session",
				"Configuration",
				"Plugins (Lazy)",
				"Quit",
			}) do
				assert.is_true(has(label), label)
			end
		end)

		it("keeps alpha's geometry when there is nothing to resume", function()
			local l = dashboard._layout(data(), 165, 50)
			assert.are.equal(37, #l.lines)
			assert.is_truthy(l.lines[5]:find("██▄", 1, true), "logo starts under 4 blank rows")
			assert.is_truthy(l.lines[16]:find("Find file", 1, true))
			assert.is_truthy(l.lines[32]:find("Quit", 1, true))
			assert.is_truthy(l.lines[35]:find("NvSinner is up to date", 1, true))
			assert.is_truthy(l.lines[37]:find("andersoftware.com", 1, true))
			assert.are.equal(math.floor((165 - 50) / 2) + 2, #l.lines[16]:match("^ *"))
		end)

		it("maps every button key to its action", function()
			dashboard.open()
			local want = {
				f = "Telescope find_files",
				n = "ene | startinsert",
				r = "Telescope oldfiles",
				g = "Telescope live_grep",
				e = "Neotree toggle left",
				s = "NvSinnerSessionLoad",
				c = "Telescope find_files cwd=",
				l = "Lazy",
				q = "qa",
			}
			for _, k in ipairs(KEYS) do
				local m = vim.fn.maparg(k, "n", false, true)
				assert.are.equal(1, m.buffer, k)
				assert.are.equal(1, m.nowait, k)
				assert.is_truthy(m.rhs:lower():find("<cmd>" .. want[k]:lower(), 1, true), k .. " -> " .. m.rhs)
			end
		end)

		it("builds the logo ramp from palette roles, close to the old greys", function()
			dashboard.open()
			local old = { [3] = 0xb6, [4] = 0x9c, [5] = 0x83, [6] = 0x6a }
			for i, grey in pairs(old) do
				local fg = ("#%06x"):format(vim.api.nvim_get_hl(0, { name = "NvSinnerLogo" .. i }).fg)
				for _, channel in ipairs(require("core.carbon").hex2rgb(fg)) do
					assert.is_true(math.abs(channel - grey) <= 3, ("Logo%d is %s"):format(i, fg))
				end
			end
			local src =
				table.concat(vim.fn.readfile(vim.api.nvim_get_runtime_file("lua/core/dashboard.lua", false)[1]), "\n")
			assert.is_nil(src:find('"#%x%x%x%x%x%x"'), "no hardcoded hex")
		end)

		it("leaves the window's options as they were for the next file", function()
			vim.wo.number = true
			vim.go.number = true
			dashboard.open()
			assert.is_false(vim.wo.number)
			assert.are.equal("no", vim.wo.signcolumn)
			vim.cmd.edit(write("next.txt"))
			assert.is_true(vim.wo.number)
			vim.go.number = false
		end)
	end)

	describe("version line", function()
		local function line(status, latest, width)
			local l = dashboard._layout(data({ version = { status = status, latest = latest } }), width or 120, 50)
			return table.concat(l.lines, "\n")
		end

		it("shows each state, and nothing for idle or error", function()
			assert.is_truthy(line("checking"):find("checking for updates…", 1, true))
			assert.is_truthy(line("latest"):find("NvSinner is up to date", 1, true))
			local out = line("outdated", "9.9.9")
			assert.is_truthy(
				out:find("A new version of NvSinner is available (v9.9.9) — update with :NvSinnerUpdate", 1, true)
			)
			for _, s in ipairs({ "idle", "error" }) do
				assert.is_nil(line(s):find("up to date", 1, true))
				assert.is_nil(line(s):find("checking", 1, true))
			end
		end)

		it("keeps the command visible when the long prompt does not fit", function()
			assert.is_truthy(line("outdated", "9.9.9", 50):find("v9.9.9 available — :NvSinnerUpdate", 1, true))
		end)

		it("never moves the rows around it when the check resolves", function()
			local a = dashboard._layout(data({ version = { status = "checking" } }), 120, 50)
			local b = dashboard._layout(data({ version = { status = "latest" } }), 120, 50)
			assert.are.equal(#a.lines, #b.lines)
		end)

		it("repaints on screen when the check resolves", function()
			dashboard.open()
			assert.is_false(has("up to date"))
			version._state.status = "latest"
			version._emit()
			vim.wait(200, function()
				return has("up to date")
			end)
			assert.is_true(has("NvSinner is up to date"))
		end)
	end)

	describe("resume", function()
		it("is absent with no session and no recent file", function()
			dashboard.open()
			assert.is_nil(row_of("Resume"))
			assert.is_nil(row_of("Agents"))
		end)

		it("shows the saved session with its branch and age, and selects it", function()
			vim.fn.mkdir(root .. "/.git", "p")
			vim.fn.writefile({ "ref: refs/heads/feat/x" }, root .. "/.git/HEAD")
			sessions.save()
			local file = sessions.info().file
			vim.uv.fs_utime(file, os.time() - 7300, os.time() - 7300)
			dashboard.open()
			local line = vim.api.nvim_buf_get_lines(0, 0, -1, false)[row_of("Resume")]
			assert.is_truthy(line:find("feat/x · 2h ago", 1, true), line)
		end)

		it("lists up to five files under the cwd that still exist, newest first", function()
			local old = { root .. "/gone.lua", "/etc/hosts", root .. "-other/x.lua" }
			vim.fn.mkdir(root .. "/.git", "p")
			old[#old + 1] = write(".git/COMMIT_EDITMSG")
			old[#old + 1] = root .. "/sub" -- a directory
			for i = 1, 7 do
				old[#old + 1] = write("sub/f" .. i .. ".lua")
			end
			vim.v.oldfiles = old
			local got = vim.tbl_map(function(r)
				return r.rel
			end, dashboard._recents())
			assert.are.same({ "sub/f1.lua", "sub/f2.lua", "sub/f3.lua", "sub/f4.lua", "sub/f5.lua" }, got)
		end)

		it("opens a recent file with its number key, odd names included", function()
			local path = write("sub/a %#b.lua")
			vim.v.oldfiles = { write("one.lua"), path }
			dashboard.open()
			vim.api.nvim_feedkeys("2", "xt", false)
			assert.are.equal(path, vim.api.nvim_buf_get_name(0))
			assert.are_not.equal(FT, vim.bo.filetype)
		end)

		it("ignores a number with no row", function()
			vim.v.oldfiles = { write("one.lua") }
			dashboard.open()
			vim.api.nvim_feedkeys("4", "xt", false)
			assert.are.equal(FT, vim.bo.filetype)
		end)

		it("survives a file name with a newline and clips a long path to the menu width", function()
			local l = dashboard._layout(
				data({
					recents = {
						{ path = "/x", rel = "bad\nname.lua" },
						{ path = "/y", rel = ("deep/"):rep(20) .. "leaf.lua" },
					},
				}),
				120,
				60
			)
			for _, s in ipairs(l.lines) do
				assert.is_nil(s:find("\n", 1, true))
			end
			local joined = table.concat(l.lines, "\n")
			assert.is_truthy(joined:find("…", 1, true))
			assert.is_truthy(joined:find("leaf.lua", 1, true), "the file name is what must survive")
		end)

		it("follows a directory change", function()
			vim.v.oldfiles = { write("one.lua"), write("sub/two.lua") }
			dashboard.open()
			assert.is_not_nil(row_of("one.lua"))
			vim.cmd.cd(root .. "/sub")
			vim.wait(200, function()
				return row_of("one.lua") == nil
			end)
			assert.is_nil(row_of("one.lua"))
			assert.is_not_nil(row_of("two.lua"))
		end)
	end)

	describe("agents", function()
		it("appear, change status and leave through the event, with no timer", function()
			local activity = require("core.ai-activity")
			local real, status = activity.status, "working"
			activity.status = function()
				return status
			end
			local timers, new_timer = 0, vim.uv.new_timer
			vim.uv.new_timer = function(...)
				timers = timers + 1
				return new_timer(...)
			end
			dashboard.open()
			assert.is_nil(row_of("Agents"))
			fake_agent(2)
			local opened = timers
			local function settle(needle)
				local limit = vim.uv.hrtime() + 3e8
				while not has(needle) and vim.uv.hrtime() < limit do
					vim.uv.run("nowait")
					vim.cmd("sleep 1m")
				end
			end
			settle("working")
			local first = text()
			status = "awaiting"
			vim.api.nvim_exec_autocmds("User", { pattern = "NvSinnerAgentState", data = { reason = "activity" } })
			settle("needs input")
			local second = text()
			vim.uv.new_timer, activity.status = new_timer, real
			assert.are.equal(0, opened)
			assert.is_truthy(first:find("AI · 2", 1, true))
			assert.is_truthy(first:find("claude", 1, true))
			assert.is_truthy(first:find("working", 1, true))
			assert.is_truthy(second:find("needs input", 1, true))
			ai_sessions.unregister(2)
			vim.wait(200, function()
				return not has("AI · 2")
			end)
			assert.is_false(has("Agents"))
		end)

		it("coalesces a burst of events into one draw", function()
			dashboard.open()
			local draws, real = 0, dashboard._layout
			dashboard._layout = function(...)
				draws = draws + 1
				return real(...)
			end
			for _ = 1, 20 do
				vim.api.nvim_exec_autocmds("User", { pattern = "NvSinnerAgentState", data = {} })
			end
			vim.wait(30)
			dashboard._layout = real
			assert.are.equal(1, draws)
		end)

		it("open a hidden column and focus a visible one, like the cockpit", function()
			local calls = {}
			local open, focus = ai_sessions.open_session, ai_sessions.focus_column
			ai_sessions.open_session = function(n)
				calls[#calls + 1] = "open" .. n
			end
			ai_sessions.focus_column = function(n)
				calls[#calls + 1] = "focus" .. n
			end
			fake_agent(3)
			dashboard.open()
			vim.api.nvim_win_set_cursor(0, { row_of("AI · 3"), 0 })
			vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
			dashboard.press()
			local e = ai_sessions.sessions()[1]
			e.term.is_open = function()
				return true
			end
			e.term.window = vim.api.nvim_get_current_win()
			dashboard.press()
			ai_sessions.open_session, ai_sessions.focus_column = open, focus
			assert.are.same({ "open3", "focus3" }, calls)
		end)
	end)

	describe("small windows", function()
		local full = data({
			session = { branch = "main", mtime = os.time() },
			recents = recents(5),
			agents = agents(3),
		})

		local function count(l, kind)
			return #vim.tbl_filter(function(it)
				return it.kind == kind
			end, l.items)
		end

		it("fit any height down to the buttons alone, and never drop a button", function()
			for h = 60, 9, -1 do
				local l = dashboard._layout(full, 120, h)
				assert.are.equal(9, count(l, "button"), "height " .. h)
				assert.is_true(#l.lines <= h, ("%d lines in %d rows"):format(#l.lines, h))
			end
		end)

		it("drop recent files first, then agents, then blank rows", function()
			local order, last = {}, nil
			for h = 60, 9, -1 do
				local l = dashboard._layout(full, 120, h)
				local rows = vim.tbl_map(function(it)
					return it.row
				end, l.items)
				local state = {
					recents = count(l, "recent"),
					agents = count(l, "agent"),
					top = #l.lines[1] == 0 and l.lines[4] == "",
					gap = rows[2] - rows[1],
				}
				if last then
					if state.recents < last.recents and state.recents == 0 then
						order[#order + 1] = "recents"
					end
					if state.agents < last.agents and state.agents == 0 then
						order[#order + 1] = "agents"
					end
					if last.gap == 2 and state.gap == 1 then
						order[#order + 1] = "spacing"
					end
					if state.agents < 3 then
						assert.are.equal(0, state.recents, "agents only go once the files are gone")
					end
					if state.gap == 1 or not state.top then
						assert.are.equal(0, state.agents, "spacing only goes once the agents are gone")
					end
				end
				last = state
			end
			assert.are.same({ "recents", "agents", "spacing" }, order)
		end)

		it("drop them on narrow windows too, and stay inside the width", function()
			assert.are.equal(5, count(dashboard._layout(full, 60, 60), "recent"))
			local mid = dashboard._layout(full, 45, 60)
			assert.are.equal(0, count(mid, "recent"))
			assert.are.equal(3, count(mid, "agent"))
			local slim = dashboard._layout(full, 30, 60)
			assert.are.equal(0, count(slim, "agent"))
			for w = 20, 80 do
				local l = dashboard._layout(full, w, 60)
				assert.are.equal(9, count(l, "button"))
				for _, it in ipairs(l.items) do
					local width = vim.fn.strdisplaywidth(l.lines[it.row])
					assert.is_true(width <= w, ("%q is %d wide in %d"):format(l.lines[it.row], width, w))
				end
			end
		end)

		it("lay out again when the window is resized", function()
			vim.v.oldfiles = { write("one.lua") }
			dashboard.open()
			assert.is_not_nil(row_of("one.lua"))
			vim.o.lines = 24
			vim.api.nvim_exec_autocmds("VimResized", {})
			assert.is_nil(row_of("one.lua"))
			assert.is_true(vim.api.nvim_buf_line_count(0) <= vim.api.nvim_win_get_height(0))
			vim.o.lines = 60
			vim.api.nvim_exec_autocmds("VimResized", {})
			assert.is_not_nil(row_of("one.lua"))
		end)
	end)

	describe("selection", function()
		local function pill()
			local m = vim.api.nvim_buf_get_extmarks(0, dashboard.hover_ns, 0, -1, { details = true })
			if #m ~= 1 then
				return #m
			end
			local line = vim.api.nvim_buf_get_lines(0, m[1][2], m[1][2] + 1, false)[1]
			return line:sub(m[1][3] + 1, m[1][4].end_col)
		end

		local function move(row)
			vim.api.nvim_win_set_cursor(0, { row, 0 })
			vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
		end

		local function pointer(row)
			vim.fn.getmousepos = function()
				return { winid = vim.api.nvim_get_current_win(), line = row, column = 1, screenrow = row, winrow = row }
			end
		end

		it("starts on the first button and walks the rows in both directions", function()
			dashboard.open()
			assert.are.equal("Find file", pill())
			local r = vim.api.nvim_win_get_cursor(0)[1]
			move(r + 1)
			assert.are.equal("New file", pill())
			move(vim.api.nvim_win_get_cursor(0)[1] - 1)
			assert.are.equal("Find file", pill())
			move(1)
			assert.are.equal("Find file", pill())
			move(vim.api.nvim_buf_line_count(0))
			assert.are.equal("Quit", pill())
		end)

		it("hover moves the pill onto a row and ignores the logo", function()
			dashboard.open()
			pointer(row_of("Find text"))
			dashboard._on_hover()
			assert.are.equal("Find text", pill())
			pointer(6)
			dashboard._on_hover()
			assert.are.equal("Find text", pill())
		end)

		it("click runs the row under the pointer, and nothing elsewhere", function()
			vim.v.oldfiles = { write("clicked.lua") }
			dashboard.open()
			pointer(6)
			dashboard._on_click()
			assert.are.equal(FT, vim.bo.filetype)
			pointer(row_of("clicked.lua"))
			dashboard._on_click()
			assert.are.equal(root .. "/clicked.lua", vim.api.nvim_buf_get_name(0))
		end)

		it("stays on the same item when rows appear above it", function()
			fake_agent(1)
			dashboard.open()
			move(row_of("AI · 1"))
			vim.v.oldfiles = { write("one.lua") }
			vim.api.nvim_exec_autocmds("DirChanged", {})
			vim.wait(200, function()
				return row_of("one.lua") ~= nil
			end)
			assert.are.equal(row_of("AI · 1"), vim.api.nvim_win_get_cursor(0)[1])
		end)
	end)

	describe("startup guards", function()
		local real_headless, real_argv
		before_each(function()
			real_headless, real_argv = dashboard._headless, dashboard._argv
			dashboard._headless = function()
				return false
			end
			dashboard._argv = function()
				return { "nvim", "--embed" }
			end
			vim.cmd("silent! %argdelete")
		end)
		after_each(function()
			dashboard._headless, dashboard._argv, dashboard._stdin = real_headless, real_argv, false
			vim.cmd("silent! %argdelete")
			vim.o.modifiable = true
			package.loaded["lazy.core.config"] = nil
		end)

		it("opens on an empty start", function()
			assert.is_true(dashboard._should_open())
		end)

		it("stays closed when headless", function()
			dashboard._headless = real_headless
			assert.is_false(dashboard._should_open())
		end)

		it("stays closed with file arguments", function()
			vim.cmd("argadd some.txt")
			assert.is_false(dashboard._should_open())
		end)

		it("stays closed when reading stdin, even an empty one", function()
			vim.api.nvim_exec_autocmds("StdinReadPre", {})
			assert.is_false(dashboard._should_open())
		end)

		it("stays closed over existing content", function()
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "x" })
			assert.is_false(dashboard._should_open())
			vim.bo.modified = false
		end)

		it("stays closed when another listed buffer is on screen", function()
			vim.cmd("new")
			assert.is_false(dashboard._should_open())
		end)

		it("stays closed under -M", function()
			vim.o.modifiable = false
			assert.is_false(dashboard._should_open())
		end)

		it("reads the command line the way alpha did", function()
			for _, case in ipairs({
				{ { "-b" }, false },
				{ { "-c", "x" }, false },
				{ { "+3" }, false },
				{ { "-S", "x.vim" }, false },
				{ { "--startuptime", "log", "-c", "x" }, true },
				{ { "--cmd", "x" }, true },
			}) do
				dashboard._argv = function()
					return vim.list_extend({ "nvim" }, case[1])
				end
				assert.are.equal(case[2], dashboard._should_open(), table.concat(case[1], " "))
			end
		end)

		it("stands down when the alpha tombstone is re-enabled", function()
			package.loaded["lazy.core.config"] = { plugins = { ["alpha-nvim"] = {} } }
			assert.is_false(dashboard._should_open())
			local ran = 0
			vim.api.nvim_create_user_command("Alpha", function()
				ran = ran + 1
			end, {})
			dashboard.open()
			vim.api.nvim_del_user_command("Alpha")
			assert.are.equal(1, ran, "the command opens alpha's screen instead")
			assert.are_not.equal(FT, vim.bo.filetype)
		end)
	end)

	describe(":NvSinnerDashboard", function()
		it("reopens over a file, reuses the one on screen, and cleans up after itself", function()
			local path = write("work.txt")
			vim.cmd.edit(path)
			vim.wo.winhighlight = "Normal:NvFocusNormal" -- ui-touch's focus tint
			vim.cmd("NvSinnerDashboard")
			assert.are.equal("", vim.wo.winhighlight)
			local buf = vim.api.nvim_get_current_buf()
			assert.are.equal(FT, vim.bo.filetype)
			vim.cmd("NvSinnerDashboard")
			assert.are.equal(buf, vim.api.nvim_get_current_buf())
			vim.cmd("buffer " .. vim.fn.bufnr(path))
			assert.is_false(vim.api.nvim_buf_is_valid(buf))
			assert.is_nil(dashboard._state(buf))
			-- With no dashboard left, the shared events must be harmless.
			vim.api.nvim_exec_autocmds("VimResized", {})
			vim.api.nvim_exec_autocmds("User", { pattern = "NvSinnerAgentState", data = {} })
			vim.wait(20)
		end)

		it("never takes over a terminal or a tree window", function()
			local code = vim.api.nvim_get_current_win()
			vim.cmd("vsplit")
			local tree = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_win_set_buf(0, tree)
			vim.bo[tree].filetype = "neo-tree"
			vim.cmd("NvSinnerDashboard")
			assert.are.equal(code, vim.api.nvim_get_current_win())
			assert.are.equal(FT, vim.bo.filetype)
			assert.is_true(vim.api.nvim_buf_is_valid(tree))
		end)
	end)

	it("paints the wallpaper behind the menu, again after each redraw", function()
		settings.set("wallpaper_on", true)
		dashboard.open()
		local function marks()
			return #vim.api.nvim_buf_get_extmarks(0, wallpaper.ns, 0, -1, {})
		end
		assert.is_true(marks() > 0)
		vim.v.oldfiles = { write("one.lua") }
		vim.api.nvim_exec_autocmds("DirChanged", {})
		vim.wait(200, function()
			return row_of("one.lua") ~= nil
		end)
		assert.is_true(marks() > 0)
		settings.set("wallpaper_on", false)
		assert.are.equal(0, marks())
		settings.set("wallpaper_on", true)
		assert.is_true(marks() > 0, "the live setting finds the new filetype")
	end)
end)
