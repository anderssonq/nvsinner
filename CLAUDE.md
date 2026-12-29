# CLAUDE.md

Guidance for Claude Code (and other agents) working in this repository.

## What this is

A personal Neovim configuration managed with **lazy.nvim**, extended into a
Cursor-like AI terminal IDE. Target editor: **Neovim 0.12+** (hard requirement —
the floor moved up from 0.11 after v1.9.1, for 0.12's bundled packages and the
nvim-treesitter `main` migration path; `lua/core/health.lua` is the one gate
that enforces it). There are no in-editor AI plugins — AI is used by running a
CLI agent (e.g. `claude`) in a toggleterm terminal column.

It ships as the **NvSinner** distribution: it runs under its own
`NVIM_APPNAME=nvsinner` (config `~/.config/nvsinner`, isolated
data/state/cache), so it coexists with any other `~/.config/nvim`. On the dev
machine `~/.config/nvsinner` is a **symlink** to this repo (`~/.config/nvim`),
so both `nvim` and `nvsinner` load the same files.

This repo is already installed and running. For a from-scratch install (system
prerequisites, plugin bootstrap, fonts, AI CLI) and the `install.sh` /
`uninstall.sh` anatomy, see [docs/installation.md](docs/installation.md).

## Layout

```
init.lua                     Bootstraps lazy.nvim, requires lua/core/*, imports the plugin folders
colors/carbon.lua            The "carbon" colorscheme (oxocarbon/IBM Carbon port, self-contained)
lua/core/options.lua         Leaders + core vim options (required FIRST, before lazy)
lua/core/project.lua         Project name (cwd's root folder) behind 'titlestring' + the lualine component (native)
lua/core/statusmark.lua      Subtle shimmer over the whole statusline (lualine fmt → %{%…%} segment expressions, one band per sweep; only with the `animations` setting on) + the centered "‹ NvSinner ▏<project> ›" mark; click → :NvSinnerHelp. Loaded by lualine.lua, NOT init.lua (native)
lua/core/settings.lua        Persistent :NvSinnerMenu settings (JSON in settings/) — seeds the carbon flags at boot (native)
lua/core/menu.lua            :NvSinnerMenu — Mason-style settings modal over core/settings (native)
lua/core/prompts.lua         :NvSinnerPrompts — prompt-library modal over settings/prompts.json → OS clipboard (native)
lua/core/help.lua            :NvSinnerHelp — command palette listing every NvSinner command; pick one to run it (native)
lua/core/symbols.lua         :NvSinnerSymbols / <leader>cs — LSP document-symbols modal; pick a symbol to jump to it (native)
lua/core/replace.lua         :NvSinnerReplace / <leader>rw — word replace modal: this file, confirm each, cgn one-by-one, or project-wide via ripgrep + :cfdo (native)
lua/core/backdrop.lua        Dimming backdrop + interaction guard behind the NvSinner modals (full-screen winblend float that swallows mouse events, WinEnter focus trap, auto-closes with the modal) (native)
settings/prompts.json        The prompt library (committed, user-editable); settings/ also holds the gitignored :NvSinnerMenu cache
lua/core/carbon.lua          Carbon base16 role palette + background themes + accent packs — the ONE source of truth for every color
lua/core/debounce.lua        Per-buffer debounced callback (timer map, re-arm, BufWipeout cleanup) shared by colorizer/todo/markdown; required on demand, not from init.lua (native)
lua/core/keymaps.lua         Global keymaps: save/undo/redo, folds, split-resize, buffers
lua/core/autoreload.lua      AI-workflow: disk auto-reload + terminal auto-insert on focus
lua/core/ai-edits.lua        Underlines AI-written lines after a disk reload, until the user takes over (native)
lua/core/ui-touch.lua        Active-window border/glow + mouse-hover docs (native)
lua/core/copy-on-select.lua  herdr-style copy on select: a mouse drag/double/triple-click selection is copied to `+` on release, selection kept; observed via vim.on_key, never a mapping; gated on the `copy_on_select` setting (native)
lua/core/neotree-hover.lua   Mouse-hover row wash on neo-tree rows, driven from ui-touch's <MouseMove> (native)
lua/core/filebadge.lua       File badge in the winbar: focus dot + filename; core/breadcrumbs.lua appends it on code windows, hosts the markdown "Open view" chip (native, replaces incline)
lua/core/breadcrumbs.lua     Breadcrumb winbar on code windows: dirs > file > LSP symbols + the filebadge; click a crumb or :NvSinnerCrumbs → sibling dropdown (native, replaces barbecue.nvim + nvim-navic)
lua/core/toast.lua           Owns vim.notify: stacked top-right toasts, in-place progress bars (opts.id/percent + the Progress event), bounded :NvSinnerToasts history; also served as require("notify") to noice (native, replaces nvim-notify)
lua/core/dashboard.lua       Start screen: logo + buttons, "Resume" (cwd session, recent files on 1-5), live AI columns; :NvSinnerDashboard (native, replaces alpha-nvim)
lua/core/mode-tint.lua       Current line + its number take the mode's accent (carbon.mode_accents, shared with lualine); `mode_tint` setting (native)
lua/core/yank-flash.lua      Brief accent wash over yanked text, and over put text on 0.13+; `yank_flash` setting (native)
lua/core/ai-activity.lua     Agent/terminal activity spinner in the terminal winbar (native)
lua/core/ai-sessions.lua     AI session registry + send-to-AI bridge (native)
lua/core/ai-ask.lua          :NvSinnerAskAI + visual <leader>x — Ask-AI action modal over the selection (native)
lua/core/ai-complete.lua     Inline AI completion (ghost text), manual insert <C-l> / :NvSinnerComplete trigger; curl→OpenCode Zen ONLY (default minimax-m2.5), $OPENCODE_API_KEY from env (native)
lua/core/agents.lua          :NvSinnerAgents / <leader>xa — agent cockpit: every AI column with its status (ai-activity + per-CLI screen signatures), a live chat preview, focus + close (native)
bin/nvsinner-herdr           Agent-to-agent bridge: columns ↔ columns ↔ herdr agents (peers/prompt/send/wait/read/status over Neovim's RPC socket + herdr; --skill)
lua/core/herdr.lua           Reports the AI columns' working/blocked/idle state to herdr — a `herdr server` over its unix-socket JSON API (one rolled-up agent per pane), or the Herdr desktop app's herdr-core (`hc`) via OSC 7501 (the rollup plus one record per column); a total no-op unless one of them owns this terminal (native)
lua/core/ia.lua              :NvSinnerIA — AI hub modal (completion on/off, model picker over the verified-safe Go models, Ask-AI, prompts); listed as the single AI row in :NvSinnerHelp (native)
lua/core/update.lua          :NvSinnerUpdate — git pull + Lazy restore + checkhealth (native)
lua/core/sync.lua            :NvSinnerSync — opt-in Lazy sync + Mason package updates (native)
lua/core/version.lua         Version state: current/display access + once-per-session async remote check against raw main (dashboard footer update prompt, :NvSinnerHelp title) (native)
lua/core/health.lua          Missing/incompatible-tool detection: :checkhealth nvsinner + one-time first-run toast (native)
lua/core/image-open.lua      Open image files: painted inline in the buffer as `▄` half-blocks (macOS sips → BMP → wallpaper pipeline), metadata header; placeholder + Quick Look fallback; `image_preview` setting (native)
lua/core/git-blame.lua       Inline git blame for the cursor line, async porcelain → eol virt_text (native, replaces git-blame.nvim)
lua/core/illuminate.lua      Symbol-occurrence underline: LSP document_highlight + visible-range fallback (native, replaces vim-illuminate)
lua/core/sessions.lua        :mksession sessions per cwd — :NvSinnerSession*, <leader>Sc/Sl/SQ (native, replaces persistence.nvim)
lua/core/indent.lua          Current-scope indent guide: decoration-provider overlay (native, replaces indentmini.nvim)
lua/core/colorizer.lua       #hex color chips on the visible range (native, replaces nvim-colorizer)
lua/core/todo.lua            TODO:/FIXME:… keyword chips on the visible range (native, replaces todo-comments.nvim)
lua/core/window-picker.lua   Letter-overlay window picker + `editable_win(tab)` (which window a file may be `:edit`ed into); serves require("window-picker") for neo-tree (native, replaces nvim-window-picker)
lua/core/ts-compat.lua       Re-registers nvim-treesitter's query directives for Neovim 0.12's list-valued `match[id]` — the compensating control for the `branch = "master"` pin; called from that spec's config(), NOT init.lua (native)
lua/core/mouse.lua           `clicked_line(winid, mp)` — the missed-row guard behind click-to-open in every explorer (neo-tree + diffview's file panels); pure library, required on demand, not from init.lua (native)
lua/core/markdown.lua        Markdown reading view: heading bars, bullets, checkboxes, quote/fence/rule styling on the visible range (native, replaces render-markdown.nvim)
lua/core/minimap.lua         :NvSinnerMinimap / <leader>xn — braille code minimap: non-focusable float on the focused window's right edge, click/drag to jump (native)
lua/core/slide.lua           Panel slide-in: neo-tree / AI column / <leader>t terminal grow from the edge to their size (80 ms eased, one uv timer), mini.animate stands down meanwhile; OFF by default (the `animations` setting → vim.g.minianimate_disable) and headless. Required on demand by those open paths, NOT init.lua (native)
lua/core/font.lua            Font, italic font and cursor trail behind their :NvSinnerMenu rows: Ghostty via the NvSinner-owned include file ~/.config/ghostty/nvsinner-font + async `osascript` reload_config, Neovide via `guifont` (family only), notice elsewhere; required on demand by core/settings, NOT init.lua (native)
lua/core/wallpaper.lua       Dashboard wallpaper: one shipped PPM (assets/wallpapers/angel.ppm) decoded + resampled in pure Lua and painted as extmarks BEHIND the start screen; black = transparent; static unless the `animations` setting is on; on by default, on/off only (:NvSinnerWallpaper, :NvSinnerMenu) (native, no deps)
lua/nvsinner/init.lua        Distro metadata — `require("nvsinner").version`, the single semver source of truth (surfaced by :NvSinnerHelp + the dashboard footer; fetched raw from `main` by core/version.lua — its one-line shape is load-bearing)
lua/nvsinner/health.lua      Thin provider so :checkhealth nvsinner resolves (delegates to core.health)
lua/plugins/<category>/<name>.lua   One plugin (or small related group) per file; each returns a lazy spec
```

