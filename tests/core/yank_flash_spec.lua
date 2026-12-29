-- Tests for lua/core/yank-flash.lua, against real yanks (no mocked events).

describe("core.yank-flash", function()
	local settings = require("core.settings")
	local yank = require("core.yank-flash")

	-- Rows (0-based) covered by the flash, in any namespace.
	local function flashed()
		local rows = {}
		for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
			if m[4].hl_group == "NvYankFlash" then
				for r = m[2], m[4].end_row or m[2] do
					rows[r] = true
				end
			end
		end
		return rows
	end

	before_each(function()
		settings.load({ file = vim.fn.tempname() })
		vim.cmd("enew!")
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three", "four" })
	end)

	it("flashes exactly the yanked lines, then clears", function()
		vim.cmd("normal! gg2yy")
		local rows = flashed()
		assert.is_true(rows[0] and rows[1])
		assert.is_nil(rows[3])
		assert.is_true(vim.wait(2000, function()
			return next(flashed()) == nil
		end, 20))
	end)

	it("does not flash a delete", function()
		vim.cmd("normal! ggdd")
		assert.is_nil(next(flashed()))
	end)

	it("is silent when the setting is off", function()
		settings.set("yank_flash", false)
		vim.cmd("normal! ggyy")
		assert.is_nil(next(flashed()))
	end)

	it("covers put where Neovim has the event (0.13+)", function()
		vim.cmd("normal! ggyy")
		vim.wait(yank.TIMEOUT + 200, function()
			return next(flashed()) == nil
		end, 20)
		vim.cmd("normal! Gp")
		assert.are.equal(vim.fn.exists("##TextPutPost") == 1, next(flashed()) ~= nil)
	end)

	it("the wash is a carbon mix, re-applied on ColorScheme", function()
		vim.api.nvim_set_hl(0, "NvYankFlash", {})
		vim.cmd.colorscheme("carbon")
		assert.is_not_nil(vim.api.nvim_get_hl(0, { name = "NvYankFlash" }).bg)
	end)
end)
