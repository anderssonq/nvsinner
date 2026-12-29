-- ─── Yank flash ──────────────────────────────────────────────────────────────
-- A short accent wash over the text an operator just yanked, so `yy` / `yap`
-- visibly confirm WHAT they took. On Neovim 0.13+ a put (`p` / `P`) flashes
-- too: vim.hl.hl_op() and TextPutPost arrived there, and vim.hl.on_yank() is
-- deprecated. This is feedback, not decoration: one highlight that is set and
-- cleared once, so the `animations` setting does not gate it.
-- Gated live on the `yank_flash` setting (:NvSinnerMenu → "Yank flash").
-- Required from init.lua (core).

local M = {}

M.TIMEOUT = 180 -- ms on screen: long enough to read the shape, gone before the next key
M.WASH = 0.38 -- how much accent goes into the editor background

local function apply_hl()
	local carbon = require("core.carbon")
	local c = carbon.colors()
	vim.api.nvim_set_hl(0, "NvYankFlash", { bg = carbon.mix(c.base00, c.base09, M.WASH) })
end

function M.flash()
	if require("core.settings").get("yank_flash") == false then
		return
	end
	local flash = vim.hl.hl_op or vim.hl.on_yank
	flash({ higroup = "NvYankFlash", timeout = M.TIMEOUT })
end

apply_hl()
local grp = vim.api.nvim_create_augroup("nv_yank_flash", { clear = true })
vim.api.nvim_create_autocmd("ColorScheme", { group = grp, pattern = "*", callback = apply_hl })
local events = { "TextYankPost" }
if vim.fn.exists("##TextPutPost") == 1 then
	events[#events + 1] = "TextPutPost"
end
vim.api.nvim_create_autocmd(events, { group = grp, callback = M.flash })

return M
