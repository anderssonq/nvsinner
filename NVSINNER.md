# NvSinner — distribution plan

Plan to convert this personal configuration into an **installable, named Neovim
distribution**, in the style of NvChad / LazyVim / AstroNvim: a repo that
anyone can clone and run as an isolated Neovim instance without affecting their
real `~/.config/nvim`.

## Core idea

Neovim natively supports this via `NVIM_APPNAME` (0.9+): each app name gets its
own config/data/state/cache dir. No extra tricks needed for multiple instances
to coexist.

```bash
git clone <repo-nvsinner> ~/.config/nvsinner
NVIM_APPNAME=nvsinner nvim
```

This creates `~/.config/nvsinner`, `~/.local/share/nvsinner`,
`~/.local/state/nvsinner` — completely separate from any other config.

## What already works as-is (no changes needed)

- [init.lua](init.lua) already auto-clones `lazy.nvim` if missing (standard
  bootstrap for any distro).
- `stdpath("data")` already resolves according to `NVIM_APPNAME`, so there are
  no hardcoded user paths that would break someone else's installation.

## What's missing to make it a distributable product (not just a dotfile)

1. ✅ **Auto-install LSP servers from Mason on first boot.**
   Done — `lsp-config.lua` auto-installs the core servers, including the Vue 3
   hybrid pair (`vtsls` + `vue_ls`), through `mason-lspconfig` (loaded
   after VeryLazy only when a server package is missing, depends on
   `mason.nvim`, `automatic_enable = false`). No manual
   `:MasonInstall` for the core servers.
2. ✅ **Branding.** Dashboard logo + footer already spell "NvSinner"
   ([dashboard.lua](lua/plugins/ui/dashboard.lua)); [README.md](README.md) title
   and intro now read "NvSinner" too.
3. ✅ **One-liner installation README.** [README.md](README.md) leads with a
   `curl … | bash` one-liner (and a manual `NVIM_APPNAME=nvsinner` path).
