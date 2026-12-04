-- Latency guards for the UI specs: the dashboard footer has no spinner timer,
-- mini.animate timings match core/slide.lua (80 ms), and neoscroll loads on its
-- <PageUp>/<PageDown> keys with no setup() call.

local function repo_root()
	local f = vim.api.nvim_get_runtime_file("lua/core/ai-activity.lua", false)[1]
	assert(f, "this config must be on the runtimepath (see tests/minimal_init.lua)")
	return vim.fn.fnamemodify(f, ":h:h:h")
end

local function read(rel)
	return table.concat(vim.fn.readfile(repo_root() .. "/" .. rel), "\n")
end

describe("dashboard footer", function()
	local saved = {}
	local names = { "alpha", "alpha.themes.dashboard", "core.version", "core.wallpaper" }
	local footer, timers, redraws, on_change_cb, status

	before_each(function()
		for _, n in ipairs(names) do
			saved[n] = package.loaded[n]
		end
		redraws, status, on_change_cb = 0, "checking", nil
		local dash = {
			section = { header = { opts = {} }, buttons = {}, footer = { opts = {} } },
			config = { layout = { { type = "padding", val = 2 } } },
			button = function()
				return { opts = {} }
			end,
		}
		package.loaded["alpha.themes.dashboard"] = dash
		package.loaded["alpha"] = {
			setup = function() end,
			redraw = function()
				redraws = redraws + 1
			end,
		}
		package.loaded["core.wallpaper"] = { attach_alpha = function() end }
		package.loaded["core.version"] = {
			check = function() end,
			status = function()
				return status
			end,
			on_change = function(fn)
				on_change_cb = fn
			end,
			latest = function() end,
			display = function(v)
				return tostring(v)
			end,
		}
		dofile(repo_root() .. "/lua/plugins/ui/dashboard.lua").config()
		footer = dash.section.footer.val
	end)

	after_each(function()
		for _, n in ipairs(names) do
			package.loaded[n] = saved[n]
		end
	end)

	it("shows static 'checking for updates…' text and starts no timer", function()
		timers = 0
		local real = vim.uv.new_timer
		vim.uv.new_timer = function(...)
			timers = timers + 1
			return real(...)
		end
		local ok, lines = pcall(function()
			local a = footer()
			local b = footer()
			assert.are.same(a, b) -- no frame counter: identical on every draw
			return a
		end)
		vim.uv.new_timer = real
		assert.is_true(ok, tostring(lines))
		assert.are.equal(0, timers)
		assert.are.same({ "checking for updates…" }, lines)
	end)

	-- With no spinner timer, this hook is the only thing that replaces
	-- "checking for updates…" once the check resolves.
	it("redraws when the check resolves, only while a dashboard is on screen", function()
		on_change_cb()
		assert.are.equal(0, redraws, "no alpha window: nothing to redraw")
		local win = vim.api.nvim_get_current_win()
		local prev = vim.api.nvim_win_get_buf(win)
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_win_set_buf(win, buf)
		vim.bo[buf].filetype = "alpha"
		on_change_cb()
		vim.api.nvim_win_set_buf(win, prev)
		vim.api.nvim_buf_delete(buf, { force = true })
		assert.are.equal(1, redraws)
	end)

	it("leaves no spinner code in the source", function()
		local src = read("lua/plugins/ui/dashboard.lua")
		assert.is_nil(src:find("SPIN", 1, true))
		assert.is_nil(src:find("spinner", 1, true))
		assert.is_nil(src:find("new_timer", 1, true))
	end)
end)

describe("mini-animate timings", function()
	local saved
	before_each(function()
		saved = package.loaded["mini.animate"]
	end)
	after_each(function()
		package.loaded["mini.animate"] = saved
	end)

	it("resize/open/close are 80 ms, cursor stays 90", function()
		local cfg
		local function gen(o)
			return o
		end
		package.loaded["mini.animate"] = {
			setup = function(o)
				cfg = o
			end,
			gen_timing = { linear = gen, cubic = gen },
			gen_subresize = { equal = gen },
			gen_winconfig = { static = gen },
		}
		dofile(repo_root() .. "/lua/plugins/ui/mini-animate.lua").config()
		assert.are.equal(80, cfg.resize.timing.duration)
		assert.are.equal(80, cfg.open.timing.duration)
		assert.are.equal(80, cfg.close.timing.duration)
		assert.are.equal(90, cfg.cursor.timing.duration)
		assert.is_false(cfg.scroll.enable)
	end)
end)

describe("smooth-scroll spec", function()
	local spec
	before_each(function()
		spec = dofile(repo_root() .. "/lua/plugins/ui/smooth-scroll.lua")
	end)

	it("loads on keys, not VeryLazy", function()
		assert.is_nil(spec.event)
		assert.are.equal("table", type(spec.keys))
	end)

	it("never lets lazy call setup(): no opts, no config", function()
		assert.is_nil(spec.opts)
		assert.is_nil(spec.config)
		assert.is_nil(spec.main)
	end)

	it("maps <PageUp>/<PageDown> in n, v, x with functions and descriptions", function()
		local by = {}
		for _, k in ipairs(spec.keys) do
			by[k[1]] = k
		end
		for lhs, desc in pairs({
			["<PageUp>"] = "Scroll up (quarter window)",
			["<PageDown>"] = "Scroll down (quarter window)",
		}) do
			local k = by[lhs]
			assert.is_not_nil(k, lhs)
			assert.are.equal("function", type(k[2]))
			assert.are.same({ "n", "v", "x" }, k.mode)
			assert.are.equal(desc, k.desc)
		end
	end)

	it("uses the filetype-aware step and 10 ms duration", function()
		local calls = {}
		local saved = package.loaded["neoscroll"]
		package.loaded["neoscroll"] = {
			scroll = function(amount, o)
				calls[#calls + 1] = { amount, o }
			end,
		}
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_set_current_buf(buf)
		local down
		for _, k in ipairs(spec.keys) do
			if k[1] == "<PageDown>" then
				down = k[2]
			end
		end
		vim.bo[buf].filetype = "lua"
		down()
		vim.bo[buf].filetype = "neo-tree"
		down()
		package.loaded["neoscroll"] = saved
		assert.are.equal(0.25, calls[1][1])
		assert.are.equal(0.15, calls[2][1])
		assert.are.equal(10, calls[1][2].duration)
		assert.is_true(calls[1][2].move_cursor)
	end)
end)
