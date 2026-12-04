-- mason-lspconfig and mason-tool-installer are loaded only when one of their
-- own Mason packages is missing from disk (lua/core/mason-missing.lua), so a
-- complete install pays nothing for them at startup. Uses a temp directory,
-- never the real Mason data dir.

local mm = require("core.mason-missing")

local function slurp(path)
	return table.concat(vim.fn.readfile(path), "\n")
end

local function strip_comments(src)
	return (src:gsub("%-%-[^\n]*", ""))
end

describe("core.mason-missing", function()
	local dir
	before_each(function()
		dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
	end)
	after_each(function()
		vim.fn.delete(dir, "rf")
	end)

	local function install(...)
		for _, p in ipairs({ ... }) do
			vim.fn.mkdir(dir .. "/" .. p, "p")
		end
	end

	local function run(groups)
		local loaded = {}
		mm.load_missing(groups, {
			dir = dir,
			is_loaded = function()
				return false
			end,
			load = function(name)
				table.insert(loaded, name)
			end,
		})
		return loaded
	end

	local groups = {
		{ plugin = "owner-a", packages = { "pkg-a1", "pkg-a2" } },
		{ plugin = "owner-b", packages = { "pkg-b1" } },
	}

	it("loads neither plugin when nothing is missing", function()
		install("pkg-a1", "pkg-a2", "pkg-b1")
		assert.are.same({}, run(groups))
	end)

	it("loads only the owner of the missing package", function()
		install("pkg-a1", "pkg-a2")
		assert.are.same({ "owner-b" }, run(groups))
		install("pkg-b1")
		vim.fn.delete(dir .. "/pkg-a2", "rf")
		assert.are.same({ "owner-a" }, run(groups))
	end)

	it("loads everything on a fresh install", function()
		assert.are.same({ "owner-a", "owner-b" }, run(groups))
	end)

	it("skips a plugin that is already loaded and does not call its hook", function()
		local hooked = false
		mm.load_missing({
			{
				plugin = "owner-a",
				packages = { "pkg-a1" },
				after = function()
					hooked = true
				end,
			},
		}, {
			dir = dir,
			is_loaded = function()
				return true
			end,
			load = function()
				error("must not load")
			end,
		})
		assert.is_false(hooked)
	end)

	it("runs the after hook once the plugin was loaded by the check", function()
		local order = {}
		mm.load_missing({
			{
				plugin = "owner-a",
				packages = { "pkg-a1" },
				after = function()
					table.insert(order, "after")
				end,
			},
		}, {
			dir = dir,
			is_loaded = function()
				return false
			end,
			load = function()
				table.insert(order, "load")
			end,
		})
		assert.are.same({ "load", "after" }, order)
	end)

	it("reports missing package names", function()
		install("pkg-a1")
		assert.are.same({ "pkg-a2" }, mm.missing({ "pkg-a1", "pkg-a2" }, dir))
	end)
end)

describe("lsp-config server -> Mason package mapping", function()
	local src = strip_comments(slurp("lua/plugins/lsp/lsp-config.lua"))

	local function ensure_installed()
		local body = src:match("ensure_installed%s*=%s*(%b{})")
		assert.is_truthy(body, "ensure_installed literal not found")
		local list = {}
		for name in body:gmatch('"([^"]+)"') do
			table.insert(list, name)
		end
		return list
	end

	local function mapping()
		local body = src:match("server_packages%s*=%s*(%b{})")
		assert.is_truthy(body, "server_packages mapping not found")
		local map = {}
		for server, pkg in body:gmatch('([%w_]+)%s*=%s*"([^"]+)"') do
			map[server] = pkg
		end
		return map
	end

	it("maps every ensure_installed server to a package", function()
		local map = mapping()
		for _, server in ipairs(ensure_installed()) do
			assert.is_truthy(map[server], server .. " has no Mason package mapping")
		end
	end)

	it("has no mapping for a server that is not in ensure_installed", function()
		local want = {}
		for _, s in ipairs(ensure_installed()) do
			want[s] = true
		end
		for server in pairs(mapping()) do
			assert.is_true(want[server] == true, server .. " is mapped but not installed")
		end
	end)
end)

