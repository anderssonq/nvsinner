-- ─── Mode tint ───────────────────────────────────────────────────────────────
-- The current line and its number take the colour of the mode, from the same
-- mode → accent map the statusline chip uses (carbon.mode_accents), so the mode
-- is readable at the cursor and not only at the bottom of the screen.
--
-- It recolours two highlight groups (CursorLine, CursorLineNr) on ModeChanged
-- and only when the accent really changes, so typing costs nothing. ui-touch
-- keeps deciding WHICH window has a cursorline; this only decides its colour.
--
-- Only normal file buffers drive it: a prompt (telescope) or a terminal enters
-- Insert/Terminal mode while a code pane is still visible behind it, and that
-- pane is not the one in that mode, so everything else counts as Normal.
-- Gated on the `mode_tint` setting (:NvSinnerMenu → "Mode tint"); off restores
-- the stock groups. Required from init.lua AFTER core.ui-touch: both write
-- CursorLine on ColorScheme and this one must run last.

local M = {}

M.WASH = 0.17 -- accent mixed into the editor background: a tint, not a bar

-- First byte of mode() → key of carbon.mode_accents. Select mode reads as Visual.
local KIND = {
	i = "insert",
	R = "replace",
	c = "command",
	v = "visual",
	V = "visual",
	["\22"] = "visual",
	s = "visual",
	S = "visual",
	["\19"] = "visual",
}

local applied -- the kind currently painted, nil = repaint on the next update

--- The mode kind for the current window (a key of carbon.mode_accents).
function M.kind()
	if vim.bo.buftype ~= "" then
		return "normal"
	end
	return KIND[vim.fn.mode(1):sub(1, 1)] or "normal"
end

local function paint(kind)
	local carbon = require("core.carbon")
	local c = carbon.colors()
	if kind then
		local accent = c[carbon.mode_accents[kind]]
		vim.api.nvim_set_hl(0, "CursorLine", { bg = carbon.mix(c.base00, accent, M.WASH) })
		vim.api.nvim_set_hl(0, "CursorLineNr", { fg = accent, bold = true })
	else -- the stock carbon groups (colors/carbon.lua)
		vim.api.nvim_set_hl(0, "CursorLine", { bg = c.base01 })
		vim.api.nvim_set_hl(0, "CursorLineNr", { fg = c.base04 })
	end
end

function M.update()
	if require("core.settings").get("mode_tint") == false then
		return
	end
	local kind = M.kind()
	if kind ~= applied then
		applied = kind
		paint(kind)
	end
end

--- Applied live by core/settings.
function M.set_enabled(on)
	applied = nil
	if on then
		M.update()
	else
		paint(nil)
	end
end

local grp = vim.api.nvim_create_augroup("nv_mode_tint", { clear = true })
vim.api.nvim_create_autocmd({ "ModeChanged", "WinEnter", "BufEnter" }, { group = grp, callback = M.update })
vim.api.nvim_create_autocmd("ColorScheme", {
	group = grp,
	pattern = "*",
	callback = function()
		applied = nil
		M.update()
	end,
})
M.update()

return M
