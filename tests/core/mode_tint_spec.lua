-- Tests for lua/core/mode-tint.lua: the current line takes the mode's accent.

describe("core.mode-tint", function()
	vim.g.nvsinner_theme = "carbon"
	local settings = require("core.settings")
	require("core.ui-touch")
	local tint = require("core.mode-tint")
	local carbon = require("core.carbon")

	local function hex(name, attr)
		local v = vim.api.nvim_get_hl(0, { name = name })[attr]
		return v and string.format("#%06x", v)
	end
	local function wash(role)
		local c = carbon.colors()
		return carbon.mix(c.base00, c[role], tint.WASH)
	end

	before_each(function()
		settings.load({ file = vim.fn.tempname() })
		vim.cmd("enew!")
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two" })
		tint.set_enabled(true)
	end)
	after_each(function()
		vim.api.nvim_feedkeys(vim.keycode("<C-\\><C-n>"), "nx", false)
	end)

	it("paints Normal with the identity accent", function()
		assert.are.equal(wash("base09"), hex("CursorLine", "bg"))
		assert.are.equal(carbon.colors().base09, hex("CursorLineNr", "fg"))
	end)

	it("follows a real mode change into Visual and back", function()
		local seen
		vim.keymap.set("x", "<Plug>(probe)", function()
			seen = hex("CursorLine", "bg")
		end)
		vim.api.nvim_feedkeys(vim.keycode("V<Plug>(probe)<Esc>"), "mx", false)
		vim.keymap.del("x", "<Plug>(probe)")
		assert.are.equal(wash("base14"), seen)
		assert.are.equal(wash("base09"), hex("CursorLine", "bg"))
	end)

	it("follows a real Insert session", function()
		local seen
		vim.keymap.set("i", "<Plug>(probe)", function()
			seen = hex("CursorLineNr", "fg")
		end)
		vim.api.nvim_feedkeys(vim.keycode("i<Plug>(probe)<Esc>"), "mx", false)
		vim.keymap.del("i", "<Plug>(probe)")
		assert.are.equal(carbon.colors().base12, seen)
	end)

	it("ignores the mode of special buffers, so a prompt never tints the code pane", function()
		vim.bo.buftype = "nofile"
		vim.cmd("normal! V")
		assert.are.equal("normal", tint.kind())
	end)

	it("survives a colorscheme reload (ui-touch also writes CursorLine)", function()
		vim.cmd.colorscheme("carbon")
		assert.are.equal(wash("base09"), hex("CursorLine", "bg"))
	end)

	it("off restores the stock groups and stays off", function()
		settings.set("mode_tint", false)
		assert.are.equal(carbon.colors().base01, hex("CursorLine", "bg"))
		vim.api.nvim_exec_autocmds("ModeChanged", {})
		assert.are.equal(carbon.colors().base01, hex("CursorLine", "bg"))
		settings.set("mode_tint", true)
		assert.are.equal(wash("base09"), hex("CursorLine", "bg"))
	end)
end)
