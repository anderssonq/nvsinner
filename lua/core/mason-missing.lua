-- Missing-package check for the lazy Mason helper plugins (native).
--
-- mason-lspconfig.nvim and mason-tool-installer.nvim only exist to install
-- packages. When every package they own is already on disk they have nothing
-- to do, so they have no startup event: after VeryLazy a file stat per package
-- decides whether to load each one. Required on demand by the lsp specs, NOT
-- from init.lua.

local M = {}

---Directory Mason installs packages into (mason.nvim's default root).
---@return string
function M.packages_dir()
	return vim.fs.joinpath(vim.fn.stdpath("data"), "mason", "packages")
end

---@param packages string[] Mason package names
---@param dir? string packages directory (default: Mason's)
---@return string[] the packages with no directory on disk
function M.missing(packages, dir)
	dir = dir or M.packages_dir()
	local out = {}
	for _, pkg in ipairs(packages) do
		if not vim.uv.fs_stat(vim.fs.joinpath(dir, pkg)) then
			table.insert(out, pkg)
		end
	end
	return out
end

---Load each group's plugin only if at least one of its own packages is missing.
---@param groups { plugin: string, packages: string[], after?: fun() }[]
---  `after` runs once, only when this check performed the load.
---@param opts? { dir?: string, load?: fun(name: string), is_loaded?: fun(name: string): boolean }
function M.load_missing(groups, opts)
	opts = opts or {}
	local load = opts.load or function(name)
		require("lazy").load({ plugins = { name } })
	end
	local is_loaded = opts.is_loaded
		or function(name)
			local plugin = require("lazy.core.config").plugins[name]
			return plugin ~= nil and plugin._.loaded ~= nil
		end
	for _, group in ipairs(groups) do
		if #M.missing(group.packages, opts.dir) > 0 and not is_loaded(group.plugin) then
			load(group.plugin)
			if group.after then
				group.after()
			end
		end
	end
end

return M