4. ✅ **Separate repo.** NvSinner now lives in its own repo,
   [`anderssonq/nvsinner`](https://github.com/anderssonq/nvsinner), split out of
   the personal dotfile repo (`anderssonq/ander-nvim-lazy`) with a fresh history
   so commit history + README tell the distro's story.
5. ✅ `install.sh` automates `git clone` → `nvsinner` launcher (`~/.local/bin`)
   → headless `Lazy! restore`. Launcher source also kept at [bin/nvsinner](bin/nvsinner).
6. ✅ **Update path for existing installs.** `install.sh` `git pull`s an existing
   clone (unshallowing old `--depth=1` installs) instead of skipping, and a new
   `:NvSinnerUpdate` command ([lua/core/update.lua](lua/core/update.lua)) does
   `git pull --ff-only` → `Lazy restore` → `checkhealth` in-editor. Both install
   and update use `Lazy! restore` against the committed `lazy-lock.json`, so the
   plugin set is reproducible (pinned versions, not floating to latest).
7. ✅ **Distribution polish — PATH help, uninstall, first-run health.**
   `install.sh` prints the exact `export PATH` line (naming the likely shell rc)
   when `~/.local/bin` isn't on PATH, without editing the user's files. A new
   [uninstall.sh](uninstall.sh) removes the four `nvsinner` XDG dirs + the
   launcher (confirm on TTY / `--yes` when piped; unlinks a symlinked config dir
   rather than following it). Missing externals surface via `:checkhealth
   nvsinner` ([lua/core/health.lua](lua/core/health.lua) +
   [lua/nvsinner/health.lua](lua/nvsinner/health.lua)) plus a one-time first-run
   toast. README documents Health check + Uninstalling.
8. ✅ **Mason-managed formatters.** A new
   [lua/plugins/lsp/mason-tools.lua](lua/plugins/lsp/mason-tools.lua)
   (`mason-tool-installer.nvim`, loaded only when a tool is missing, like
   `mason-lspconfig`)
   auto-installs `stylua`, `prettier`, and `eslint_d` via Mason on first boot —
   no manual `npm i -g` / `brew install` for formatting. `auto_update = false`
   on purpose: package updates stay the opt-in `:NvSinnerSync` path.
   `:checkhealth nvsinner` hints now point at `:MasonToolsInstall` as the
   retry, with brew/npm as manual fallbacks.
9. ✅ **CI.** [.github/workflows/ci.yml](.github/workflows/ci.yml) runs on
   push/PR: stable Neovim, plugin cache keyed on `lazy-lock.json`,
   `Lazy! restore` against the pinned lockfile, a headless boot check that
   fails on startup errors, then the full `make test` suite.
 10. ✅ **Versioned releases + update check (v1.0.0, current v3.19.0).** The
    semver lives in ONE place — [lua/nvsinner/init.lua](lua/nvsinner/init.lua)
        (`version = "3.19.0"`) — and [lua/core/version.lua](lua/core/version.lua)
    runs a once-per-session async check against that file fetched raw from
    `main`: the dashboard footer shows an update prompt (or
    "NvSinner is up to date"), and the `:NvSinnerHelp` title shows
    `v3.19.0` plus the check status. Users update with `:NvSinnerUpdate`.
    Cutting a release: [docs/releasing.md](docs/releasing.md), coordinated by
    the `nvim-release` agent. **v1.1.0** added `<leader>jc` /
    `:NvSinnerAIClear` (clear an AI session's chosen CLI so the next open
    re-runs the picker) and a consistent `vim.ui.select` UI (telescope-backed
    from the first call of a session). **v1.2.0** added `<leader>jx<N>` —
    focus-or-open an AI session with the CLI input primed with `@path`
    mentions of your open buffers; **v1.2.1** narrowed those mentions to the
    buffers actually **visible in a window**, so files whose window you closed
    (still in Neovim's buffer list) no longer scope the agent. **v1.3.0**
    calibrated `timeoutlen` to 300 ms (it had never been set, so Neovim's
    1000 ms default made every prefix key — `<leader>t`, `<leader>j`,
    `<leader>jx`, `<leader>f` — pause a full second before acting), exposed it
    as the persisted **"Key timeout"** row in `:NvSinnerMenu`, and dropped the
    terminal-mode `jk` escape that was withholding every literal `j` typed
    into an AI CLI for the same interval. **v1.4.0** added `<leader>gi`/
    `<leader>go` to diffview — jump straight into the diff of the file and
    line you're on (toggling file panel ⇄ diff once inside), then back out to
    an editable buffer at the same line, closing the diff tab. **v1.5.0** made
    the editor stop losing your place: the project folder now names both the
    terminal tab and the statusline (`󰉋 myproject`), neo-tree opens on a
    **single click** (persisted "Neo-tree click" row) and its Buffers tab no
    longer blocks the UI on a synchronous `git status` every render, and the
    `<leader>gi`/`<leader>go` round trip stopped destroying the file tree on
    exit, honours the file selected in neo-tree, keeps `gi` inside the view as
    a diff ⇄ file-list toggle, and no longer lets a `<leader>gh` history tab
    hijack the jump. **v1.6.0** carried the single click into the *other*
    explorer: one click on a row of diffview's file panel previews that file's
    diff (focus stays in the list, so you can walk the changes), on the same
    persisted setting — relabelled **"Explorer click"** because it now governs
    both. The missed-row guard behind it moved to
    [lua/core/mouse.lua](lua/core/mouse.lua), shared by the tree and the
    panels. **v1.7.0** answered "what are my agents doing?": `:NvSinnerAgents`
    (`<leader>xa`) lists every AI column with its status beside a **live preview
    of that agent's chat**, and lets you focus one (opening it when hidden) or
    close it for good — including a column whose CLI already exited, which the
    `<leader>ja` picker could not see. Status combines
    [ai-activity](lua/core/ai-activity.lua)'s output signal with per-CLI screen
    signatures for `claude` / `kiro-cli` / `opencode`, which is what catches a
    permission prompt: it emits no output, so the output signal alone reads it
    as idle while the agent is really blocked on you. **v1.8.0** gave the git
    diff one tab and one way out: `<leader>gd` and `<leader>gH` now adopt the
    view already open instead of stacking a tabline entry per press (`:Diffview*`
    does not dedupe at all — every call is a fresh `tab split`), `<leader>go` was
    retired in favour of diffview's own `gf` — wrapped so it still lands the file
    in a code pane rather than wiping neo-tree or the AI column — and
    `<leader>gu` added the **unified inline diff**: the old version of each hunk
    as virtual lines above the new one, in the real editable buffer. That last
    one is gitsigns' rather than diffview's because diffview structurally cannot
    render a unified view: it draws through Neovim's native window `'diff'` mode,
    which needs two diffed windows. **v1.9.0** widened the look and finished the
    TODO chips: three more background themes — Rosé Pine, Everforest and
    cyberdream (then shipped under the invented names `briar`, `grove` and
    `neon`) — bring `:NvSinnerMenu`'s "Background theme" row to ten, each a
    palette mapped onto carbon's fixed role semantics rather than a vendored
    colorscheme; and every TODO keyword now
    drops its Nerd Font glyph in the sign column beside the line number, the
    half of todo-comments.nvim the native
    [lua/core/todo.lua](lua/core/todo.lua) had not carried over. **v1.9.1** is
    documentation: `docs/ARCHITECTURE.md` and `docs/CONTRIBUTING.md` (neither
    had ever existed) plus a correction pass over the docs that had drifted
    from the code — most seriously, `CLAUDE.md` and `docs/installation.md` both
    instructed `Lazy! sync`, contradicting the restore-not-sync non-negotiable
    stated in the same file, and both README and `CLAUDE.md` claimed
    `install.sh` wires `core.hooksPath`, which it never has. **v2.0.0** is the
    first breaking release: the Neovim floor moves from 0.11 to **0.12**, and
    `install.sh` now enforces it instead of only claiming to. The floor bought
    the bundled `nvim.undotree` (`<leader>u`) and three native 0.12 LSP
    capabilities — linked editing, `:NvSinnerDiagnosticsWorkspace`, and an
    opt-in per-window LSP folding toggle (`<leader>zl`). It also settled the
    distro's longest-running defect: the "Neovim 0.12.x markdown treesitter
    crash" was never a Neovim bug, it was the frozen `nvim-treesitter` `master`
    reading 0.12's list-valued `match[id]` as a single node, which had silently
    broken HTML and bash injections too. `lua/core/ts-compat.lua` fixes it at
    the source and **six** suppression sites came out. Snippet placeholders were
    unreachable and now are not. Four claims that had been carried in the docs
    for months did not survive being measured — the startup number's
    methodology, the "dead" lockfile entries (they are the tombstone revert
    path), the "stale" pins (most were at their latest tag), and the crash
    narrative itself. **v3.0.0** makes Node 20+ an explicit installation floor
    and replaces `ts_ls` with the Vue 3 hybrid pair: `vtsls` owns TypeScript
    while `vue_ls` owns SFC regions, with a portable Mason plugin path and no
    duplicate TypeScript client. `:checkhealth nvsinner` now reports the exact
    Node executable and rejects incompatible versions; optional Ruby, Go and
    Rust servers only enable when their toolchain exists, avoiding repeated LSP
    log noise. Telescope becomes a solid adaptive search surface: results and a
    larger dark preview sit side by side on wide screens, stack vertically on
    narrow screens, and dim the editor only for preview-based pickers.
    **v3.1.0** gives LSP navigation a peek mode: `<leader>ld` /
    `<leader>lt` open the definition / type definition in the Telescope picker
    with its code preview instead of jumping (`jump_type = "never"` —
    telescope otherwise jumps straight to a single result, which made the peek
    indistinguishable from `gd`), and neo-tree's Git tab is gone from the
    winbar: its synchronous `git status` scan is the tab's whole content
    (~5× a plain status, scaling with the ignored tree) and diffview already
    owns git, so the tree keeps only Files / Buffers while Files keeps its
    async git state.
    **v3.2.0** teaches the inline blame which branch a line came from. Two
    cases, told apart by their glyph: the branch a commit was **merged from**
    (` release/v3.1.0 #22`, read from the merge that actually introduced it,
    so a commit already on the mainline is never credited to someone else's
    branch), and work **still in flight** on the branch you are standing on
    (` feature/wip`) — the everyday case, which a search for the merge
    commit structurally cannot answer because there is no merge yet. The carbon
    theme also stops leaking. An audit of what Neovim 0.12 genuinely leaves
    unset (most modern groups default-link onto roles the theme already sets,
    and lazy/trouble/satellite/diffview all self-theme off them) claimed only
    the groups measured wrong or absent: `Conceal`, `Added`/`Changed`/`Removed`,
    `TabLineSel` — undefined, and the active tab in every diffview session —
    the graded `@markup.heading` ramp, the Neo-tree gaps, plus mason and leap,
    the two plugin UIs that hardcode off-palette hexes. nvim-cmp now renders
    the 25 `CmpItemKind*` chips the palette had always defined and nothing ever
    drew, LSP inlay hints arrive as an opt-in `<leader>lh` / `:NvSinnerMenu`
    row, and `'scrolloff'` stops gluing the cursor to the viewport edge.
    **v3.3.0** gives search-and-replace a face. `<leader>rw` over a word (or a
    visual selection) opens `:NvSinnerReplace`, a modal titled with the target
    offering four verbs: replace every match in this file, replace asking
    `y`/`n`/`a`/`q` per match, step through them with the native `cgn` + `.`
    flow, or replace across the whole project — VSCode's "Replace in Files",
    with the confirmation naming the blast radius before anything is written.
    Matching is exact by construction: patterns are built with `\V` and take
    `\<…\>` boundaries only for bare keyword tokens, so replacing `foo` never
    touches `foobar` while a target like `a.b` still matches literally rather
    than as a regex. The project path calls ripgrep directly instead of
    `:grep`, whose auto-detected `-uu` would walk `.git/` and `node_modules/`,
    parks the hits in the quickfix list so a cancel still leaves something to
    inspect, and writes every file inside the same `:cfdo` step that edits it —
    not tidiness but a requirement, since the auto-reload's unconditional
    `checktime` reloads on disk without checking `'modified'` and would
    silently discard a buffer left unwritten.
    **v3.4.0** makes the mouse behave. Focusing an AI column landed you in
    terminal-*normal* mode, so you had to press `i` before typing at the CLI —
    and the cause was not the missing feature it looked like: the auto-insert
    autocmd had been there all along, losing a race. toggleterm's
    `persist_mode` default snapshots the mode on `WinLeave` and restores it on
    `BufEnter` through a *scheduled* `stopinsert`, which lands after
    `core/autoreload.lua`'s synchronous `startinsert`. One `<Esc>` — the
    documented way out of a column — therefore poisoned every later focus of
    it, and the same race defeated the explicit `startinsert!` behind
    `<leader>jx`, `<leader>ja`, the send-to-AI bridge and the `:NvSinnerAgents`
    cockpit. Turning the persistence off repairs all five at once, and the
    focus insert is now gated on the terminal's job being alive (a column whose
    CLI exited stays readable in normal mode) and scheduled behind a
    same-window re-check, so a layout shuffle can never land insert mode in a
    code buffer. In the explorers, click-dragging no longer paints a Visual
    selection over filenames: neo-tree and both diffview panels lock the six
    selection-starting mouse gestures. The lock is selective rather than a
    blanket `<Nop>`, because mouse keys resolve against the focused buffer even
    when the pointer is on the border — so dragging a panel's edge to resize it
    still works, verified by driving a real terminal with synthetic mouse
    events rather than trusting what `:h getmousepos()` implies.
    **v3.5.0** halves the page. `<PageUp>` / `<PageDown>` travelled `&scroll` —
    half a window, 28 lines on a full-height split — which read as a teleport
    rather than a page, and left `<S-Down>` / `<S-Up>` (Vim builtins for
    `CTRL-F` / `CTRL-B`) as merely a twice-longer version of the same jump. The
    step is now a **fraction of the window** instead of a line count: a quarter
    in a code buffer, 0.15 in neo-tree, where a file list is scanned row by row
    and a page should keep more context on screen. Measured on a 55-row window,
    three presses from line 1 land on 21 / 35 / 49 where they used to land on
    35 / 62 / 89. A fraction also means the step scales with whatever split the
    window is in rather than assuming a height, and the neo-tree case rides a
    filetype table on the same global map — neo-tree binds nothing to these keys
    (its stock `<C-f>` / `<C-b>` scroll the *preview*), so no buffer-local
    override is needed and none can race the spec's own `VeryLazy` load. What
    did *not* change is the thing that looks like the same complaint: the cursor
    settling several rows down the screen on the first press is `'scrolloff'`,
    not the step size — neoscroll pins the cursor to `scrolloff + 1` for the
    whole animation, so leaving the top of a buffer moves it there once and
    every later press holds that row.
    **v3.6.0** puts the project in the middle of the bar. On wide terminals
    (120+ columns) the statusline centres a `‹ NvSinner ▏<project> ›` mark
    naming the repo root NvSinner was opened in, and the left-hand `󰉋 <project>`
    component steps aside so the name shows exactly once at any width; below
    120 columns the mark hides and the name returns to the left. Clicking the
    mark opens `:NvSinnerHelp`. The bar's gray text — branch, filename, the mark,
    filetype, progress — now carries a subtle shimmer: one band, no brighter
    than body text, sweeps it every few seconds, while the mode and location
    chips, diagnostics and icons keep their semantic colors. It costs almost
    nothing: each wrapped lualine component hands over a `%{%…%}` expression
    instead of its text, so an animation frame repaints one row without
    re-running lualine, and the timer sleeps with zero wakeups between sweeps
    (and stops entirely when the editor loses focus) — measured in a real PTY,
    zero evaluations once the loop is parked. The dashboard footer also gained
    programming and AI one-liner jokes among its quotes.
    **v3.7.0** gives the tree a Git tab and the agent cockpit a finished face.
    Neo-tree's winbar now reads Files / Buffers / **Git**: clicking Git (or
    reaching it with `<` / `>`) opens the `<leader>gd` diff, reusing the Diffview
    tab already open. It is an action tab, not neo-tree's `git_status` source, so
    the blocking scan that got that tab removed never runs. `:NvSinnerAgents` was
    two-tone and half empty: carbon paints `EndOfBuffer` on the editor ground, and
    the cockpit is the only screen-sized modal, so every row below the text showed
    a lighter block. Both panes are now one surface; the list carries a details
    card for the selected agent with the hint pinned to its bottom edge, and a
    short chat tail sits at the bottom of the preview like a terminal.
    **v3.8.0** gives the file a map. `:NvSinnerMinimap` (`<leader>xn`, or the
    Minimap row in `:NvSinnerMenu`) draws the buffer as braille dots on the right
    edge of the focused window — two source lines and two source columns per cell
    — with the viewport and the cursor row riding it as bands; a click or a sweep
    jumps there. It is a non-focusable float rather than a split, so it never
    touches the window layout the AI columns keep rearranging, and it leaves a
    gutter at the very edge so satellite's hunk/diagnostic ruler sits beside the
    map instead of under it. Three things were measured in a real PTY rather than
    assumed: the vertical zoom (four lines per row fills ~70% of the cells and
    reads as a smear, two drops it to ~57% and the indentation shows), the pane's
    height (it must come from `getwininfo()` — `nvim_win_get_height()` counts the
    winbar row every code window here carries, and a pane sized from it lands on
    the statusline), and the click, which had to survive textlock: an expr mapping
    cannot move the cursor, so the jump is scheduled. Ask AI's mouse gesture moved
    with it — three clicks, not two, so an ordinary double-click is Vim's own
    word-select again instead of opening the modal.
    **v3.8.1** is a documentation release: the agent-facing docs under
    `.claude/` had drifted four releases behind the code, and the drift was
    load-bearing rather than cosmetic. Six of the eight owner agents instructed
    `nvim --headless "+Lazy! sync" +qa` as their validation step — the command
    the restore-not-sync non-negotiable forbids — so a subagent following its
    own contract rewrote `lazy-lock.json`. `palette-audit.sh` carried a
    hand-written kanagawa whitelist: run against carbon it failed every role
    while its own skill documented it as printing "palette clean". Nine
    tombstoned plugins were described as the live implementation, including in
    the `description:` frontmatter that routes the agent, and `nvim-core.md`
    claimed 4 of the 39 modules it owns. The root cause was one day wide: 12 of
    the 13 skills carried `Facts verified: 2026-07-02`, and the carbon
    migration landed 2026-07-03. The skill set is now 9 instead of 13 and 3,777
    lines instead of 4,761, with no fact lost — the three contract skills
    stated the same eleven invariants three times and drifted independently.
    The rule that came out of it is that a skill never freezes a value a
    command could produce; it states where the value lives and the one-liner
    that reads it. `palette-audit.sh` now derives its whitelist from
    `lua/core/carbon.lua`, and `tests/docs/claude_docs_spec.lua` turns the
    mechanical half of the drift into a red test.
    **v3.9.0** is three features. The background themes now carry the names of
    the schemes they port (`kyoto` is `tokyonight`, `fjord` is `nord`, `briar` is
    `rose-pine`, `grove` is `everforest`, and so on), with `theme_aliases` +
    `resolve_theme()` keeping every retired name working, and four new palettes
    (`tokyonight-day`, `everforest-light`, `nightfox`, `dayfox`) bring the total
    to fourteen; building the light ones exposed that the old light theme had its
    comment and float-text roles inverted, now fixed and guarded by a spec.
    `lua/core/herdr.lua` reports the AI columns to a running herdr server (one
    rolled-up agent state per pane, pushed on `User NvSinnerAgentState`, never
    polled), and `bin/nvsinner-herdr` drives them from another herdr pane
    (list/focus/send/read; send never submits); it is inert unless herdr owns the
    pane, and columns no longer inherit the editor pane's `HERDR_PANE_ID`. Last,
    in the `<leader>gd` Diffview both panes scroll together under the mouse
    wheel: Neovim only syncs `scrollbind` for the current window, so a
    `WinScrolled` autocmd re-syncs the unfocused pane with a net-zero
    `<C-y><C-e>` run as the scrolled window.
    **v3.10.0** puts a picture behind the dashboard. An image (`angel`) is
    painted under the alpha start screen, on by default, with on/off as the only
    knob (`:NvSinnerWallpaper [on|off]` or the *Wallpaper* row in
    `:NvSinnerMenu`). It needs nothing at runtime: the asset ships as a small
    binary PPM that [lua/core/wallpaper.lua](lua/core/wallpaper.lua) decodes and
    resamples in pure Lua to any window size, then lays onto the buffer as
    extmarks — half-block glyphs on blank cells, a bg tint under the menu's text,
    and pure black as a transparency key so the theme's own background shows
    through under every palette. The dashboard footer's rotating quotes are gone.
    **v3.11.0** makes the angel float: while the dashboard is on screen it
    hovers in place on a slow sine of a few pixel rows, under the same on/off
    switch. The resample is done once per window size and each frame only
    re-pairs which two pixel rows fill a `▄` cell, so the motion moves in
    half-cell steps and a tick repaints only when the offset changes; the timer
    runs only while a dashboard is visible and the editor has focus. A
    continuous fall was tried first and dropped — measured in a real PTY, the
    figure showed split across the top and bottom edges.
    **v3.12.0** adds copy on select, the way herdr does it: a mouse drag, a
    double-clicked word or a triple-clicked line goes to the system clipboard
    on release, in code buffers and terminal columns alike, and the selection
    stays on screen. It watches the key stream instead of mapping the release,
    so no existing mouse behaviour changes, and keyboard selections are never
    copied (*Copy on select* in `:NvSinnerMenu` turns it off). Toasts are now
    one line: the title folds into the message instead of sitting on its own
    header row.
    **v3.13.0** makes the `<leader>gd` diff follow the agent live: files it
    writes or creates show up in the file list on their own, with no
    `<leader>gq` + `<leader>gd` round trip. diffview only watched
    `.git/index`, so the view now watches the repo itself — push-only, one
    coalesced refresh per burst of writes, and nothing runs while nothing
    changes.
    **v3.14.0** adds **agent mode** and **inline images**. `<leader>ga` (also
    `:NvSinnerAgentMode`, and a git-compare icon in the statusline beside the
    robot) opens the diff with your AI column beside it: the SAME session in a
    window per tab, never a new column and never the CLI picker, and the diff
    jumps to the file the agent wrote last. Image files now paint inside the
    buffer as half-block cells (macOS `sips` → BMP → the wallpaper pipeline),
    with Quick Look as the fallback (`image_preview` in `:NvSinnerMenu`). SVG
    opens as its source code.
    **v3.15.0** hardens updating and removing. `:NvSinnerUpdate` aborts when
    tracked files are modified (it names them) and decides "updated" by
    comparing `HEAD` before and after the pull instead of parsing git's English
    output; `:NvSinnerSync` reports a failing `lazy.sync()` and warns once if
    `LazySync` never arrives. `uninstall.sh` keeps a config dir that is not a
    git checkout (a manual copy) unless `--force` / `-f` is passed. CI gains
    blocking stylua, a lockfile-unchanged check, a boot under
    `NVIM_APPNAME=nvsinner`, an install/uninstall smoke test, a macOS leg and a
    non-blocking nightly leg. Internally, `lua/core/debounce.lua` is now the one
    debounce shared by colorizer, todo and markdown, the colour helpers
    (`hex2rgb` / `rgb2hex` / `mix`) live in `core/carbon.lua`, and
    `ai-activity` reports a failing emit once instead of silently.
    **v3.15.1** fixes lockfile drift. `:NvSinnerUpdate` no longer aborts when
    `lazy-lock.json` is the only modified file (lazy rewrites it on real
    installs): it discards that drift, says so, and carries on; any other
    modified tracked file still aborts. A fresh install now pins the lazy.nvim
    clone to the lockfile commit instead of whatever `stable` is that day, and
    CI installs luarocks so image.nvim no longer drags a `hererocks` entry into
    the lockfile. The `git_blame` spec is now immune to inherited `GIT_*`
    variables.
    **v3.16.0** adds themes, fonts and motion. Ten new background themes
    (gruvbox, dracula, kanagawa, solarized-dark, github-dark, ayu-dark,
    catppuccin-latte, gruvbox-light, rose-pine-dawn, github-light) join the
    menu, and the statusline shows a live AI-column count beside the robot (an
    AI column is re-registered after a `:bd!` respawn). Maple Mono NF ships
    bundled; a `:NvSinnerMenu` "Font" row switches Ghostty (through the
    NvSinner-owned include file `~/.config/ghostty/nvsinner-font` plus
    `reload_config`) or Neovide (`guifont`), and `install.sh` / `uninstall.sh`
    add and remove the fonts via a manifest and offer the Ghostty include
    line. An "Animations" on/off row joins the menu, and `<leader>e` neo-tree,
    `<leader>j` AI columns and `<leader>t` terminals now slide in
    (`lua/core/slide.lua`; AI columns slide a placeholder so the CLI screen is
    never truncated).
    **v3.17.0** lets agents talk to each other. `bin/nvsinner-herdr` gains
    `peers`, `prompt [--wait]`, `send`, `wait`, `read`, `status` and `--skill`
    over one address scheme: `jN` (this editor), `<pane|hcterm>/jN` (another
    editor), `w*:p*` or `tN` (a herdr or Herdr app agent). `prompt` is the one
    verb that submits; `send` and the in-editor bridge still never press Enter,
    and a prompt to an editor, a plain shell, itself or a busy or blocked agent
    is refused. `lua/core/herdr.lua` now also supports the Herdr desktop app:
    its `herdr-core` (`hc`) gets the rollup plus one record per column over OSC
    7501, a `herdr server` still wins when both are present, and
    `:checkhealth nvsinner` reports the active backend. AI columns get
    `NVSINNER_*` variables instead of `HERDR_*` and `HC_TERMINAL_ID`, so no
    agent can type into the editor.
    **v3.18.0** makes the UI immediate. Animations are off by default, so
    sidebars, terminals and AI columns open at full size and take keys at once;
    the "Animations" row now covers all decorative motion (panel slide,
    mini.animate, the wallpaper float and the statusline shimmer) and applies
    live. An install that saved its settings on v3.16 or v3.17 with the row on
    keeps it on until it is turned off in `:NvSinnerMenu`. With animations off,
    the start screen no longer repaints while idle. The Mason installers load
    only when a package is missing (`lua/core/mason-missing.lua`) or on their
    own commands. A near-black `cursor` theme joins the menu. Seventeen plugins
    move to newer commits; `nvim-cmp`, `neo-tree` and `leap` are held, for the
    reasons in [docs/native-roadmap.md](docs/native-roadmap.md).
    **v3.19.0** refreshes the UI with native modules. Toasts gain progress bars
    and a `:NvSinnerToasts` history, breadcrumbs open a menu of sibling symbols
    (click, or `:NvSinnerCrumbs`), and the start screen resumes the session and
    lists recent files and live agents. They replace `nvim-notify`, `barbecue`,
    `nvim-navic` and `alpha-nvim`, which stay as disabled specs. The current
    line takes the mode's accent and a yank flashes; both have a row in
    `:NvSinnerMenu`. Monaspace joins the bundled fonts, italics can use their
    own family, and a Ghostty cursor trail is available, off by default.

## Status

Distro plumbing is in place: its own repo
([`anderssonq/nvsinner`](https://github.com/anderssonq/nvsinner)),
`NVIM_APPNAME=nvsinner` launcher (`bin/nvsinner`), `install.sh` with an
install-or-update flow, an in-editor `:NvSinnerUpdate`, first-boot Mason
auto-install, and NvSinner branding across the dashboard + README. On the dev
machine `~/.config/nvsinner` is a **symlink** to this repo (`~/.config/nvim`) so
both `nvim` and `nvsinner` load the same files. The distribution-polish items
(PATH help, `uninstall.sh`, first-run health surfacing) are done, and so are
Mason-managed formatters, CI, and v1.0.0 versioning with the in-editor update
check.
**Remaining:** the "nice to have" items tracked in [TODO.md](TODO.md) — README
screenshots/GIF (needs a human with a GUI terminal); pushing an actual
`vX.Y.Z` git tag stays optional (the update check only depends on `main`).
