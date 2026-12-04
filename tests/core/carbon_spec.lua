-- Tests for the carbon palette + its feature flags (lua/core/carbon.lua) and
-- the colorscheme honoring them (colors/carbon.lua): the named background
-- themes, the theme/background/transparency flags (vim.g + env), and
-- :colorscheme carbon resolving through the active theme.

describe("core.carbon", function()
	local carbon = require("core.carbon")

	-- Every spec restores the flag/option state it touches.
	before_each(function()
		vim.g.nvsinner_theme = nil
		vim.g.nvsinner_background = nil
		vim.g.nvsinner_transparent = nil
		vim.env.NVSINNER_THEME = nil
		vim.env.NVSINNER_BACKGROUND = nil
		vim.env.NVSINNER_TRANSPARENT = nil
		vim.o.background = "dark"
	end)

	describe("colour math helpers", function()
		it("hex2rgb and rgb2hex round-trip", function()
			assert.are.same({ 255, 0, 16 }, carbon.hex2rgb("#ff0010"))
			assert.are.equal("#ff0010", carbon.rgb2hex({ 255, 0, 16 }))
			assert.are.equal("#0a0b0c", carbon.rgb2hex(carbon.hex2rgb("#0a0b0c")))
		end)

		it("mix blends per channel, with exact endpoints", function()
			assert.are.equal("#000000", carbon.mix("#000000", "#ffffff", 0))
			assert.are.equal("#ffffff", carbon.mix("#000000", "#ffffff", 1))
			-- 255 * 0.5 = 127.5 rounds half up to 128 (0x80).
			assert.are.equal("#808080", carbon.mix("#000000", "#ffffff", 0.5))
			assert.are.equal("#640a00", carbon.mix("#640a00", "#640a00", 0.7))
		end)
	end)

	it("resolves the carbon role table by default and a named theme via the flag", function()
		assert.are.equal("#161616", carbon.colors().base00)
		vim.g.nvsinner_theme = "nord"
		assert.are.equal("#2e3440", carbon.colors().base00)
		vim.g.nvsinner_theme = "carbon-light"
		assert.are.equal("#ffffff", carbon.colors().base00)
	end)

	it("theme(): defaults to carbon, honors vim.g/env, unknown values fall back", function()
		assert.are.equal("carbon", carbon.theme())
		vim.env.NVSINNER_THEME = "catppuccin-mocha"
		assert.are.equal("catppuccin-mocha", carbon.theme())
		-- vim.g wins over the environment; invalid values fall back to carbon.
		vim.g.nvsinner_theme = "tokyonight"
		assert.are.equal("tokyonight", carbon.theme())
		vim.g.nvsinner_theme = "solarized"
		assert.are.equal("carbon", carbon.theme())
	end)

	-- The eight invented names ("kyoto", "fjord", …) and "moon" were renamed to
	-- the schemes they port. A persisted choice, a hand-set vim.g and a launch
	-- env var may all still carry the old name, so every read resolves it.
	it("theme(): resolves the retired names to the schemes that replaced them", function()
		for old, new in pairs(carbon.theme_aliases) do
			assert.is_not_nil(carbon.themes[new], new .. " must be a registered theme")
			assert.is_nil(carbon.themes[old], old .. " must no longer be registered")
			assert.are.equal(new, carbon.resolve_theme(old))
			vim.g.nvsinner_theme = old
			assert.are.equal(new, carbon.theme(), "vim.g." .. old)
			vim.g.nvsinner_theme = nil
			vim.env.NVSINNER_THEME = old
			assert.are.equal(new, carbon.theme(), "$NVSINNER_THEME=" .. old)
			vim.env.NVSINNER_THEME = nil
		end
		assert.is_nil(carbon.resolve_theme("solarized"))
		assert.is_nil(carbon.resolve_theme(nil))
	end)

	it("theme(): honors the legacy background flag when no theme flag is set", function()
		vim.env.NVSINNER_BACKGROUND = "light"
		assert.are.equal("carbon-light", carbon.theme())
		vim.g.nvsinner_background = "dark" -- vim.g wins over the env var
		assert.are.equal("carbon", carbon.theme())
		vim.g.nvsinner_theme = "nord" -- and the theme flag wins over both
		assert.are.equal("nord", carbon.theme())
	end)

	it("every named theme fills the full role set and registers coherently", function()
		local names = {}
		for _, name in ipairs(carbon.theme_names) do
			names[name] = true
			local entry = carbon.themes[name]
			assert.is_table(entry, name)
			assert.is_truthy(entry.variant == "dark" or entry.variant == "light", name .. ".variant")
			local palette = carbon[entry.palette]
			assert.is_table(palette, name .. " must point at a role table")
			for role, value in pairs(carbon.dark) do
				assert.are.equal(type(value), type(palette[role]), name .. " missing role " .. role)
			end
			for role in pairs(palette) do
				assert.is_not_nil(carbon.dark[role], name .. " has extra role " .. role)
			end
		end
		for name in pairs(carbon.themes) do
			assert.is_true(names[name] == true, name .. " missing from theme_names")
		end
	end)

	it("background(): derives the variant from the active theme", function()
		assert.are.equal("dark", carbon.background())
		vim.g.nvsinner_theme = "carbon-light"
		assert.are.equal("light", carbon.background())
		vim.g.nvsinner_theme = "monokai"
		assert.are.equal("dark", carbon.background())
		vim.g.nvsinner_theme = nil
		vim.env.NVSINNER_BACKGROUND = "light" -- legacy flag still boots carbon-light
		assert.are.equal("light", carbon.background())
	end)

	it("transparent(): defaults to false, honors the vim.g flag and the env var", function()
		assert.is_false(carbon.transparent())
		vim.g.nvsinner_transparent = true
		assert.is_true(carbon.transparent())
		vim.g.nvsinner_transparent = nil
		vim.env.NVSINNER_TRANSPARENT = "1"
		assert.is_true(carbon.transparent())
		vim.env.NVSINNER_TRANSPARENT = "0"
		assert.is_false(carbon.transparent())
	end)

	it("colorscheme carbon paints opaque surfaces by default", function()
		vim.cmd.colorscheme("carbon")
		assert.are.equal("carbon", vim.g.colors_name)
		local normal = vim.api.nvim_get_hl(0, { name = "Normal" })
		assert.are.equal(0x161616, normal.bg)
		assert.are.equal(0x131313, vim.api.nvim_get_hl(0, { name = "NormalFloat" }).bg)
	end)

	it("colorscheme carbon drops surface backgrounds in transparent mode", function()
		vim.g.nvsinner_transparent = true
		vim.cmd.colorscheme("carbon")
		assert.is_nil(vim.api.nvim_get_hl(0, { name = "Normal" }).bg)
		assert.is_nil(vim.api.nvim_get_hl(0, { name = "NormalFloat" }).bg)
		-- Search is a modal reading surface: results and preview deliberately
		-- remain solid while the editor around them becomes transparent.
		assert.are.equal(0x131313, vim.api.nvim_get_hl(0, { name = "TelescopeResultsNormal" }).bg)
		assert.are.equal(0x0d0d0d, vim.api.nvim_get_hl(0, { name = "TelescopePreviewNormal" }).bg)
		assert.are.equal(0x0d0d0d, vim.api.nvim_get_hl(0, { name = "TelescopePreviewBorder" }).bg)
		-- Chips stay solid so the UI remains legible on any terminal bg.
		assert.are.equal(0x33b1ff, vim.api.nvim_get_hl(0, { name = "StatusTerminal" }).bg)
		-- Restore the opaque scheme for any spec running after this one.
		vim.g.nvsinner_transparent = nil
		vim.cmd.colorscheme("carbon")
	end)

	it("named themes resolve through the same colorscheme", function()
		-- One dark and one light theme per upstream family, so a palette losing
		-- its bg role fails here rather than in a screenshot.
		local expected = {
			["carbon-light"] = 0xffffff,
			tokyonight = 0x1a1b26,
			["tokyonight-day"] = 0xe1e2e7,
			["rose-pine"] = 0x191724,
			everforest = 0x2d353b,
			["everforest-light"] = 0xfdf6e3,
			nightfox = 0x192330,
			dayfox = 0xf6f2ee,
			cyberdream = 0x16181a,
			gruvbox = 0x282828,
			dracula = 0x282a36,
			kanagawa = 0x1f1f28,
			["solarized-dark"] = 0x002b36,
			["github-dark"] = 0x0d1117,
			["ayu-dark"] = 0x0b0e14,
			["catppuccin-latte"] = 0xeff1f5,
			["gruvbox-light"] = 0xfbf1c7,
			["rose-pine-dawn"] = 0xfaf4ed,
			["github-light"] = 0xffffff,
		}
		for name, bg in pairs(expected) do
			vim.g.nvsinner_theme = name
			vim.cmd.colorscheme("carbon")
			assert.are.equal(bg, vim.api.nvim_get_hl(0, { name = "Normal" }).bg, name)
		end
		vim.g.nvsinner_theme = nil
		vim.cmd.colorscheme("carbon")
	end)

	it("cursor: near-black surfaces, keywords on the blue accent and never the error red", function()
		local saved = vim.g.nvsinner_accent
		vim.g.nvsinner_accent = "blue" -- the empty pack: the theme's own accent
		vim.g.nvsinner_theme = "cursor"
		vim.cmd.colorscheme("carbon")
		local function hl(group)
			return vim.api.nvim_get_hl(0, { name = group, link = false })
		end
		assert.are.equal("dark", carbon.background())
		assert.are.equal(0x0a0a0a, hl("Normal").bg)
		assert.are.equal(0xdbdbdb, hl("Normal").fg)
		assert.are.equal(0x8fbfff, hl("Keyword").fg)
		assert.are.equal(0xad90ff, hl("String").fg)
		assert.are.equal(0xff7f7a, hl("DiagnosticError").fg)
		vim.g.nvsinner_accent = saved
		vim.g.nvsinner_theme = nil
		vim.cmd.colorscheme("carbon")
	end)

	it("cursor follows ayu-dark in the cycle, inside the dark group", function()
		local at = {}
		for i, name in ipairs(carbon.theme_names) do
			at[name] = i
		end
		assert.are.equal(at["ayu-dark"] + 1, at.cursor)
		assert.are.equal("dark", carbon.themes.cursor.variant)
	end)

	-- On a light background the fg ramp walks toward black, so base03 (muted
	-- comments) must stay LIGHTER than base04 (body text) and base05/base06
	-- darker — the inverse of the dark contract. Getting this backwards is how
	-- the old "moon" palette ended up with near-black comments shouting over
	-- the code they annotate.
	it("light themes follow the inverted foreground ramp", function()
		local function lum(hex)
			local r, g, b = hex:match("^#(%x%x)(%x%x)(%x%x)$")
			return 0.299 * tonumber(r, 16) + 0.587 * tonumber(g, 16) + 0.114 * tonumber(b, 16)
		end
		for _, name in ipairs(carbon.theme_names) do
			if carbon.themes[name].variant == "light" then
				vim.g.nvsinner_theme = name
				local c = carbon.colors()
				assert.is_true(lum(c.base03) > lum(c.base04), name .. ": comments must be lighter than body text")
				assert.is_true(lum(c.base05) < lum(c.base04), name .. ": base05 must be darker than body text")
				assert.is_true(lum(c.base06) < lum(c.base05), name .. ": base06 is the dark extreme")
				assert.is_true(lum(c.blend) < lum(c.base00), name .. ": floats stay recessed")
				assert.is_true(lum(c.shade) < lum(c.blend), name .. ": modals sit below the floats")
			end
		end
		vim.g.nvsinner_theme = nil
	end)

	-- Groups Neovim (or a plugin) ships with a hardcoded off-palette color, or
	-- with none at all. Each value below was MEASURED as wrong/absent before it
	-- was mapped, so this is the guard against drifting back to stock.
	it("claims the groups that otherwise arrive off-palette", function()
		vim.cmd.colorscheme("carbon")
		local c = carbon.colors()
		local function rgb(role)
			return tonumber(c[role]:sub(2), 16)
		end
		local function fg(group)
			return vim.api.nvim_get_hl(0, { name = group, link = false }).fg
		end
		local function bg(group)
			return vim.api.nvim_get_hl(0, { name = group, link = false }).bg
		end

		-- Shipped as Neovim's own pastels (#b3f6c0 / #8cf8f7 / #ffc0b9);
		-- @diff.plus/minus/delta default-link here, so these cover all six.
		assert.are.equal(rgb("base07"), fg("Added"))
		assert.are.equal(rgb("base09"), fg("Changed"))
		assert.are.equal(rgb("base10"), fg("Removed"))
		assert.are.equal(rgb("base07"), fg("@diff.plus"))

		-- Shipped with a gray of its own, off the monochrome ramp.
		assert.are.equal(rgb("base02"), fg("Conceal"))

		-- Undefined upstream: the active tab (visible in every diffview
		-- session) and the builtin popup's fuzzy-match run.
		assert.are.equal(rgb("base09"), bg("TabLineSel"))
		assert.is_not_nil(fg("PmenuMatch"))
		assert.is_not_nil(fg("MsgArea") or bg("MsgArea"))

		-- Plugin UIs that hardcode literal hexes rather than link.
		assert.are.equal(rgb("base09"), bg("MasonHeader"), "mason ships #DCA561")
		assert.are.equal(rgb("base09"), bg("LeapLabel"), "leap ships #ffaf3f")

		-- The graded heading ramp must match what the reading view paints, so a
		-- markdown buffer looks the same with core/markdown.lua on or off.
		local reader = { base10 = 1, base09 = 2, base12 = 3, base14 = 4, base08 = 5, base07 = 6 }
		for role, level in pairs(reader) do
			assert.are.equal(rgb(role), fg("@markup.heading." .. level), "heading level " .. level)
		end
	end)
end)