`init.lua` requires the `lua/core/*` modules (options first, so the leaders are
set before lazy reads any `keys` spec) and then calls `lazy.setup`.

Plugin specs are grouped into **category subfolders** under `lua/plugins/`:

| Folder | What lives there |
|--------|------------------|
| `ui/` | theme, statusline/chrome, notifications, animations, cursor/symbol highlighting, which-key |
| `lsp/` | language servers, completion, formatting, diagnostics UI, neoconf |
| `git/` | diffview, git-blame, gitsigns |
| `editor/` | text editing & syntax: autopairs, comment, surround, todo-comments, treesitter |
| `navigation/` | telescope, neo-tree, window-picker, leap |
| `terminal/` | toggleterm (AI columns + terminals), persistence (sessions) |

**lazy.nvim's `import` does NOT recurse into subfolders**, so `init.lua` imports
each category explicitly: one `{ import = "plugins.<category>" }` per folder
above. **When you add a new category folder, add a matching `{ import = ... }`
line to `init.lua`** or its files will silently never load.

## Conventions (follow these when editing)

- **All Lua, no Vimscript** (the one `vim.cmd([[ ... ]])` options block in
  `core/options.lua` is the only exception and should not grow).
- **Comments in English.**
- **All markdown files (.md) in English** — including README, CLAUDE.md,
  NVSINNER.md, etc. This keeps documentation accessible and maintains a single
  language standard across the project.