describe("lazy wiring", function()
	local function find(specs, name)
		for _, s in ipairs(specs) do
			if s[1] == name then
				return s
			end
		end
	end

	local lsp = dofile("lua/plugins/lsp/lsp-config.lua")
	local tools = dofile("lua/plugins/lsp/mason-tools.lua")

	it("mason-lspconfig has no startup event and loads on its commands", function()
		local s = find(lsp, "williamboman/mason-lspconfig.nvim")
		assert.is_truthy(s)
		assert.is_nil(s.event)
		assert.is_truthy(vim.tbl_contains(s.cmd, "LspInstall"))
		assert.is_truthy(vim.tbl_contains(s.cmd, "LspUninstall"))
	end)

	it("mason-tool-installer has no startup event and loads on its commands", function()
		assert.is_nil(tools.event)
		for _, c in ipairs({
			"MasonToolsInstall",
			"MasonToolsInstallSync",
			"MasonToolsUpdate",
			"MasonToolsUpdateSync",
			"MasonToolsClean",
		}) do
			assert.is_truthy(vim.tbl_contains(tools.cmd, c), c)
		end
	end)

	it("mason.nvim still loads on VeryLazy and :Mason", function()
		local s = find(lsp, "williamboman/mason.nvim")
		assert.are.equal("VeryLazy", s.event)
		assert.are.equal("Mason", s.cmd)
	end)

	it("nvim-lspconfig keeps mason.nvim but not mason-lspconfig", function()
		local s = find(lsp, "neovim/nvim-lspconfig")
		assert.is_truthy(vim.tbl_contains(s.dependencies, "williamboman/mason.nvim"))
		assert.is_false(vim.tbl_contains(s.dependencies, "williamboman/mason-lspconfig.nvim"))
	end)

	it("keeps automatic_enable = false", function()
		local src = strip_comments(slurp("lua/plugins/lsp/lsp-config.lua"))
		assert.is_truthy(src:find("automatic_enable%s*=%s*false"))
	end)

	-- The check itself is tested above; this pins that each spec's init() hooks
	-- it to VeryLazy with its own plugin and packages. Without the hook a fresh
	-- install silently never installs anything.
	local function groups_on_very_lazy(spec)
		local saved = package.loaded["core.mason-missing"]
		local calls = {}
		package.loaded["core.mason-missing"] = {
			load_missing = function(groups)
				calls[#calls + 1] = groups
			end,
		}
		local ok, err = pcall(function()
			spec.init()
			assert.are.equal(0, #calls, "nothing runs before VeryLazy")
			vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy" })
		end)
		package.loaded["core.mason-missing"] = saved
		assert.is_true(ok, tostring(err))
		assert.are.equal(1, #calls)
		assert.are.equal(1, #calls[1])
		return calls[1][1]
	end

	it("checks the language servers on VeryLazy", function()
		local group = groups_on_very_lazy(find(lsp, "williamboman/mason-lspconfig.nvim"))
		assert.are.equal("mason-lspconfig.nvim", group.plugin)
		local got = vim.deepcopy(group.packages)
		table.sort(got)
		assert.are.same({
			"bash-language-server",
			"css-lsp",
			"html-lsp",
			"json-lsp",
			"lua-language-server",
			"pyright",
			"vtsls",
			"vue-language-server",
			"yaml-language-server",
		}, got)
	end)

	it("checks the formatters on VeryLazy and starts the install after loading", function()
		local group = groups_on_very_lazy(tools)
		assert.are.equal("mason-tool-installer.nvim", group.plugin)
		assert.are.same({ "stylua", "prettier", "eslint_d", "shfmt" }, group.packages)
		local saved = package.loaded["mason-tool-installer"]
		local runs = 0
		package.loaded["mason-tool-installer"] = {
			run_on_start = function()
				runs = runs + 1
			end,
		}
		local ok, err = pcall(group.after)
		package.loaded["mason-tool-installer"] = saved
		assert.is_true(ok, tostring(err))
		assert.are.equal(1, runs)
	end)

	it("turns off mason-tool-installer's mason-lspconfig integration (it would load the plugin)", function()
		local src = strip_comments(slurp("lua/plugins/lsp/mason-tools.lua"))
		assert.is_truthy(src:find('%["mason%-lspconfig"%]%s*=%s*false'))
	end)

	it("starts the install on a late load (run_on_start never fires after VimEnter)", function()
		local src = strip_comments(slurp("lua/plugins/lsp/mason-tools.lua"))
		assert.is_truthy(src:find("run_on_start%(%)"))
	end)
end)
