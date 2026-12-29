-- The wiring between noice.nvim and core/toast: noice's "notify" view finds its
-- renderer with `require("notify")`, and that name must answer with core/toast
-- unless the nvim-notify tombstone was re-enabled. noice itself is stubbed; the
-- real plugin is not on the test runtimepath.

describe("noice → core/toast wiring", function()
	local captured

	local function run(plugins)
		package.loaded["notify"], package.preload["notify"] = nil, nil
		package.loaded["lazy.core.config"] = { plugins = plugins }
		package.loaded["noice"] = {
			setup = function(opts)
				captured = opts
			end,
		}
		dofile("lua/plugins/ui/noice.lua").config()
	end

	after_each(function()
		package.loaded["notify"], package.preload["notify"] = nil, nil
		package.loaded["lazy.core.config"], package.loaded["noice"] = nil, nil
	end)

	it("serves core/toast as `notify`, with the calls noice's backend makes", function()
		run({})
		local notify = require("notify")
		assert.are.equal(require("core.toast"), notify)
		assert.is_function(notify.notify)
		assert.is_function(notify.dismiss)
		assert.is_not_nil(notify("x", "info", {}).id)
	end)

	it("steps aside when the real nvim-notify is enabled again", function()
		run({ ["nvim-notify"] = {} })
		assert.is_nil(package.preload["notify"])
	end)

	it("keeps noice out of vim.notify (FA-14)", function()
		run({})
		assert.is_false(captured.notify.enabled)
	end)

	it("does not list the tombstoned plugin as a dependency", function()
		for _, dep in ipairs(dofile("lua/plugins/ui/noice.lua").dependencies) do
			assert.is_nil(tostring(type(dep) == "table" and dep[1] or dep):find("nvim%-notify"))
		end
	end)
end)