- **One plugin per file** in the appropriate `lua/plugins/<category>/` folder,
  returning either a spec table or a list of spec tables. New files in an
  existing category folder are picked up automatically; a brand-new category
  folder needs its own `{ import = "plugins.<category>" }` line in `init.lua`
  (see *Layout*).
- **Lazy-load** new plugins via `event` / `cmd` / `keys` / `ft` whenever
  possible (keep startup cost ~zero). Things that must theme the UI at startup
  use `lazy = false, priority = 1000` (see `theme.lua`).
- `<leader>` is **Space**, `<localleader>` is `\`.
- To disable a plugin without deleting it, add `enabled = false` to its spec.

## Non-negotiables (one line each — full rationale in the nested CLAUDE.md files)

- **lazy.nvim `import` does not recurse** — every new `lua/plugins/` category
  folder needs its own import line in `init.lua`.
- **Updates use `Lazy restore`, never `sync`** — `lazy-lock.json` is the tested
  set; `:NvSinnerSync` is the only opt-in "float to latest" path and rewrites
  the lockfile (retest + commit it).
- **nvim-treesitter pins `branch = "master"`, and `lua/core/ts-compat.lua` is
  part of that pin** — `main` is a full rewrite needing the tree-sitter CLI
  (incident FA-24). The pin freezes a plugin that predates Neovim 0.12's query
  API, so the shim re-registers its query directives for 0.12's list-valued
  `match[id]`. Remove one and you must remove the other.
- **Never reintroduce `require("lspconfig").<server>.setup()`** — this config
  uses the Neovim 0.11 native `vim.lsp.config` / `vim.lsp.enable` API.
- **LSP semantic tokens stay disabled** — treesitter is the single source of
  syntax colour (`on_attach` nils `semanticTokensProvider`).
- **noice's LSP hover/signature stay off** — pending their own evaluation, NOT
  because of the old "0.12.x markdown TS crash" (that was nvim-treesitter's
  frozen master, fixed in `lua/core/ts-compat.lua`). `K` keeps the native
  handler until someone flips them with evidence.
- **Never hardcode hex colors** — every color is a role from
  `lua/core/carbon.lua` (the single palette source of truth).
- **No in-editor AI _plugin_** — the agentic AI is a CLI in the toggleterm
  column; the config never reads `ANTHROPIC_API_KEY`. The one native in-editor
  AI is `lua/core/ai-complete.lua`'s opt-in inline completion, which supports
  **OpenCode Zen exclusively** and reads `$OPENCODE_API_KEY` from the env at
  request time (never a plugin, never a stored key) — see `lua/core/CLAUDE.md`.
- **The send-to-AI bridge never auto-submits** — payloads land in the CLI input
  for review (no trailing `\r`). The ONE exception is the agent-to-agent
  `prompt` verb (`bin/nvsinner-herdr prompt`, `M.remote` action `prompt` in
  `lua/core/herdr.lua`): an agent asking another has no human to press Enter.
- **Auto-reload means disk wins** — unsaved in-Vim edits to a buffer the AI
  changes are discarded (intended viewer-style workflow).
- **toggleterm keeps `persist_mode = false`** — its `true` default restores the
  mode snapshotted on `WinLeave` via a scheduled `stopinsert` that beats
  `core/autoreload.lua`'s synchronous `startinsert`, so a single `<Esc>` made
  every later focus of that column need an `i`. `core/autoreload.lua` is the one
  authority on terminal focus mode.
- **Don't enable gitsigns `current_line_blame`** — inline blame is
  `lua/core/git-blame.lua`'s job (git-blame.nvim has been a disabled tombstone
  since Wave 1); gitsigns owns the popup.
- **`<leader>gd` / `<leader>gH` must never be bare `Diffview*` commands** —
  neither dedupes, so every press stacked another tab; they go through
  `open_diff()` / `open_repo_history()`, which reuse the view already open.
  `<leader>gh` stays unguarded on purpose: two files are two histories.
- **`gf` is the only way out of a diff view** — `<leader>go` was retired, and its
  one load-bearing behaviour (pre-positioning the target tab's editable window)
  moved onto `gf`. Don't add a second exit key.
- **mini.animate scroll stays off** — smooth scrolling is neoscroll's job;
  never enable both.
- **The herdr bridge is push-only and one-request-per-connection** —
  `lua/core/herdr.lua` subscribes to `User NvSinnerAgentState` (never polls
  terminal buffers), and every API call opens its own socket: a second frame on
  the same connection is accepted and silently dropped. Its one timer is a
  coalescer armed by an event, never a free-running poller.

## Key subsystems — where the full contracts live

Detailed per-subsystem docs sit in nested CLAUDE.md files, loaded automatically
when you work under that directory. Read them before editing there:

| Area | Contract file |
|------|---------------|
| Native core modules (AI bridge/ask, carbon theme, settings/menu, prompts, help, symbols/backdrop, ui-touch, filebadge, ai-activity, autoreload/ai-edits, update/sync/health, image-open, markdown reading view) | `lua/core/CLAUDE.md` |
| UI chrome (theme.lua, lualine, render-markdown, noice, mini.animate, scrollbar, which-key, illuminate, cursorline) | `lua/plugins/ui/CLAUDE.md` |
| LSP / completion / formatting / diagnostics | `lua/plugins/lsp/CLAUDE.md` |
| Terminals: toggleterm AI columns, CLI picker, reserved ids, persistence | `lua/plugins/terminal/CLAUDE.md` |
| Git: gitsigns / git-blame / diffview ownership | `lua/plugins/git/CLAUDE.md` |
| Editor plugins + the treesitter branch pin | `lua/plugins/editor/CLAUDE.md` |
| Navigation: telescope, neo-tree (`tree_side`), leap | `lua/plugins/navigation/CLAUDE.md` |
| Colorscheme file | `colors/CLAUDE.md` |
| Test suite: spec inventory + conventions | `tests/CLAUDE.md` |
| Installation runbook, install/uninstall scripts, update + troubleshooting | `docs/installation.md` |
| User reference: keybindings · settings & theming · AI workflow (the README is a short landing that links here) | `docs/keybindings.md` · `docs/settings.md` · `docs/ai-workflow.md` |
| Release flow: semver source, update check, cutting a release | `docs/releasing.md` |

AI summary (details in `lua/core/CLAUDE.md` + `lua/plugins/terminal/CLAUDE.md`):
there is no in-editor AI plugin — a CLI agent runs in a persistent vertical
toggleterm column (`<leader>j`, sessions 2–9 via `<leader>j2`…); editor context
is piped in via the send-to-AI bridge (`<leader>as`/`ab`/`ad`, visual
`<leader>x` Ask-AI modal) and buffers auto-reload when the CLI edits files on
disk. `<leader>jx<N>` focuses (or opens) a session with the CLI input primed
with `@`-mentions of every file buffer visible in a window (not the
merely-listed ones). Toggling hides without killing;
`<leader>jh` hides every open AI column at once (CLIs keep running);
`<leader>jc` / `:NvSinnerAIClear` clears a session for good (kills the CLI,
forgets the chosen agent) so the next open re-runs the CLI picker.
`:NvSinnerAgents` / `<leader>xa` is the cockpit over all of it: every column
with its status, a live preview of its chat, and focus/close from the list.

## Keymaps

The full keybindings reference lives in **[docs/keybindings.md](docs/keybindings.md)**
— check it before adding a map. Leader namespaces (leader = Space):

- `a` ai (send-to-AI bridge) · `c` code · `g` git (diffview; `gd` = the diff, in
  **at most one tab** — pressed again it returns to the view already open;
  `gi` = into the diff for the current file at the current line, and inside the
  view a diff ⇄ file-list toggle; diffview's own `gf` is the exit, leaving the
  tab standing; `ga` = agent mode, the diff beside the AI column; plus
  gitsigns' `gu` = the unified inline diff) · `h` hunks
  (gitsigns) · `j` ai sessions (toggleterm columns; `jx<N>` = focus-or-open
  primed with `@`-mentions of the visible buffers) · `l` lsp · `r` replace
  (`rn` = LSP rename symbol; `rw` = the word-replace modal, n + visual) ·
  `s` search (telescope) · `S` session (persistence) · `t` terminals ·
  `x` trouble + NvSinner shortcuts (normal; `xa` = the agent cockpit) /
  Ask-AI modal (visual)
- `<leader>zl` toggles **LSP structural folding** per window
  (`vim.lsp.foldexpr`, 0.12). Deliberately NOT a default: `'foldmethod'` is
  exclusive, so `expr` makes `:fold` raise E350 and silently breaks
  `<leader>zf`. Pinned by `tests/plugins/lsp_capabilities_spec.lua`.
- `u` is the one standalone leaf: `<leader>u` = `:Undotree`, Neovim 0.12's
  bundled undo-history browser (`packadd`-ed on first press, so startup is
  untouched). Keep it a leaf — nothing else may start with `u`, or the bare
  press starts paying a `timeoutlen` wait. `<leader>xu` is `:NvSinnerUpdate`,
  which is why undo history is deliberately NOT in the `x` namespace.
- `<leader>t`, `<leader>j`, and `<leader>jx` are prefixes of their numbered
  variants, and `<leader>f` is a prefix of `<leader>fb`, so a bare press waits
  one `timeoutlen` before falling back. That wait is **300 ms** (set in
  `lua/core/options.lua`, tunable in `:NvSinnerMenu` → "Key timeout"), not
  Neovim's 1000 ms default — the numbered maps stay, the wait got calibrated.
- **No `jk` escape in terminal mode** — it made every literal `j` typed into a
  CLI a prefix, holding the keystroke back one `timeoutlen`. `<Esc>` is the
  terminal-normal-mode escape; don't reintroduce `jk`.
- Neovim 0.11 builtins are documented, not remapped: `grn` / `grr` / `gri` /
  `gO` / `]d` / `[d`.

## Validating changes

```bash
# Syntax-check a single file (no network):
nvim --headless -c "lua assert(loadfile('lua/plugins/<category>/<file>.lua'))" -c "qa"

# Install/build plugins (restore = the pinned set; never `sync` here, which
# floats to latest and rewrites lazy-lock.json):
nvim --headless "+Lazy! restore" +qa

# Boot config and surface startup errors:
nvim --headless -c "lua vim.defer_fn(function() vim.cmd('messages'); vim.cmd('qa') end, 300)"
```

Also useful interactively: `:Lazy`, `:checkhealth`, `:Mason`.

**What runs automatically.** `.github/workflows/ci.yml` re-runs the boot check
and `make test` on every pull request and every push to `main`, on a clean
machine against the pinned `lazy-lock.json`. It has two blocking jobs: `lint`
(`stylua --check`, then `selene` with `selene.toml` + the `vim.yml` std; errors
fail it, warnings do not) and `test` (`make test` on Linux on the declared floor
and `stable`, a lockfile drift check after the restore, and the same restore +
boot under `NVIM_APPNAME=nvsinner`). Read the workflow for the exact matrix.
Locally, `.githooks/pre-push` runs `stylua --check`, `selene` (non-fatal) and
`make test` — but **only once you opt in with `make hooks`** (`git config
core.hooksPath .githooks`); nothing wires it for you, and it is skippable with
`--no-verify`. Remaining gaps: macOS, nightly and the installer scripts have no
CI job, and headless CI cannot judge rendering.

## Tests

```bash
make test                                   # whole suite
make test-file FILE=tests/core/options_spec.lua   # one file
```

Each spec runs in a fresh headless Neovim via `tests/minimal_init.lua` (no
plugins loaded, no side effects). The spec inventory and conventions for new
specs live in `tests/CLAUDE.md`.

## Skill library (`.claude/skills/`)

Ten ground-truth-verified runbooks that auto-load from their trigger-rich
descriptions — nothing needs to be invoked by name, and each skill
self-describes:

| Skill | Load it for |
|---|---|
| `nvsinner-contract` | What the system is, where every value lives, the invariants, and the gates a change must pass. **Read before editing anything.** |
| `nvsinner-debugging-playbook` | A live symptom → the discriminating probe → the pointer |
| `nvsinner-failure-archaeology` | The `FA-nn` incident registry: what was tried, what was rejected, and why |
| `nvsinner-testing-and-qa` | Running/writing specs, the four diagnostic scripts, the evidence bar |
| `nvsinner-empirical-verification` | Designing a probe before claiming any Neovim runtime behavior |
| `neovim-internals-reference` | Platform theory: fast contexts, winbar evaluation, terminal buffers |
| `nvsinner-build-and-run` | Install, launch, update, uninstall |
| `nvsinner-docs-and-style` | Writing any markdown here, including the anti-drift rule |
| `nvsinner-frontier` | What to build next, and what may be claimed in public |
| `nvsinner-image-rendering` | Drawing an image as terminal cells with no dependencies — the wallpaper pipeline as a reusable recipe + its PPM authoring script |

Each ends with a **Provenance and maintenance** section (`Facts verified:
<date>` + re-verification commands) — re-run those before trusting a value
under active development.

**The skills deliberately hold no frozen value tables.** They state where a
value lives and the one-liner that reads it. That rule exists because the
opposite failed: 12 of 13 skills carried `Facts verified: 2026-07-02`, the
carbon migration landed 2026-07-03, and dead hexes survived in the docs for
months (FA-27). If you find a fact in a skill that a command could have
produced, replace the fact with the command.

See [NVSINNER.md](NVSINNER.md) for the original distro-packaging plan,
[docs/installation.md](docs/installation.md) for setup, and
[docs/native-roadmap.md](docs/native-roadmap.md) for the plugin→native
migration analysis and its wave plan (which plugins stay, which go native,
and why).
