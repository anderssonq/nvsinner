-- Page scrolling. neoscroll's ctrl_u/ctrl_d helpers travel `&scroll` lines —
-- half a window, ~28 on a full-height split — which reads as a teleport
-- rather than a page, especially since <S-Down>/<S-Up> (Vim builtins for
-- CTRL-F/CTRL-B) already own the full-window jump. These keys are the gentle
-- step between "one line" and "one screen".
--
-- The distance is a *fraction* of the window, not a line count: neoscroll.scroll
-- treats a float as a window fraction, so the step stays proportional in a tall
-- editor and a short split alike.
local STEP = 0.25
-- A file list is scanned row by row, so a page there should keep more context
-- on screen than a page of code does.
local STEP_BY_FILETYPE = { ["neo-tree"] = 0.15 }

-- One definition of each mapping: lazy.nvim `keys` entries carry the functions,
-- so the plugin loads on the first <PageUp>/<PageDown> and lazy replays that
-- press into the mapping it sets from the entry (the plugin defines none here).
--
-- neoscroll.setup() is deliberately NEVER called (an `opts` or `config` here
-- would make lazy call it): setup() installs the default <C-d>/<C-u>/<C-f>/zz…
-- maps. neoscroll.scroll() needs no setup — require("neoscroll") seeds its
-- config.opts from default_options at load time.
--
-- Note on where the cursor lands: `scrolloff` (6, core/options.lua) makes
-- neoscroll pin the cursor to window row scrolloff+1 for the whole animation,
-- so the first press off the top of a buffer settles it there and every later
-- press holds that row. That settle is scrolloff's doing, not the step size.

-- Filetype-aware: neo-tree binds nothing to <PageUp>/<PageDown> (its stock
-- <C-f>/<C-b> scroll the *preview* window), so a table lookup here beats a
-- buffer-local override.
local function page(direction)
	return function()
		local step = STEP_BY_FILETYPE[vim.bo.filetype] or STEP
		-- duration stays short on purpose: neoscroll emits one WinScrolled per
		-- animation frame, and colorizer/todo/markdown/indent/ui-touch all
		-- debounce on that event.
		require("neoscroll").scroll(direction * step, { move_cursor = true, duration = 10 })
	end
end

local modes = { "n", "v", "x" }

return {
	"karb94/neoscroll.nvim",
	keys = {
		{ "<PageUp>", page(-1), mode = modes, desc = "Scroll up (quarter window)" },
		{ "<PageDown>", page(1), mode = modes, desc = "Scroll down (quarter window)" },
	},
}
