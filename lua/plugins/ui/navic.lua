-- LSP symbol context for barbecue's breadcrumbs (lua/plugins/ui/barbacue.lua).
--
-- DISABLED: replaced, together with barbecue, by lua/core/breadcrumbs.lua.
-- It needs its own tombstone, although barbecue lists it as a dependency: lazy
-- forgets the dependencies of a disabled spec, and on its next lockfile write
-- drops every entry that is neither active nor explicitly disabled. Without
-- this file the pin would vanish and a revert would land on upstream HEAD.
return {
	"SmiteshP/nvim-navic",
	enabled = false,
}
