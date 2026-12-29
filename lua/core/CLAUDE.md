# lua/core/ — native module contracts

Deep per-subsystem docs for every native (non-plugin) module in this directory.
The root CLAUDE.md carries the one-line non-negotiables; this file carries the
full behavior and the WHY. Neovim-internals theory (fast event contexts, winbar
evaluation, terminal buffers, redraw machinery) lives in the
`neovim-internals-reference` skill.

## AI — send-to-AI bridge & Ask-AI modal (no in-editor AI plugins)

avante and codecompanion were **removed**. There is no in-editor AI plugin and
no `lua/plugins/ai.lua`. AI is used by running a CLI agent — e.g. `claude`
(Claude Code) — inside the toggleterm "AI column" (panel/picker details in
`lua/plugins/terminal/CLAUDE.md`). The CLI handles its own auth/billing; the
config does **not** read `ANTHROPIC_API_KEY`. Buffers auto-reload when the CLI
edits files on disk (see *Auto-reload* below).

### Send-to-AI bridge — `ai-sessions.lua` (required from `init.lua`)
- Pipes editor context straight into an AI column's terminal job via
  `chansend()`: `<leader>as` (visual mode) sends the selection, `<leader>ab`
  sends a claude-style `@path ` mention for the current buffer (cwd-relative,
  trailing space), and `<leader>ad` sends the current line's diagnostics with
  a `Fix this diagnostic in <file>:` header. Multi-line payloads are
  **bracketed-paste wrapped** (`\27[200~ … \27[201~`) so a TUI CLI receives ONE
  editable block instead of submitting each line; the bridge **never
  auto-submits** (no trailing `\r`) — text lands in the CLI input for review.
- `M.buffer_mentions(opts)` is the visible-buffers `@path` builder (NOT bound to
  a bridge keymap — consumed by toggleterm's `<leader>jx` prime flow): `@path`
  mentions for every file buffer **displayed in a window**, current buffer first
  then window order, deduped by cwd-relative path; only listed `buftype == ""`
  buffers whose name exists on disk qualify (terminals/pickers/unsaved names
  never produce dead refs); single-line so `_payload` sends it raw; `nil` when
  nothing qualifies. Discovery walks **windows, not `nvim_list_bufs()`**: the
  buffer list is not "what I have open" — every file `:e`-ed, jumped to with
  `gd`, or peeked at from neo-tree stays listed long after its window is gone,
  and mentioning those scoped the AI to files the user had already closed.
  Only the **current tabpage** counts (seeing is tab-local) and **floats are
  skipped**, so a telescope preview or hover float can't leak a mention.
  `opts.bufs` takes an explicit buffer list (bypassing window discovery),
  `opts.wins` an explicit window list.
- **Two public accessors the cockpits share** — `M.open_session(n)` wraps the
  injected `opener` (WARN + `false` when toggleterm never injected one), and
  `M.panel_numbers()` exposes `clearer.list()`: every session number toggleterm
  still has a panel for, **including ones whose CLI already exited** (`on_exit`
  drops those from the registry while the memoised Terminal survives — exactly
  the ones worth clearing). `<leader>ja`'s reopen branch and `M.clear` were
  refactored through them, so the picker, `:NvSinnerAgents` and the clear flow
  all read one path.
- **`M.live_count()`** — number of registered sessions whose CLI job is still
  running (hidden columns included); used by the statusline robot. One `pairs`
  walk + one `jobwait(…, 0)` per session (at most nine).
- Targeting: the terminal you are inside > the most-recently-used session with
  an open column > MRU with a live (hidden) job; with none, it calls the
  injected opener to open session 1 and warns you to resend once the CLI is up
  (no queued auto-flush — CLI startup timing makes it flaky).
- `toggleterm.lua` pushes sessions in (`register` on create, `touch` on open +
  a `TermEnter` autocmd, `unregister` on exit, `set_opener` for the fallback);
  the registry is core-native on purpose so the lualine badge, the `<leader>ja`
  picker, and the tests reach it without loading toggleterm. `M.send_to(e,
  text, opts)` sends to an EXPLICIT session entry (registry entry or
  `sessions()` row; job_id read live from `e.term`) — `M.send` is now a thin
  auto-target wrapper over it. `M._reset()` / `M._payload()` are test seams.
- **Hide every session** — `<leader>jh` → `M.hide_all()`: calls the injected
  clearer's optional `hide(n)` for every `panel_numbers()` entry (toggleterm
  closes the window; the CLI and memo survive), returns the count hidden, and
  toasts INFO either way ("Hid N AI sessions" / "No AI session open to hide").
  No clearer or no `hide` → 0.
- **Clear a session** — `<leader>jc` / `:NvSinnerAIClear [n]` → `M.clear(n?)`:
  kills the CLI and forgets the chosen agent so the next `<leader>j` open
  re-runs the CLI picker (the counterpart to toggling, which hides without
  killing). The panels live in toggleterm's config closure, and after a CLI
  exits `on_exit` has already unregistered the session from the registry —
  so BOTH enumeration and teardown come from the injected
  `set_clearer({ list, clear })` pair (the `set_opener` pattern): core cannot
  see a dead-but-memoised panel on its own. `M.clear` holds all the pickable
  logic (no-panel WARN no-op, unknown-`n` WARN, single panel clears directly,
  several ask via `vim.ui.select` with the `<leader>ja` label formula —
  unregistered panels marked "exited") and calls `M.unregister` itself right
  after `clearer.clear(n)` (shutdown's `on_exit` fires asynchronously;
  unregister is idempotent, so the late echo is harmless). The command is
  EXCLUDEd from `:NvSinnerHelp` and surfaced as an action row in the
  `:NvSinnerIA` hub instead.
- **`M.show_here(n)` — agent-mode seam.** Shows session `n`'s column (default 1)
  in the current tab, keeping it open in any other tab (same session, a
  second window); it goes through the
  injected clearer's optional `show_here(n)` for the same reason as `hide` —
  only toggleterm's closure owns the Terminal objects. No clearer or no
  `show_here` → WARN + `false`. Caller: `<leader>ga` (`lua/plugins/git/CLAUDE.md`).
- **`M.focus_column(n, term)`** — focus a column without leaving the current
  tab: the clearer's `show_here` when injected, else the plain `term.window`
  jump. `send_to`'s focus, the `<leader>ja` picker and the cockpit's focus
  (`core/agents.lua`) use it, because a session may be shown in two tabs.

### Ask-AI modal — `ai-ask.lua` (required from `init.lua`)
- The IDE-style "select → ask" flow: visual `<leader>x` (free — trouble's
  `<leader>x*` maps are normal-mode only) opens a help.lua-style modal with
  **Fix / Refactor / Explain / Ask custom question**. Capture ordering is
  load-bearing: selection (`sessions.selection_text()`), line range, and
  cwd-relative path are read FIRST (getregion is only valid in visual mode),
  then visual mode is left synchronously (`nvim_feedkeys(<Esc>, "nx")`, same
  dance as `<leader>as`), THEN the modal opens. Picking builds a header +
  location + code payload (`Fix this code in lua/core/foo.lua:10-25:` …;
  custom question becomes the header via `vim.ui.input`) and dispatches
  through the bridge — never auto-submitted. With >1 registered session a
  `vim.ui.select` (same label formula as `<leader>ja`) asks which; with 0,
  `send()`'s opener fallback applies. `:NvSinnerAskAI` reruns on the last
  selection (`'<`/`'>` marks).
- **Triple-click** also opens it: a global `<3-LeftMouse>` map (n+x) uses the
  active visual selection — by the third click Vim's own double-click has
  already selected the word — or falls back to `normal! viw` when nothing is
  selected, then runs the same capture→Esc→open flow. **Three clicks, not
  two**, on purpose: the modal used to claim `<2-LeftMouse>`, which swallowed
  Vim's stock word-select and opened on every casual double-click. Two clicks
  are now stock again, and `tests/core/ai_ask_spec.lua` pins `<2-LeftMouse>`
  staying unmapped. It bails silently in floats, non-file buftypes, unnamed
  buffers, and on whitespace-only words; buffer-local `<3-LeftMouse>` maps
  (`core/mouse`'s explorer drag-lock, …) win over it. `M.triple_click()` is
  public because mouse events can't be synthesized headless. Ctx lives in module state (vim.ui.*
  callbacks are async), cleared after dispatch/cancel. `M.build(key, ctx,
  question)` / `M._reset()` / `M._ctx()` are the test seams; NvMenu* styling
  re-declared locally like the other modals.

## Agent cockpit — `agents.lua` (required from `init.lua`)

- **`:NvSinnerAgents`** / `<leader>xa` — the modal `<leader>ja` never was: one
  list of every AI column with its live status, a **chat preview** of the
  selected agent, and the two actions the `vim.ui.select` picker could not
  carry — focus it (`<CR>`/`<Space>`/`l`, opening a hidden column first) or
  close it for good (`d` → `ai-sessions.clear`, which kills the CLI and forgets
  the chosen agent). Toggling an AI column hides it without killing the CLI, so
  the problem this solves is real: several agents alive, none visible, and no
  memory of what each was asked. `r` refreshes, `<C-d>`/`<C-u>` scroll the
  preview, `1`-`9` jump, hover moves the selection, click focuses, `q`/`<Esc>`
  close. EXCLUDEd from `:NvSinnerHelp` and surfaced as an action row in the
  `:NvSinnerIA` hub, like the other AI commands.
- **Status detection is two layers, because no CLI ships a mechanism that maps
  to a *specific column*.** claude's JSONL transcripts
  (`~/.claude/projects/<slug>/<uuid>.jsonl`), kiro's session dir and opencode's
  128 MB sqlite are all keyed by session, and several columns can run the same
  CLI in the same cwd — nothing in any of them names the PTY. What *does* map
  exactly is the column's own terminal buffer, and each CLI's TUI **is** its
  status protocol. So: (1) `ai-activity.status(bufnr)` is the base signal
  (output heuristic + OSC-133 marks, CLI-agnostic); (2) **`M.SIGNS`** holds
  per-CLI Lua patterns matched against the last `M.SCAN_LINES` (40) of the
  terminal tail. Layer 2 exists for one case layer 1 structurally cannot see: a
  **permission prompt emits no output**, so ai-activity flips it to `idle` after
  `IDLE_MS` while the CLI is blocked on the user. Precedence in
  `M.status_of(row)`: screen `awaiting` > activity `working` > screen `working`
  > activity value > `idle`; an unknown CLI falls through to layer 1, so a
  plain-terminal session never misreports. Adding a CLI is one `M.SIGNS` entry.
- **Honest limit**: the `M.SIGNS` *strings* are field-verified, not
  test-verified — running the real CLIs in CI would burn API credit. The
  matcher `M._scan(cmd, lines)` is fully specced against synthetic screens, so
  a CLI rewording its prompt is a one-line data fix, never a logic bug. Confirm
  them by driving each CLI to a permission prompt.
- **Previewing a HIDDEN column works only because `ai-activity` attaches to
  every terminal buffer on `TermOpen`** — Neovim does not materialise a terminal
  buffer's lines unless something is attached or it is rendered (the same fact
  that rules out changedtick polling; see *Agent activity* below). Verified
  empirically: a buffer shown in no window still returned text written after it
  was hidden. Remove that attachment and hidden previews go blank.
- **Two floats, a first for this repo's modals**: the list (`LIST_WIDTH` 34,
  two lines per row — CLI + status chip, then `AI · N · column open|hidden|CLI
  exited`) and the preview beside it. `nvim_open_win`'s `width` is the INNER
  width and the rounded border adds a column each side, so the pair spans
  `list + preview + 5`; the preview is **dropped, not squeezed**, when
  `prev_w < MIN_PREVIEW_WIDTH` (24). **Height is a share of the screen**
  (`M.HEIGHT_RATIO` 0.8, floored at `MIN_HEIGHT` 10, capped at `lines - 4`) and
  deliberately NOT sized to the row count: the list is at most nine sessions, so
  a content-sized box left the preview — the pane you actually read — two or
  three lines tall. The spare height is preview room, which is the point of the
  second pane. Width caps at `MAX_WIDTH` (120), a readable measure for prose. The preview is **`focusable = false`** on
  purpose: the backdrop's `WinEnter` trap exempts floats, so a focusable pane
  could hold focus while the list closed — `M.scroll()` drives it through
  `nvim_win_call` instead. `backdrop.attach` takes only the list window, so the
  preview is torn down explicitly in `M.close()` **and** by a `WinClosed`
  autocmd on the list window (a `:q` by any route must not orphan it).
- **One surface, no end-of-buffer rows.** These are the only NvSinner floats
  sized to the SCREEN instead of their content, and carbon's `EndOfBuffer`
  carries an explicit editor-ground `bg` (`colors/carbon.lua`). Remapping only
  `Normal` therefore painted every row past the last buffer line as a lighter
  block — a two-tone modal. Both panes share one `WINHL` that also maps
  `EndOfBuffer:NvMenuNormal` and `FloatTitle:NvAgentTitle` (the stock title
  sits on `blend`, a separate box on the `shade` border), plus
  `fillchars = "eob: "`. Any future screen-sized float must do the same or pad
  its buffer.
- **The list fills its pane**: rows at the top, then a **details card** for the
  selected agent (`CLI` / `Status` chip / `Session` / `Column` / `Output` lines,
  under a muted `─ details ─` rule), blank filler, and a rule + the hint
  **pinned to the bottom edge** — `render()` pads the buffer to the window's
  real height. When the pane is too short, the card is dropped first, never a
  row or the hint. `line_map` stays row-only, so card lines are not clickable.
- **The preview is bottom-anchored**: short content gets blank lines above it
  (counted after wrapping with `nvim_win_text_height`) so the newest output sits
  on the bottom edge like a terminal; a placeholder (`M._preview_lines`' second
  return) is centred instead. A `foldcolumn = "1"` gutter (`FoldColumn` remapped
  too, set after the open because `style = "minimal"` zeroes it) keeps text off
  the border. The pane height is part of the preview signature, so a resize
  re-anchors.
- **The status chips REUSE `NvAiBusy` / `NvAiAwait`** from `ai-activity` (the
  same pink/magenta chips the terminal winbar draws), so a row here and the
  winbar read as one component; only the idle chip (`NvAgentIdle`) is new. Rows
  are built in segments with byte-exact extmark spans (the `▸` and the chip
  glyphs are multi-byte).
- **Its own `vim.uv` timer** (`M.POLL_MS` 700, handle anchored on `M._timer`,
  started in `open()` / stopped in `close()`, skipped while `mode() == "c"`).
  It cannot piggyback on `ai-activity`: that timer is **busy-gated** (zero ticks
  while every agent is idle) and its `on_lines` is a **fast event context**. For
  the same reason this module sweeps invalid buffers itself — ai-activity only
  does so inside `tick()`. The preview buffer is rewritten only when a cheap
  content signature changes, and `ui.follow` goes false after a manual scroll,
  so the poll never yanks a reader back to the tail.
- **Actions close the modal FIRST** (`M.focus`) — mandatory, not cosmetic: the
  backdrop focus trap would bounce us straight back, and toggleterm's opener
  runs `restore_layout()`, which shuffles focus across windows. `M.kill()` is
  the exception and stays open so you can clear several in a row, closing itself
  once nothing is left. Seams: `M._scan`, `M.status_of`, `M._items`,
  `M._set_items`, `M._preview_lines`, `M._ticking`, `M._reset`. Spec:
  `tests/core/agents_spec.lua`.

## herdr bridge — `herdr.lua` (required from `init.lua`)

Reports the AI columns to a running [herdr](https://herdr.dev) server, so the
multiplexer that owns this editor's pane can see the agents living *inside* it.

**Why it exists.** herdr recognises a coding agent by watching the terminal of a
pane it owns. Our columns are toggleterm buffers inside one Neovim process, so
from herdr's side the whole editor is one pane "running an editor" — up to nine
live agents it cannot see, count, or tell you are blocked.

**This is not the rejected direction.** It exports state *outward* to the
terminal runtime. It still reads no API key, renders no chat and wraps no CLI —
the AI-is-a-CLI-in-a-column rule is untouched. Do not delete it as "an in-editor
AI integration".

**Gate.** Every *reporting* entry point is a no-op unless a backend owns this
terminal (`M.backend()`, see *Two backends*): for a herdr server, `HERDR_ENV=1`,
`HERDR_SOCKET_PATH` and `HERDR_PANE_ID` all present (the exceptions: `M.remote`, and
`child_env(n)`'s `NVSINNER_COLUMN` — both serve the agent bridge off herdr too) — the same guard herdr's own shipped
integrations use. `:NvSinnerMenu` → "herdr reporting" turns it off on top of
that; "herdr detail" picks `state` (lifecycle only), `tokens` (+ per-column) or
`full` (+ title and state labels).

**One agent per pane.** herdr keys agents by pane id, so N columns necessarily
roll up into ONE reported agent. `M._payload()` is the single place that rule is
written down, and it is pure so the spec can pin it: **attention wins** — any
column awaiting makes the pane `blocked`, else any working makes it `working`,
else `idle`; no live column at all yields `nil`, which means *release our
authority and let herdr go back to screen detection*. Per-column detail rides
along as `report_metadata` tokens `j1`…`j9`.

**Push, never poll.** State arrives on the `User NvSinnerAgentState` channel
that `ai-activity.lua` and `ai-sessions.lua` emit on. A sweep over terminal
buffers is the design that was already ruled out for activity detection, and
`M.snapshot()` → `status_of` → `tail()` *is* such a sweep — so the only timer in
this module is a **coalescer armed by an event**. That also makes coalescing
mandatory rather than an optimisation: herdr tracks one agent per pane, so N
column events collapse into one frame by definition.

**Reads the cockpit through `agents.snapshot()`, never `refresh()`.** `refresh()`
rewrites the modal's item list *and* its layout, and `ui.sel` is a positional
index into that list — refreshing from outside can shift rows under a screen
nobody repainted and make the next `<CR>`/`d` act on a different agent than the
one shown. `snapshot()` is the pure half, extracted for exactly this.

**Env isolation (`child_env()`).** Columns otherwise inherit Neovim's
environment verbatim, including the *editor's* `HERDR_PANE_ID`. A CLI with a
herdr integration installed (claude ships one) then reports its own session
against the editor's pane — every column overwriting the last, and herdr later
restoring a mis-attributed session into a plain shell. `child_env()` blanks the
five `HERDR_*` vars for the child; `jobstart`'s `env` cannot delete a variable,
and `clear_env` would mean rebuilding `PATH` by hand, so empty strings are the
mechanism — they fail herdr's `== "1"` / non-empty guards, which is all its
clients check. Gated on env **presence**, not on `M.enabled()`: the
mis-attribution happens whether or not we report, so turning reporting off must
not re-open it. `lua/plugins/terminal/toggleterm.lua` **pulls** the table
(`child_env()` for `<leader>t` terminals, `child_env(n)` for AI columns, which
adds the bridge's `NVSINNER_*` vars — see *Agent-to-agent bridge* below); core
never requires the plugin.

**Two backends — `M.backend()`.** The Herdr desktop app does **not** run its
terminals in `herdr server`: they live in herdr-core (`hc`), which sets
`HC_TERMINAL_ID` / `HC_TERMINAL_SOCKET` and never `HERDR_*` — so on the app the
herdr gate above stays shut. `M._hc()` is the second gate (both vars non-empty);
`M.backend()` answers `"herdr"` (wins when both are present: `HERDR_*` means a
herdr server owns the pane), `"hc"` or nil, and `M._self_key()` is this editor's
address in it (pane id or hc terminal id) — the discovery record's name and the
`<addr>/jN` prefix. Under hc:

- **The report is an OSC 7501 sequence**, written to our own terminal with
  `nvim_ui_send` (what the built-in OSC 52 clipboard uses) through `M._emit`,
  the one terminal-writer specs swap. `nvim_ui_send` reaches every UI that
  writes to a tty, so it writes only with **exactly one** attached
  (`M._tty_ui`): none (a GUI counts as none) means nothing to write through,
  two would put our records on a second terminal (`nvim --remote-ui`). With no
  tty UI a flush does **not** arm the retry backoff (that would re-snapshot
  forever); `UIEnter`/`UILeave` forget what was written and re-send the whole
  picture. A failed write with a UI attached backs off like a failed socket
  send. Limit: a lone remote UI in another terminal still gets the records.
  "herdr detail" does not apply: hc always gets the rollup plus the records.
- **hc keeps one record per id**, so each column is reported on its own beside
  the rollup: root `state=<rollup>:app=nvsinner`, `id=jN:state=<s>:app=<cli>`
  per live column, `id=jN:state=clear` for one that went away, everything
  cleared on release. `M._hc_frames` builds them (pure); only records whose body
  changed since the last frame are written.
- Probed against herdr-core 0.9.5 (2026-10-31) on throwaway terminals: pairs
  are `:`-separated (`;` is ignored); `state=clear` removes a record; a report
  carrying an unknown key (`title`) is dropped **whole**, so only `state`,
  `app` and `id` are sent; `msg` never surfaced in `hc get` and is not used.
  End to end: a real-UI Neovim in an hc terminal showed the rollup plus `j2`
  and `j3` as their own records, and its discovery record vanished on exit; a
  `nvim_ui_send` from `VimLeavePre` still reaches the tty, so the release's
  `state=clear` lands. A message sent with `HC_TERMINAL_ID` blank arrived with
  no `<hc from=…>` tag (receiver: a plain program; an agent receiver untested).
- **Env isolation** (the hc half of *Env isolation* above) blanks `HC_TERMINAL_ID` in columns (an agent there could
  otherwise `hc send $HC_TERMINAL_ID …` into Neovim, and an `hc run` from a
  column would become the editor's child) and hands the editor's id over as
  `NVSINNER_HC_TERMINAL`. `HC_TERMINAL_SOCKET` stays: it names the runtime,
  not this terminal.

**Protocol findings** (probed on NVIM 0.12.3 against herdr 0.9.1, protocol 22):

- **One request per connection.** A second frame written to the same socket is
  accepted by `chansend()` but never answered and never applied. A persistent
  channel looks like it works — `report_agent` lands and `report_metadata`
  silently vanishes. Every call opens its own connection, as herdr's own hooks
  do.
- `sockconnect()` **throws** on failure (`Vim:connection failed`), and
  `chansend()` on a dead id throws `E900`, despite `:help` saying they return 0.
  Both are `pcall`-wrapped.
- A report **is** accepted on a pane whose foreground process is not a shell,
  and takes over from screen detection — verified end to end against a live
  server on an agentless pane, then released cleanly.
- `report_metadata` tokens **merge across sources**; nulling ours leaves another
  integration's tokens standing. `release_agent` drops the lifecycle authority
  but leaves title/labels/tokens, so `M.release()` clears its own metadata first.

**Failure is silent by design.** A herdr server that went away must be
indistinguishable from no herdr: sends are `pcall`'d, failures re-arm a widening
backoff, and nothing ever toasts — a retry loop that notified would nag straight
past the `quiet` setting (the same reasoning as `version.lua`'s offline launch).

**Why the rollup is the ceiling, not a shortcut** (measured 2026-09-20 against
herdr 0.9.1, on an idle shell pane, released afterwards):

- Reporting agent A from source `probe-a`, then agent B from a DIFFERENT source
  `probe-b`, against the same pane leaves **one** entry in `agent.list` — B
  replaced A. Same source with a second name replaces it again. So it is one
  agent per pane, **last writer wins, regardless of source**. Per-column agents
  would require per-column *panes*, i.e. moving the CLIs out of the editor.
- A REPORTED agent is **not addressable by name**: `agent.get` /
  `herdr agent get <name>` answers `agent_not_found` while `agent.list` is still
  showing that agent on the pane. Name targeting works for agents herdr detected
  itself. That is why `bin/nvsinner-herdr` exists at all, and why nothing here
  should be documented as reachable via `herdr agent prompt`.
- `pane.release_agent` is subject to the same `seq` watermark as a report: a
  release carrying a LOWER seq than the last report is accepted (`ok`) and
  silently ignored. `herdr pane release-agent` on the CLI generates its own seq,
  so it cannot undo a state reported with a large one. `next_seq()` here is
  monotonic across the module's whole lifetime for exactly this reason — never
  give release its own numbering.

**Honest limit.** What we report is only as good as `agents.status_of()`, whose
per-CLI screen signatures are field-verified, not test-verified. `blocked` is a
heuristic, not a guarantee.

### Discovery + remote control — `M.remote` and `bin/nvsinner-herdr`

Reporting lets herdr *see* the columns; this lets anything inside herdr (or the Herdr app) *drive*
them. Neovim always listens on `v:servername`, so a client in another pane can
go pane id → socket → column.

**Why a file and not a token.** Token values are **truncated at 80 characters**,
silently — the server still answers `ok`. The default socket path is ~108, so
`v:servername` can never ride in a token. `M.publish()` writes a discovery
record at `stdpath("state")/herdr/<pane>.json` (directory `0700`) holding the
servername, pid, cwd and pane; the token carries only the **pid**, which is
short, identifies the instance, and is worth seeing in herdr's UI. The record is
published at startup (see *Agent-to-agent bridge*), refreshed on every report,
and removed on `VimLeavePre`. `stdpath("state")` follows `NVIM_APPNAME`, so the
client looks for a pane's record under every `$XDG_STATE_HOME/*/herdr/` (the one
with a live socket wins) — this config also runs as plain `nvim` on the dev
machine.

**Why Neovim's own socket.** Neovim creates socket files `0755`, so a socket of
ours in a shared directory would be world-connectable. The default one is
protected by its `0700` parent directories, so we reuse it rather than calling
`serverstart()` on a path of our own.

**`M.remote(path)` takes a request FILE, not a request.** The client writes
`key=value` header lines, a bare `--`, then the free text verbatim. That way a
multi-line prompt never has to be escaped into a Vim expression, and the only
interpolated value is a path the client made. Actions: `list`, `focus`, `send`,
`read`, `status`, `prompt` — an allowlist, and an unknown one is refused. `json=1` returns the same
shape encoded, so the shell client needs no JSON parser.

`M.remote` is deliberately **not** gated on `M.enabled()`: a client may hold the
socket while this editor reports nothing. It is an API surface, **not a security
boundary** — anything holding that socket can already evaluate arbitrary code
here. Do not document it as a sandbox.

`send` goes through `ai-sessions.send_to`, so the **never-auto-submit** contract
holds unchanged: the text lands in the CLI input and no carriage return follows.
The TEXT can't smuggle one in either: every typing action refuses control
characters (`control_chars`) other than newline and tab — a bare CR is an Enter
(it would run a line in a shell column), and ESC can close the bracketed paste
early so a CR after it submits. CRLF is normalised to LF first. While a
prompt's Enter is pending (`M._inflight[n]`), `send` is refused too
(`agent_busy`): anything typed inside the gap would be submitted with it. The
in-editor bridge (`<leader>as/ab/ad`, Ask-AI) is **not** checked against it — a
human sending within the same 200 ms is accepted as a known gap.

`prompt` is the **one** action that submits, and the only written exception to
never-auto-submit: an agent asking another agent has no human at the far end to
press Enter. The text goes through `send_to`; the Enter is a **second**
`chansend`, deferred `SUBMIT_MS` (200 ms) — sent in the same burst, a TUI with
paste detection (claude) folds it into the paste as a newline. Like herdr's
`agent prompt`, a column whose status is `awaiting` is refused with
`agent_blocked` **before** anything is typed, since that Enter would answer the
dialog — and re-checked when the Enter is due, so a dialog that appeared inside
the gap leaves the text unsubmitted. That check is `agents.lua`'s screen
heuristic: a dialog it misses still takes the Enter as its default answer.
Also refused before typing: a plain-shell column (`not_an_agent` — the Enter
would hand the text to a shell, and backticks or `$(…)` in a prompt would run),
a column whose previous Enter is still pending (`agent_busy` — two prompts
inside the gap would merge, then a bare Enter would follow), and a column whose
state can't be read (`agent_unknown` — the guards fail closed). `status` maps `agents.status_of` onto herdr's words (`awaiting` →
`blocked`, else `working`/`idle`, `unknown` for a dead or missing column), so a
client waits on a column with the same `--until` states as on a herdr agent.
`status` with `fresh=1` answers `started` only once the column wrote output
**after** the last prompt's Enter (`ai-activity.last_output` vs
`M._submitted[n]`, cleared when each prompt starts), else `pending`, and
`not_submitted` when the Enter was skipped for a dialog (`M._skipped[n]`):
typing the text redraws the CLI's input line, which alone reads as `working`
for `IDLE_MS`, so plain status would let `prompt --wait` pass on the echo of a
prompt whose Enter was never written. It does **not** catch a TUI that folds
the Enter into its input as a newline: that redraw is output after the Enter
too. The `submitted` reply goes out before the Enter is written; only
`--wait` confirms it.
`list` carries the editor's `pane` so a client can build `pane/jN` addresses.

`read` trims the blank tail **before** taking the last N lines. A terminal buffer
is a full-height grid, so a column that has not filled its screen yet keeps its
output at the top with blank rows under it — tailing first returns nothing.

### Agent-to-agent bridge

`bin/nvsinner-herdr` is also how agents talk to each other — column ↔ column,
column ↔ herdr agent, editor ↔ editor — with one address scheme: `jN` (a column
of the editor the caller runs in, via `$NVIM`, which Neovim sets in every
terminal it spawns), `<pane>/jN` (a column of the editor registered for that
herdr pane or hc terminal, via the discovery record), a `w*:p*` pane id
(passed to `herdr agent`), anything else (under the Herdr app with no herdr
server owning the pane: an hc terminal, through `hc get/send/wait/read`; else
`herdr agent`). For hc, `prompt` is `hc send` (it presses Enter itself after
~3 s of quiet and refuses a blocked program, exit 9 → our 3; hc's 3/11
not_found/finished → our 4), refused first for a terminal reporting no agent
status (`not_an_agent` — a plain shell would run the text, `$(…)` included,
whatever prefix it carries; `peers` hides the same ones), `--wait` maps
`started:false` to `agent_prompt_stalled` (3) and a check-in (`ended:false`) to
124; `send`, `focus` and `--until` are refused (hc has no type-without-Enter,
no focus, and its wait ends at the first non-working state).
Verbs mirror herdr's: `peers`, `whoami`, `prompt [--wait]`, `send`, `wait
[--until]`, `read`, `status`, `focus`; `--skill` prints an agent-facing guide
(the one copy of it — no prompt-library entry duplicates that text).

- **The socket rides under `NVSINNER_*` names.** Under herdr `child_env(n)`
  still blanks the five `HERDR_*` vars, and adds `NVSINNER_HERDR_SOCKET`,
  `NVSINNER_HERDR_PANE` and `NVSINNER_COLUMN` (under hc: `HC_TERMINAL_ID`
  blanked, `NVSINNER_HC_TERMINAL` added) — all `""` where they do not apply,
  because they are inherited and an editor nested in a column would otherwise
  pass the outer column's address on (with no backend `child_env()` is `nil`,
  so there a nested editor's `<leader>t` terminals still inherit it).
  herdr's hooks never
  read those, so the mis-attribution stays closed. The client puts
  `HERDR_SOCKET_PATH` back for its own `herdr` subprocess only, **never a pane
  id**. With no backend `child_env(n)` sets `NVSINNER_COLUMN` and clears the two
  herdr keys, and `child_env()` stays `nil` — column-to-column needs no herdr.
- **Waiting on a column is client-side polling** (`status` every 0.5 s, bounded
  by `--timeout`). The editor-side rule — no free-running timer in this module —
  is untouched: the loop lives in the client process. `prompt --wait` copies
  herdr's gate on `fresh` status: the column must produce output after the
  Enter within 5 s, or the client exits `agent_prompt_stalled` (3); an Enter
  skipped for a dialog exits `agent_blocked` (3). `--timeout` bounds the whole
  wait, gate included. A column only reports `working`/`blocked`/`idle`, so
  `--until done|unknown` is refused for one (herdr agents only). A wait ends
  with 4 when the editor can't be reached or answers outside the vocabulary
  (bash drops `set -e` inside `$(…)`, so `column_status` propagates the failure
  by hand), and 124 on `--timeout`.
- **An editor's pane is never a herdr target.** Its only herdr "agent" is our
  rollup, and `herdr agent prompt` there would type into Neovim itself. The
  client resolves every herdr address (pane id **or name**) through `agent get`
  first, then refuses a pane with a live discovery record or an agent named
  `nvsinner`, pointing at `<pane>/jN`; `peers` hides those panes. Under hc a
  terminal whose foreground is `nvim`/`vim` (or whose 7501 app is `nvsinner`)
  is refused **without** needing a record — a plain or older editor, or one on
  another machine, has none, and `hc send` would type into normal mode. The record is
  therefore published **at startup** whenever a backend is present — not only after
  a report flushed, and not gated on "herdr reporting" — or a guard that depends
  on it would open whenever reporting is off. Only once a UI is attached
  (`UIEnter` when none is yet): a headless run in the same pane (a test, a
  script) would overwrite the live editor's record and may exit without taking
  it back.
- **Sender tag + self-guard.** `send`/`prompt` prefix `[from <whoami>]` so the
  receiver can reply; messaging your own address is refused.
- Probed 2026-10-31 (client 0.9.5, server 0.9.1, protocol 22): `herdr agent
  read` answers plain text, not JSON; `agent list` / `agent get` answer JSON;
  `peers`/`status`/`read` against the live server from a simulated column
  (HERDR_* unset, `NVSINNER_HERDR_SOCKET` set) worked read-only. `prompt` to a
  herdr agent is a passthrough to `herdr agent prompt` and was **not** fired at
  a live agent.

Spec: `tests/core/herdr_spec.lua`. `M._send` is the one socket toucher and
`M._emit` the one terminal writer; both are swapped by table field in every
test, so the suite never opens a connection or writes an escape sequence (and
`tests/minimal_init.lua` clears `HERDR_*` / `HC_TERMINAL_ID` for every spec);
the hc client runs against a fake `hc` on `PATH`; the
remote specs drive `M.remote` against real terminals, and one runs the real
client against this editor through `$NVIM` (async — a blocking `system()` would
hold the loop the callback needs).

## Inline AI completion — `ai-complete.lua` (required from `init.lua`)

The **one deliberate exception** to "no in-editor AI / never read an API key".
Copilot-style ghost-text code completion, served **exclusively by OpenCode
Zen** — the "Go" plan is the ONLY supported provider. The endpoint speaks the
OpenAI chat/completions shape, but auth, the model curation, the response
quirks (`reasoning_content` eating the token budget) and the usage-cap
handling are verified against OpenCode Zen alone; `$OPENCODE_ENDPOINT` is an
unsupported escape hatch, not a provider switch. It is a NATIVE module (no
plugin) and is distinct from the agentic AI terminal column: that column stays
for "building big things", this completes code inline in the buffer you're
editing.

- **Fastest verified model as default; the picker only offers the safe set** —
  `M.model()` resolves with precedence **`$OPENCODE_MODEL` (launch override) >
  persisted `settings.ai_model` (the `:NvSinnerIA` picker) > `M.DEFAULT_MODEL`
  (`minimax-m2.5`)**. `M.SAFE_MODELS` = { minimax-m2.5, minimax-m2.7, glm-5.2 }
  is the verified-safe, speed-ordered set — every id survived a **5-run probe**
  (2026-07-09; Lua + TypeScript completion payloads, sequential timing) with
  clean code-only content on every run: minimax-m2.5 ~4.1s avg (fastest —
  `M.MODEL_NOTES` marks it "recommended" in the picker), minimax-m2.7 ~4.7s
  (never emits reasoning — the steadiest), glm-5.2 ~5.4s (1.5–10.6s swings +
  reasoning bursts near the cap). The other 17 Go-catalogue models are
  deliberately NOT offered: glm-5 / glm-5.1 / deepseek-v4-flash /
  deepseek-v4-pro / mimo-v2.5 / mimo-v2.5-pro return **empty content** (always
  or intermittently — `reasoning_content` burns `M.MAX_TOKENS`, `M._extract`
  gets nil → `kind = "empty"` → no ghost), kimi-k2.5/k2.6 narrate prose,
  minimax-m3 emits `<think>` inside `content`, kimi-k2.7-code /
  mimo-v2-pro/omni / hy3-preview 4xx/5xx on the Go plan, and qwen3.7-max /
  qwen3.x-plus blow the 12s cap. **Model behavior drifts server-side** (glm-5.2
  measured ~2s clean at launch, ~5.4s with reasoning bursts on the re-probe) —
  re-verify the safe list when a model misbehaves. `M.MAX_TOKENS` is 512 for
  headroom. `M.fetch_models(on_done)` fetches the live Go-plan catalogue (`GET
  {base}/models`, cached; nil without a key); the picker intersects it with
  `M.SAFE_MODELS` — the catalogue filters for availability, it never ADDS
  models. Never read `reasoning_content` as the completion — it's the model's
  prose.
- **Manual trigger only** — insert-mode `<C-l>` (or `:NvSinnerComplete`) requests
  a suggestion at the cursor; cost is bounded by explicit triggers, which keeps
  the OpenCode Zen Go plan's usage caps predictable, so there is no
  type-ahead/debounced request path on purpose. `<C-l>` instead of the original
  `<C-g>`, which was terminal-fragile (a stray `Ctrl-Shift-G` inserts a literal
  "G"); `<C-l>` has no insert-mode default. `<Tab>` accepts (see cmp coexistence
  below), `<C-]>` dismisses; any cursor move / edit / `InsertLeave` also clears
  the ghost.
- **The API key is env-only** — read from `$OPENCODE_API_KEY` via `vim.env` at
  request time, NEVER hardcoded, persisted, or written to `settings/`. With no
  key the feature is a quiet no-op after a single WARN (the warn names OpenCode
  Zen and the `~/.zshrc` export, and `:NvSinnerIA` shows a footer hint with the
  same instruction). `$OPENCODE_MODEL`, `$OPENCODE_ENDPOINT`, and
  `$OPENCODE_FALLBACK_MODEL` override the defaults.
- **FIM context (minuet-ai / Copilot shape)** — `_build_context` sends the WHOLE
  file around the cursor as prefix + suffix, not a fixed line window. It fits the
  combined text into `M.CONTEXT_WINDOW` chars (16000) split by `M.CONTEXT_RATIO`
  (0.75 → prefix 3:1 over suffix, since what precedes the cursor matters more),
  char-based (`strchars`/`strcharpart`, multibyte-safe), keeping the prefix's
  tail and suffix's head when it overflows. Most files fit whole, so imports at
  the top are always included (the earlier 60-line window dropped them once the
  cursor was far below). The prompt (`_build_messages`) wraps this as
  `Language` / `File` (relative path) / `<PREFIX>…<CURSOR>…<SUFFIX>`. Input size
  barely affects latency here (verified: a 3.6k-token prompt is as fast as a
  70-token one — output generation dominates), so the big window is free.
- **Zero plugin dependency** — the HTTP call is `curl` via `vim.system` (same
  shape as `git-blame.lua` / `image-open.lua`), body on stdin so the prompt
  never appears in argv (the key still does, via the `-H "Authorization:
  Bearer …"` flag — visible to `ps` on this process only, same as any curl
  invocation with an inline auth header). `M._request(payload, on_done)` is
  the ONLY function that touches the network and is called **by table
  field**, so tests swap it — the suite never makes a real request.
  `M._classify(res)` turns a curl result into
  `{ ok, status, kind, text }` (`kind ∈ ok|timeout|curl|auth|rate|http|parse|
  empty|killed`), splitting the HTTP status off the `-w "\n%{http_code}"` tail.
- **Loading spinner** — while a request is in flight, a tiny non-focusable float
  in the top-right corner (where `toast.lua` toasts sit) shows an animated
  braille spinner + `AI completion…` (`NvAiLoading`, a carbon `base09` blue chip,
  distinct from ai-activity's pink terminal-busy chip), so the ~2–4s wait isn't a
  dead pause. Opened with `enter = false` + `noautocmd` so it never fires
  `InsertLeave`/`BufLeave` — the invalidate autocmd listens for those and would
  cancel the very request being awaited. Animated by a `vim.uv` timer whose
  handle lives on the durable `M._spin` (module table), stopped on every terminal
  outcome (`dispatch`), on any invalidate (cursor move / edit), on
  `set_enabled(false)`, and in `_reset`; a 429-with-fallback keeps it spinning
  through the retry. Seams: `M._loading_start/_loading_stop/_loading_active`.
- **Ghost paint discipline** — `render()` repaints via
  `nvim__redraw{ win, valid = false, flush = true }` (pcall — private API —
  with a `redraw!` fallback) immediately AND once more on the next main-loop
  tick (nvim-cmp's `misc.redraw(true)` shape). Probed on 0.12.3: insert mode
  repaints scheduled virtual text on its own (copilot.lua/minuet force no
  redraw at all), but a single flush inside the same K_EVENT can be held back
  by the TUI layer (iTerm2 + `'termsync'`/DEC 2026 synchronized output) until
  the next keystroke — the next-tick flush releases it. Actual painting (not
  just extmark existence) is pinned by a real-grid PTY spec.
- **Superseded results are dropped** — a generation counter plus `M._job:kill`
  on the next trigger / `CursorMovedI` / `TextChangedI` / `InsertLeave` (same
  discipline as `git-blame.lua`), so ghost text never paints under a moved
  cursor. Accept is **anchor-guarded**: it injects text only if the cursor still
  sits exactly where the suggestion was requested (`nvim_buf_set_text`).
- **Comment-only trigger line → replace on accept** — when the trigger line is a
  bare comment (`M._is_comment_line`: the buffer's static `commentstring` split
  on `%s` → leader, matched against the line's first non-blank run; no
  ts-context-commentstring in this repo, plain patterns are house style), the
  ghost previews as a **block below** the comment (`M.COMMENT_PREVIEW = "below"`,
  a one-word switch back to inline) and accept **replaces the whole comment line**
  with the suggestion (`nvim_buf_set_lines`, verbatim) instead of inserting after
  it, so `// create an arrow function` + `<Tab>` becomes the function. The flag
  is re-tagged onto `M._suggestion` **after** `render()` (which rebuilds it
  wholesale). Seam: `M._is_comment_line(buf, row)`.
- **Accepted code is washed like an AI edit** — every accept flashes the inserted
  rows in the accent via `ai-edits.M.flash` (below), cleared on the first typed
  letter — the same "AI wrote this" cue as the terminal column, reused rather
  than re-implemented.
- **Errors never fail silently, and honour `quiet`** — feature-affecting
  failures use WARN (which passes the quiet filter); an empty completion emits a
  brief INFO toast ("nothing to suggest") — INFO so `quiet` can still mute it,
  but a manual trigger is never a silent no-op you can't tell from a bug. A
  401/403 warns about the key and enters a short
  cooldown; a 429/usage-limit retries once with `$OPENCODE_FALLBACK_MODEL` if
  set, otherwise warns and pauses ~5 min (`M._cooldown_until`, a timestamp
  compare — no timer). Missing curl / no key warn once.
- **Ghost-text accept yields to nvim-cmp** — `completions.lua` uses
  `cmp.mapping.preset.insert`, which does NOT map `<Tab>`, so overloading it is
  safe: the `<Tab>` map is an expr that returns `<Cmd>…accept()<CR>` (so the
  buffer edit runs outside expr textlock) and accepts ONLY when a suggestion is
  pending AND `cmp.visible()` is false; otherwise it falls through to a literal
  Tab.
- **On/off is one persisted setting** — `ai_complete` in `settings.lua` (default
  `true`; the menu row cycles it), applied via `M.set_enabled(v)`. `M.toggle()`
  / `:NvSinnerCompleteToggle` flip it live and persist. `NvAiGhost` is a carbon
  `base03` italic group re-applied on `ColorScheme`. Seams: `M._ns`,
  `M._pending()`, `M._cooldown_active()`, `M._reset()`, and the pure
  `M._build_context/_build_messages/_build_payload/_extract/_classify`. Spec:
  `tests/core/ai_complete_spec.lua`.

## Theme — carbon (oxocarbon / IBM Carbon port)

- Active colorscheme: **carbon**, a self-contained port of oxocarbon.nvim
  (Nyoom Engineering, inspired by the IBM Carbon Design System) — industrial
  grayscale core, blue-forward accents, color only where it carries meaning.
  No external theme plugin; the design doctrine is documented in `carbon.lua`
  itself.
- **Three files, one palette:** `lua/core/carbon.lua` holds the base16 role
  palette (`base00`…`base15`, `blend`, `lift`; one role table per background
  theme, below) and is the SINGLE source of truth — the colorscheme, the core
  modules, and every UI chrome spec `require` it; raw hexes never appear in
  consumers.
  `colors/carbon.lua` is the real colorscheme (`:colorscheme carbon`) applying
  the full highlight→role mapping (editor UI, syntax, treesitter, diagnostics,
  diff washes, markdown, telescope/cmp/notify/neo-tree, terminal ANSI).
  `lua/plugins/ui/theme.lua` is a local virtual lazy spec (`lazy = false,
  priority = 1000`) whose only job is applying it at startup.
- Key roles (dark): bg `base00 #161616`, panels `base01 #262626`, body text
  `base04 #d0d0d0` (never pure white), comments `base03 #525252` italic, floats
  recessed on `blend #131313` with **invisible borders**, focused-pane lift
  `lift #1c1c1c`. The NvSinner modals (`:NvSinnerMenu`/`Help`/`Prompts`/
  `Symbols`/AskAI) sit on the darker `shade #0d0d0d` surface
  (`NvMenuNormal`/`NvMenuBorder`, solid on purpose — like `NvMenuSel`, the
  contrast survives transparent mode) and dim the editor behind them via
  `backdrop.lua` (a full-screen non-focusable `backdrop`-black float at
  `winblend` 60, one zindex layer below the modal, torn down by a `WinClosed`
  autocmd on the modal window). Telescope's adaptive search surface follows
  the same rule: solid `blend` results, a darker `shade` preview, and a backdrop
  only when a preview exists (the small `vim.ui.select` dropdown stays exempt).
  Identity accent: `base09 #78a9ff` (blue);
  attention/modified: `base10 #ee5396` (magenta); busy chip: `base12 #ff7eb6`
  (pink); focused terminal bar: `base11 #33b1ff` (carbon's terminal-mode
  accent).
- Chrome highlights are re-applied via `ColorScheme` autocmds so they survive
  colorscheme reloads and lazy-loaded plugins.
- **Background themes** — `M.themes` / `M.theme_names` in `carbon.lua` name
  every full role table selectable from `:NvSinnerMenu` "Background theme", each
  named after the scheme it ports (the list and the dark/light split live in
  `M.theme_names`: `:lua =require('core.carbon').theme_names`; `carbon` is the
  reference, `M.dark`, and `carbon-light` the historic light variant,
  `M.light`). Each registry entry maps the
  name to its role table (`palette`) and its `vim.o.background` `variant`;
  **public names carry hyphens and role tables underscores** (`rose-pine` →
  `M.rose_pine`), because a hyphen is not a Lua identifier — `palette` is the
  bridge. Every palette fills the EXACT role set of `M.dark`
  (pinned by `tests/core/carbon_spec.lua`) with carbon's role semantics —
  base09 identity, base10 attention, base12 busy — so every consumer works
  unchanged. `M.theme()` resolves the flag (`vim.g.nvsinner_theme` /
  `$NVSINNER_THEME`, unknown → `"carbon"`; the legacy
  `nvsinner_background`/`$NVSINNER_BACKGROUND` flag still maps
  light→`carbon-light` when no theme flag is set), `M.colors()` selects the
  palette from it, and `M.background()` returns the active theme's variant
  (what `theme.lua` boots `vim.o.background` with). Switching is live:
  `settings.set("theme", …)` → flag + `:colorscheme carbon` → every
  ColorScheme consumer retints. Accent packs overlay by the theme's
  dark/light variant, so `blue` (the empty pack) shows each theme's own
  signature accent and the other packs apply their generic overrides. New
  themes are **appended to their variant's group** in `M.theme_names` (dark
  first, then light, so cycling with `h`/`l` does not flash the background
  back and forth) — `tests/core/menu_spec.lua` pins `carbon`/`onedark` as the
  first two entries of the cycle.
- **`cursor` is not a one-to-one port.** Its surfaces are those of Cursor's
  bundled "Cursor Dark High Contrast", but keywords use the shared blue `base09`
  instead of Cursor's salmon, which would read as an error next to `base10`.
- **Retired theme names resolve, they do not break** — `M.theme_aliases` maps
  the nine invented names the themes originally shipped under
  (`moon`→`carbon-light`, `onedusk`→`onedark`, `mocha`→`catppuccin-mocha`,
  `kyoto`→`tokyonight`, `fjord`→`nord`, `monolith`→`monokai`,
  `briar`→`rose-pine`, `grove`→`everforest`, `neon`→`cyberdream`).
  `M.resolve_theme(name)` is the one resolver — alias lookup, then registry
  membership, `nil` for anything unregistered — and `M.theme()` reads every
  flag through it, so a hand-set `vim.g` and `NVSINNER_THEME=kyoto nvsinner`
  both still work. `settings.load` additionally REWRITES the persisted value
  through it, so the JSON heals and `:NvSinnerMenu`'s cycle lands on the right
  row. **Rename a theme and you add an alias** — dropping one silently falls a
  user's saved choice back to `carbon`.
- **The light variants invert the foreground ramp**, and this is the one place
  a light palette can be got wrong while still filling every role slot: above
  `base02` the ramp walks toward BLACK, so `base03` (muted comments) is the
  LIGHTEST foreground, `base04` body text, `base05` darker still (it must read
  on the recessed `blend`), `base06` the dark extreme. `blend`/`shade` stay
  recessed, i.e. darker than `base00`. A light port may also darken an accent
  one step: the statusline mode chips paint `base00` text on a solid accent,
  and `base00` is near-white here, so a pastel accent swallows the label. The
  contract is stated in `carbon.lua`'s header and enforced by
  `tests/core/carbon_spec.lua` ("light themes follow the inverted foreground
  ramp"), which exists because the original `moon` palette had it backwards —
  near-black comments shouting over the code they annotate.
- **Feature flags** (resolved by `carbon.lua`; `vim.g` wins over env, which
  wins over the persisted `:NvSinnerMenu` value seeded by `settings.lua`):
  `vim.g.nvsinner_theme` / `$NVSINNER_THEME` (background theme, above;
  `"carbon"` default), `vim.g.nvsinner_transparent` /
  `$NVSINNER_TRANSPARENT` (drops every full-surface bg — editor, floats,
  panels — while chips/bars stay solid for legibility; `ui-touch.lua` also
  drops its focus lift and dim-bar strip in transparent mode),
  `vim.g.nvsinner_accent` / `$NVSINNER_ACCENT` (accent pack, below),
  `vim.g.nvsinner_folder` / `$NVSINNER_FOLDER` (neo-tree folder color pack,
  below), and the four single-role slot flags
  `vim.g.nvsinner_notif|variables|strings|functions` /
  `$NVSINNER_NOTIF|VARIABLES|STRINGS|FUNCTIONS` (below). Documented for users
  in `docs/settings.md` *Theme options (carbon)*, which also carries the glass→carbon
  migration steps.
- **Accent packs** — `M.accents` in `carbon.lua` defines four selectable
  identity accents (`blue` default / `magenta` / `green` / `purple`, IBM
  Carbon tones). A pack overrides ONLY the identity text-accent pair (`base09`
  and its pale companion `base15`) in `M.colors()`; gray surfaces
  (`base00`/`base01`/`base02`, `blend`, `lift`) never change. Because every
  consumer re-resolves `M.colors()` on `ColorScheme`, switching the accent is
  just `vim.g.nvsinner_accent = <pack>` + `:colorscheme carbon` (which is what
  `settings.lua` does).
- **Colour math** — `M.hex2rgb` / `M.rgb2hex` / `M.mix(bg, fg, alpha)` live in
  `carbon.lua` (pure, no requires of its own, so no cycle) and are the one
  implementation behind `ai-edits.lua`, `statusmark.lua` and `wallpaper.lua`
  (wallpaper's own `M.mix` is a different, quantizing rgb-triple function).
  Spec: `tests/core/carbon_spec.lua`.
- **Single-role color slots** — `M.slots` / `M.slot_choices` in `carbon.lua`
  generalize the pack idea to element classes that take ONE color: `notif`
  (the NotifyINFO* toast accent — WARN/ERROR keep their semantic colors),
  `variables` (Identifier + `@variable*`/`@parameter`/`@field`), `strings`
  (String/Character), `functions` (Function + the whole
  `@function*`/`@method` family). Choices are role names (`accent` follows
  the accent pack, plus teal/aqua/magenta/pink/green/purple/plain);
  `"default"` makes `M.slot_color()` return nil and the colorscheme keep its
  stock per-group roles (functions stock is a deliberate MIX of roles, which
  is why stock can't be expressed as a single choice). Flags:
  `vim.g.nvsinner_<slot>` / `$NVSINNER_<SLOT>`, persisted via `:NvSinnerMenu`.
- **Folder color packs** — `M.folders` in `carbon.lua` maps a pack name
  (`accent` default / `teal` / `aqua` / `pink` / `green` / `purple` / `gray`)
  to a **role-name pair** `{ name, icon }` (roles, not hexes — so one table
  serves both variants and every accent pack). `M.folder_colors()` resolves
  the pair through `M.colors()`; `colors/carbon.lua` reads it for
  `NeoTreeDirectoryName` / `NeoTreeDirectoryIcon` on every apply. The stock
  `accent` pack reproduces the original look (name `base09` — follows the
  accent pack — icon pink `base12`); the others paint name + icon in one
  fixed accent, `gray` gives a monochrome tree. Like accents, only text
  accents change — never surfaces.

## Project identity — `project.lua` (required from `init.lua`)

Answers "which project is this window?" in the two places the user looks: the
**terminal tab** (`'titlestring'`, set in `core/options.lua` from `M.EXPR`) and
the **statusline** (a lualine component in `lua/plugins/ui/lualine.lua`).

- **CWD-anchored, not buffer-anchored.** NvSinner is launched as
  `cd myproject && nvsinner`, so the cwd's root is the "main folder" the name
  should report. A buffer-anchored `vim.fs.root(0, …)` would re-resolve per
  file and rename the window as you move around a monorepo.
- **`M.MARKERS` order is priority, not proximity** — and this is the
  non-obvious part. `vim.fs.root` loops the marker list and returns on the
  **first marker that matches anywhere in the upward walk** (verified in
  `runtime/lua/vim/fs.lua`: `for _, mark in ipairs(markers)` … `if #paths ~= 0
  then return`). It is NOT "innermost directory containing any marker".
  Keeping `.git` first is exactly what makes `cd packages/foo && nvsinner`
  inside a monorepo still report the REPO name; the manifests
  (`package.json`/`Cargo.toml`/`go.mod`/`pyproject.toml`) only apply when there
  is no repo at all. Reordering the list silently changes the title.
- **`M.EXPR` is the plain `%{…}` form, so `M.title()` must NOT escape `%`.**
  Measured on 0.12.3: `%{expr}` inserts its result **literally** (a file named
  `100%done` renders as `100%done`; escaping would render `100%%done`), while
  `%{%expr%}` re-parses its result as statusline items — which is why
  `filebadge.lua`'s `fragment()` *does* escape. The two forms have opposite
  escaping requirements; switching this module to `%{%…%}` means adding the
  escape back.
- Title layout is `<project> · <file> [+]` with the **project first**, so a
  narrow terminal tab truncates the file path rather than the identity — the
  whole point is telling two nvsinner tabs apart. Non-file buffers (dashboard,
  terminals) show the name alone.
- The root lookup is filesystem-only (no `git` subprocess) and **cached** until
  `DirChanged`, because `M.statusline()` is read from a lualine component and
  statusline components re-evaluate on every redraw (the same cost that got the
  AI badge removed from lualine). Seam: `M._reset()`.
  Spec: `tests/core/project_spec.lua`.

## Statusline shimmer + mark — `statusmark.lua` (NOT required from `init.lua`)

A subtle shimmer over the **whole statusline**: every gray text component
(branch, project, filename, the centered `‹ NvSinner ▏<project> ›` mark,
filetype, progress) is one segment, and ONE slightly brighter band sweeps the
bar left→right, then rests. The mode + location chips and diagnostics keep their
semantic colors and are not wrapped. A left click on the mark opens
`:NvSinnerHelp` (`M.click`, wired as the component's lualine `on_click`), and
the two icons at the left of the bar run a keymap on a left click —
`M.terminal_click` (`<leader>t`) and `M.agents_click` (`<leader>xa`), both built
by `M.map_click(lhs)`: `maparg` lookup, then the callback or a `<Cmd>…<CR>` rhs;
no-op when the map is absent. The agent-mode icon's `M.agent_mode_click` runs
`:NvSinnerAgentMode` instead of `map_click("<leader>ga")` **because** until
diffview loads that map is lazy.nvim's stub, which re-feeds the keys — clicked
from a focused AI column they would be typed into the CLI.
Required and started by `lua/plugins/ui/lualine.lua`'s `config()` (the shimmer
only exists when lualine does); layout/centring notes live in
`lua/plugins/ui/CLAUDE.md`.

- **Components hand lualine an expression, not text.** lualine computes its
  statusline in Lua and stores the result as a LITERAL string, and it does not
  escape what `fmt` returns. Each wrapped component gets `fmt = M.fmt(id)`,
  which stashes the component's text in `M._segs[id]` and returns `M.expr(id)`
  (`%{%v:lua.require'core.statusmark'.seg(<id>)%}`); Neovim re-evaluates
  `seg()` on every statusline repaint. An animation frame is then one
  `nvim__redraw{ statusline = true, flush = true }` (pcall, `redrawstatus`
  fallback — `:redrawstatus` misses repaints while focus is in a terminal, see
  *Agent activity*), never a lualine refresh of every component. `fmt` runs
  BEFORE lualine adds the icon, so icons keep their own colors.
- **The stash goes through `nvim_eval_statusline` first.** That un-escapes the
  `%%` lualine's `stl_escape` put into filename/branch AND resolves components
  that are statusline items rather than text — `progress` is literally `%3P`,
  which would otherwise print as-is. lualine calls `fmt` inside its
  `nvim_win_call` on the focused window, so `%3P` resolves for the right one.
  `seg()` then escapes `%` → `%%` again, because `%{%…%}` re-parses its result
  (the filebadge `fragment()` rule).
- **One band across many segments needs a shared coordinate — and the ids
  carry it.** One evaluation pass calls `seg()` for the visible segments in
  layout order, so **ids must ascend left→right** (lualine.lua assigns 1…6): an
  id that does not ascend means a new pass began. The running `offset` stitches
  the segments into one virtual line; the previous pass's width (`total`) is
  the sweep length. Gaps (icons, chips, the `%=` fill) are not counted — the
  band glides over the text and hops them. Hidden segments (a false `cond`)
  simply drop out of the pass.
- **Frames are a pure function**, `M._levels(n, t)`: the band travels at
  `M.SPEED` cells/s from `-BAND` to `n + BAND`, so a sweep lasts
  `M.sweep_ms(n)` — as long as the bar is wide, and the band's speed stays the
  same at any width. Intensity falls off linearly over `M.BAND` cells and is
  smoothstepped into levels `1..M.LEVELS`; outside a sweep everything is level
  1, so at rest each segment is one `NvStatusMark1` group.
- **Subtle by construction**: level 1 is `base03` mixed toward `base04` at
  `M.REST_MIX` (0.6 — near the bar's body gray, so text stays readable), and the
  peak **is** `base04`, so the band never outshines body text. Every group is
  italic on `bg = base00` (the surface lualine paints sections b/c and their
  y/x mirrors on — which is exactly why the `z` location chip is not wrapped),
  roles only, re-applied on `ColorScheme`.
- **Cheap by construction**: a sweep runs a `vim.uv` timer every `M.FRAME_MS`;
  when it ends the timer is re-armed as a **one-shot** `M.REST_MS` sleep, so
  there are zero wakeups between sweeps. `REST_MS = 0` makes it continuous. A
  frame is skipped while `mode() == "c"`. `FocusLost` stops the loop,
  `FocusGained` restarts it. The handle is anchored on `M._timer`.
- **Off by default, with the *Animations* setting.** `M.start()` does nothing
  while `vim.g.minianimate_disable` is truthy, so neither lualine's call nor
  `FocusGained` starts a timer; the bar stays on its rest frame. The module
  listens to `User NvSinnerSetting` (key `animations`) and follows the **flag**,
  not the event's value: off stops and rests, on starts. `ai-activity.lua`'s
  spinner is information, not decoration, and ignores this switch.
- **Measured in a real PTY** (160 columns): the bright cells walked from the
  branch (col 13) to the progress text (col 158) across sweeps; repaints keep
  flowing with focus inside a terminal; `seg()` is called **zero** times once
  the loop is stopped; and a real SGR mouse click on the mark opened
  `:NvSinnerHelp`.
- **`M.MIN_COLUMNS` (120) is shared with lualine** — the mark's `cond` and the
  left-hand project component's inverse `cond` both read it, so the project name
  shows exactly once at any width.
- `M.start()` is a no-op headless (`M._headless`, the `health.lua`/
  `version.lua` bail); only the Animations-switch specs stub that seam to run the
  timer. Seams: `M._headless`, `M._levels`,
  `M.sweep_ms`, `M.fmt`/`M.expr`/`M.seg`, `M._segs`, `M._sweep_t0`, `M.group`,
  `M.click`, `M._reset()`. Spec: `tests/core/statusmark_spec.lua`.

## Settings & menu — `settings.lua` + `menu.lua` (required from `init.lua`)

- `settings.lua` persists user choices as JSON in the distro's **`settings/`
  folder** (`stdpath("config")/settings/nvsinner-settings.json`, gitignored —
  next to the committed `settings/prompts.json`, so all user-tweakable state
  sits in one place; a pre-`settings/` cache under `stdpath("data")` is
  migrated on first load) and applies them: `theme` (background theme; a
  legacy persisted `background` key migrates to `carbon-light`/`carbon` on
  load, and a retired theme name is rewritten through
  `carbon.resolve_theme`) /
  `transparent` / `accent` / `folder` / `notif` / `variables` / `strings` /
  `functions` (carbon flags), `tree_side` (neo-tree position), `ai_side` (AI/vertical
  terminal column side), `inlay_hints` (LSP inlay hints — off by default, since
  they put virtual text on most lines; the applier calls
  `vim.lsp.inlay_hint.enable` across attached buffers, `lsp-config.lua`'s
  `LspAttach` reads it for buffers that attach later, and `<leader>lh` flips
  this same key so the toggle and the menu row can never disagree),
  `key_timeout` (`'timeoutlen'` — the prefix wait on
  `<leader>t`/`j`/`jx`/`f`; applied straight over `core/options.lua`'s 300 ms
  baseline in `M.setup`, since unlike the carbon flags it has no `vim.g`/env
  layer for `seed_flag` to respect), `quiet` (mute INFO-level `vim.notify`;
  WARN/ERROR always pass).
  **Required right after `core.options` in `init.lua`** so it
  can seed the carbon `vim.g` flags before lazy applies the theme — and it
  only seeds a flag when neither `vim.g` nor the env var is set, preserving
  the documented `vim.g` > env precedence. Every `M.set` persists, applies
  live (theme changes re-run `:colorscheme carbon`), and fires
  `User NvSinnerSetting` (`data = { key, value }`) so lazy specs react without
  eager requires: `toggleterm.lua` re-asserts its layout on `ai_side`,
  neo-tree reads `tree_side` on each `<leader>e`. The quiet wrapper is
  installed on `User VeryLazy` (after noice replaces `vim.notify`) and
  wraps/unwraps the *current* notify. `M.load({ file = … })` /
  `M.setup({ file = … })` are test seams (mirror `update.lua` / `health.lua`).
- `menu.lua` defines **`:NvSinnerMenu`** — a Mason-style floating modal over
  the settings. Keyboard: `j`/`k` (or arrows) move, `h`/`l` / `<CR>` /
  `<Space>` cycle a value, `1`-`9` jump (rows past 9 via j/k or mouse),
  `q`/`<Esc>` close. Mouse: hovering moves the selection onto the row under
  the pointer (`<MouseMove>`, same feel as the dashboard menu — the
  buffer-local map also shadows ui-touch's LSP-hover handler over the modal)
  and a click cycles the row (`<LeftRelease>` + `getmousepos`). The AI CLI
  picker carries the same hover/click behavior. Every change applies live and
  persists via `settings.set`. Rendering uses exact byte spans (the `▸` marker
  is multi-byte) with extmarks in the `nvsinner_menu` namespace; highlights
  are the fg-only `NvMenu*` groups (carbon roles, re-applied on `ColorScheme`;
  `NvMenuSel` keeps a solid `base01` wash on purpose, chips stay legible in
  transparent mode). The NvMenu* groups are shared with toggleterm's AI CLI
  picker so both read as one component. There is deliberately NO WinLeave
  auto-close: changing "AI column side" makes toggleterm jump windows to
  re-assert the layout, which would tear the modal down mid-interaction.

## Prompt library — `prompts.lua` + `settings/prompts.json`

- **`:NvSinnerPrompts`** (also `<leader>p`) — a Mason-style floating modal over
  the prompt library in `settings/prompts.json`: each entry shows its **title**
  plus a muted **description** row; picking one copies the full prompt to the
  **OS clipboard** (`+` and `*` registers, `pcall`-guarded for headless) with a
  `📋` toast and closes — the pm.sh/fzf flow (pick → clipboard → paste into the
  AI column's CLI). Keyboard mirrors `:NvSinnerMenu`: `j`/`k` (or arrows) move,
  `<CR>`/`<Space>`/`l` copy, `1`-`9` jump, **`e` opens the JSON for editing**,
  `q`/`<Esc>` close. Mouse: hover moves the selection, click copies. Styled
  with the same `NvMenu*` groups (re-declared locally so the module stands
  alone; identical values, so double-applying is harmless).
- **The library is plain JSON, edited by hand** (`e` in the modal or open the
  file): `{ "prompts": [ { title, description, content } ] }` where `content`
  is a string **or an array of lines** (arrays are easier to hand-edit). The
  file is re-read on every open, so edits show up without a restart; invalid
  entries are skipped and a missing/corrupt file degrades to an in-modal
  "No prompts found — press e" hint, never an error. `M.load({ file = … })` is
  the test seam (mirrors `settings.lua`).
- `settings/prompts.json` is **committed** (it ships eleven default prompts:
  PR description, strict code review, feature plan, bug fix,
  tests-from-pattern, commit message, refactor, explain code, docstrings,
  security review, git conflict resolution — all with `[PLACEHOLDER]` slots to
  fill after pasting); the `:NvSinnerMenu` cache next to it is **gitignored**.
  Only entries 1–9 get digit shortcuts; 10–11 are reached via `j`/`k` or mouse.

## Command palette — `help.lua` (required from `init.lua`)

- **`:NvSinnerHelp`** — a Mason-style floating modal listing the distro's own
  commands (title + muted description), **grouped into sections** (ai / editor /
  settings / maintenance / other — `SECTION_OF` maps each command, unknowns land
  in "other") with a muted `─ NAME ───` rule header per section; the layout is
  computed in `refresh()` (per-item `line` + a `line_map`) since headers make
  rows non-uniform. Selecting one (keyboard `<CR>`/`<Space>`/`l`, or a mouse
  click) **runs it and auto-closes** the modal, so it doubles as the
  discoverability entry point for the `:NvSinner*` surface. Discovered
  descriptions are sanitized (`strtrans` changing the string = the
  `nvim_get_commands` definition mangled multi-byte/`<...>` chars → blank);
  commands with rich descs get a `DESCS` override instead. Navigation mirrors
  the other modals: `j`/`k` (or arrows) move, `1`-`9` jump, hover moves the
  selection, `q`/`<Esc>` close. Same `NvMenu*` styling.
- **The list is self-maintaining**: `M.refresh()` (re-run on every open) scans
  `nvim_get_commands()` for names starting with `NvSinner` (excluding itself)
  — for Lua commands the returned `definition` field carries the registered
  `desc` (verified empirically), which becomes the description; a `DESCS`
  table overrides it where a keymap hint helps, and `EXTRAS` appends
  non-command entry points (`:checkhealth nvsinner`, and `:Undotree` — Neovim
  0.12's bundled undo browser, whose `cmd` is `"packadd nvim.undotree |
  Undotree"` because `run()` feeds it to a bare `vim.cmd`; `packadd` is
  idempotent, so the chained form is safe on every pick). A future
  `:NvSinnerFoo` shows up automatically with its `desc`.
- **`EXCLUDE` hides the AI commands** — `NvSinnerAskAI` / `NvSinnerComplete` /
  `NvSinnerCompleteToggle` / `NvSinnerPrompts` live inside the `:NvSinnerIA` hub
  (below), so the palette's "ai" section shows a single `NvSinnerIA` row instead
  of the scattered commands. The excluded commands still exist (keymaps + the
  hub call them); they're just skipped in `refresh()`.
- `M.run()` closes **before** executing on purpose: the target may open its own
  modal (`:NvSinnerMenu`, `:NvSinnerIA`) or window (`:checkhealth`) and must not
  land inside this float. It returns the command name (test seam).
- **The border title carries the version + update status** — built by
  `win_title()` from `core/version`: `"NvSinner commands · v1.0.0"` plus
  `· checking… / · update available / · up to date` once the check has state
  (nothing on idle/error). `M.open()` is one of the version check's two
  triggers (headless it no-ops), and a module-level `version.on_change`
  subscriber retitles the OPEN modal via `nvim_win_set_config`
  (`is_open()`-guarded + pcall for teardown races); a closed modal just gets
  its title rebuilt on the next open.

## AI hub — `ia.lua` (required from `init.lua`)

- **`:NvSinnerIA`** (`<leader>xi`) — a Mason-style modal that consolidates every
  AI entry point, so `:NvSinnerHelp` lists one `NvSinnerIA` row (see `help.lua`'s
  `EXCLUDE`). Two sections of rows, each carrying a `kind`:
  - **SETTINGS** — `AI completion` (`kind = "toggle"` → flips `settings.ai_complete`
    in place, same effect as `:NvSinnerCompleteToggle`) and `Model`
    (`kind = "select"` → opens a `vim.ui.select` model picker).
  - **ACTIONS** — `Ask AI` / `Complete at cursor` / `Prompt library` /
    `Clear AI session` (`kind = "action"` → runs `:NvSinnerAskAI` /
    `:NvSinnerComplete` / `:NvSinnerPrompts` / `:NvSinnerAIClear` and
    **closes first**, same rationale as `help.run()` — clear may open its own
    `vim.ui.select`).
- `M.activate()` dispatches by `kind`; `h`/`<Left>` = `activate_back` (flip / open
  picker for settings rows, no-op on actions). Same keyboard/mouse scheme,
  `NvMenu*` styling, and `backdrop.attach` as the other modals.
- **Model picker** — `open_model_picker()` calls
  `ai-complete.fetch_models()` (live Go catalogue, cached) then
  `vim.ui.select`; `M._model_items(catalog)` offers ONLY `ai-complete`'s
  verified `SAFE_MODELS` (speed-ordered, each with its `MODEL_NOTES` probe note
  — the fastest reads "recommended"): the catalogue intersects for
  availability but never adds unverified ids, and an empty intersection /
  missing catalogue degrades to the whole safe set. `M._choose_model(id)`
  persists `settings.ai_model` (what `ai-complete.M.model()` then reads) and
  re-renders — it's the test seam the picker callback routes through, so the
  choice logic is exercised without a real popup. Seams: `M.open/close/move/
  activate`, `M._rows/_model_items/_choose_model`.
- **Missing-key footer** — OpenCode Zen is the only supported provider; when
  `$OPENCODE_API_KEY` is unset at open time, the modal appends a `NvMenuWarn`
  (carbon `base10` attention) footer line with the `~/.zshrc` export hint.
  Evaluated once per `open()` (not per render) so the float height is stable.

## Document symbols — `symbols.lua` (required from `init.lua`)

- **`:NvSinnerSymbols`** / `<leader>cs` / `<leader>xo` — LSP document-symbols
  modal; pick a symbol to jump to it. `_flatten()` handles both LSP shapes
  (nested DocumentSymbol children indented, flat SymbolInformation;
  position-less entries skipped). The `nvsinner_symbols` float is nofile,
  non-modifiable, with cursorline; `run()` jumps the source window to the
  picked symbol; warns when no LSP client is attached.

## Word replace — `replace.lua` (required from `init.lua`)

- **`:NvSinnerReplace`** / `<leader>rw` (normal: the `<cword>`; visual: the
  selection) — the discoverable face of `:s`. A Mason-style modal titled with
  the target word offers four rows, each a verb: **Replace in file** (`f`,
  `:%s/…/g`), **Replace asking** (`c`, the `gc` flag — `y`/`n`/`a`/`q` per
  match), **One by one** (`o`, the native `cgn` + `.` flow), **Replace in
  project** (`p`, ripgrep under the project root). Picking a row always asks
  for the new word with `vim.ui.input` (pre-filled with the target, so it is an
  edit rather than a retype); an unchanged or empty answer is a no-op.
- **The letter shortcuts RUN their row** instead of only selecting it — the one
  place this modal departs from the house scheme (`menu`/`help`/`ia` digits
  only move the cursor). The rows are verbs and the modal exists to be one
  keystroke from intent to prompt. Digits keep the house behaviour, and `l`
  is deliberately NOT a run key here (it would shadow nothing, but the letters
  already cover it). `f`/`c`/`o`/`p` miss the modal's `j`/`k`/`q` maps; the
  spec pins that they stay unique and non-colliding.
- **Patterns are built with `\V` (very nomagic)**, and `\<…\>` boundaries are
  added ONLY for a bare keyword token (`^[%w_]+$`). Both halves matter:
  without `\V`, a target like `a.b` would match `axb`; with `\<…\>` forced onto
  `$5` or `path/to/x` the boundaries would either never fire or fire in
  surprising places, because they anchor between keyword and non-keyword
  characters. Replacements escape `\`, `&`, `~` and `/` — `&` is the whole
  match and `~` the previous replacement, so an unescaped `X&Y` silently
  expands. `M.pattern` / `M.replacement` are pure and specced against a table
  of adversarial targets.
- **Match counts come from the `n` flag, not the substitution's own report.**
  `:%s/…//gn` reports without substituting AND regardless of `'report'`
  (default 2 — so a one-line replace prints nothing to parse). Counting first
  is also what makes "no matches" a clean WARN instead of a caught E486.
  Every buffer-scoped `:s` runs under `keeppatterns` so the user's search
  register survives — except the `cgn` row, whose whole job is to SET `@/`.
- **The project path calls ripgrep directly, never `:grep`.** Neovim 0.12
  auto-detects `grepprg=rg --vimgrep -uu`, and `-uu` is `--no-ignore --hidden`
  — it would walk `.git/` and `node_modules/`. `M.search` spawns `rg` through
  `vim.system` with `--fixed-strings` (plus `--word-regexp`, mirroring
  `M.pattern`'s boundary rule), so `.gitignore` stays in force. Root comes from
  `core/project.root()` — the repo's only root helper, already cached and
  `DirChanged`-invalidated. rg exits **1 for "no matches"**, so only `code > 1`
  is an error.
- **Writing many files is gated behind a `vim.ui.select` naming the blast
  radius** ("2 matches in 2 files"), and the matches are parked in the
  **quickfix list** first — so a cancel still leaves something to inspect, and
  `<leader>xq` renders it in Trouble for free. This is the repo's first
  quickfix consumer.
- **`| update` inside the same `:cfdo` step is load-bearing, not tidiness.**
  `autoreload.lua` runs an unconditional `checktime` every second plus one on
  `BufEnter`, and its `FileChangedShell` sets `v:fcs_choice = "reload"` without
  looking at `'modified'` — the documented disk-wins trade-off. A buffer left
  modified-but-unwritten across a tick loses its replacements silently. Writing
  in the same step closes that window, and the resulting `BufWritePost`
  re-snapshots `ai-edits.lua`, so the rewritten lines are not painted as
  "the AI wrote this". For the same reason this must never be implemented by
  shelling out to `sed`: an external write storms the `🤖 AI · edited` toast
  (autoreload's dedup is per-file, 250 ms) and washes every open file.
  The command is `silent` so the per-file `(3 of 12):` echo stays out of the
  way; errors still raise and are caught.
- Seams: `M.pattern`, `M.replacement`, `M.search`, `M._parse_match` (greedy
  filename capture, so a path containing a colon still splits), `M._summary`,
  `M._items`, `M._ctx`, `M._reset`. Spec: `tests/core/replace_spec.lua`.

## Backdrop — `backdrop.lua` (required from `init.lua`)

- Dimming backdrop behind the NvSinner modals: `attach()` opens a full-screen
  non-focusable `backdrop`-black float at `winblend` 60, one zindex layer
  below the modal, torn down by a `WinClosed` autocmd on the modal window;
  invalid-window guard included. `NvMenuBackdrop` carries the carbon
  `backdrop` role.
- **Interaction guard** — while a modal is open the editor behind it is inert;
  the user closes the modal to continue. Two mechanisms, torn down with the
  backdrop: (1) the float sets `mouse = true` — with `focusable = false` alone
  the `mouse` config field defaults to the focusable value and clicks/scroll
  PASS THROUGH to the window beneath, so the backdrop must consume them
  explicitly; (2) a `WinEnter` focus trap bounces focus that escapes to a
  **non-floating** window back to the modal on the next tick (scheduled, so a
  plugin's transient window dance — toggleterm re-asserting the layout after
  an `ai_side` change — finishes first). Floats are exempt on purpose: the
  modals layer `vim.ui.select`/`input` pickers on top of themselves, and every
  modal action that must land elsewhere closes the modal FIRST (`help.run`,
  ia actions, `symbols.run`, `prompts.edit`), which deletes the trap before
  the jump.

## Touch / focus feedback — `ui-touch.lua` (required from `init.lua`)

Makes focus and the mouse feel tactile, layered on the carbon theme (roles
pulled from `carbon.lua`). The illuminate/cursorline plugin notes live in
`lua/plugins/ui/CLAUDE.md`.

- **Active-window border + glow** — the focused window/terminal gets a lifted
  `Normal` (`NvFocusNormal` on `lift #1c1c1c`) plus an accent separator and a
  subtle `CursorLine` (`base01`); everything else stays on `base00 #161616`
  with a near-invisible `WinSeparator` (`base01`). **Focused terminals** (AI
  column / horizontal terminal) additionally get a **full-width top bar** (a
  `winbar`, `WinBar:` `NvTermFocusBar` on `base11 #33b1ff` — carbon's
  terminal-mode accent, dark text on a solid chip) plus a matching brighter
  separator (`NvTermFocusSeparator`) — a 1px split line was too faint on the
  near-black bg, so the bar carries the focus cue. The bar is **always
  present** (dim `NvTermBarDim` `base01` when unfocused, bright when focused)
  so the terminal never reflows; it just brightens. This works in all three
  terminal layouts (horizontal-only, vertical-only, both). Toggled via
  `WinEnter`/`WinLeave` autocmds setting per-window `winhighlight` (and
  `winbar` for terminals). Special windows (neo-tree, telescope, dashboard,
  floats) are skipped by an `eligible()` guard so their own `winhighlight` is
  left intact.
- **Agent / terminal activity spinner** — the terminal top bar is no longer an
  empty strip: its `winbar` is a live expression
  `%{%v:lua.require'core.ai-activity'.winbar(<buf>)%}` built per-window by
  `term_bar(win)` in `ui-touch.lua` (the buffer number is baked in — see
  *Agent activity* for why), so the bar shows a braille spinner + `working…`
  while the terminal is producing output and `● idle` when it goes quiet. Busy
  is drawn in an accent **chip** (`NvAiBusy`, carbon pink `base12`) so it
  stays visible even when the terminal is unfocused; for that the unfocused
  bar `NvTermBarDim` carries a readable muted `fg` (`base03`) instead of
  `fg == bg` (which hid the label).
- **Mouse hover** — `mousemoveevent` is on; a debounced `<MouseMove>` handler
  shows the LSP doc (or the line's diagnostics as fallback) for the symbol
  under the *pointer* in a `relative="mouse"` float, no `<K>` needed. The float
  is non-focusable and torn down on cursor move / mode / layout change. The
  same handler also drives the neo-tree hover row wash synchronously, before
  the debounce (see *Tree hover* below).
- **`fillchars` is owned here**, not in `core/options.lua`: the box-drawing
  separators plus `eob = " "` (blanks the `~` column below the last line — it
  carries no information and is the loudest thing in an otherwise empty pane),
  `fold` and `diff`. Pinned by `tests/core/ui_touch_spec.lua`.
- Highlights live in an `apply_hl()` re-applied on `ColorScheme`. All values
  are roles from `carbon.lua` — never hardcode a hex here.
- **First-open caveat** — a toggleterm window fires `BufWinEnter` while its
  buffer is still a scratch (`buftype ""`), so `focus()` would style it as a
  code pane and skip the terminal winbar; the `TermOpen` trigger added to the
  focus autocmd re-applies focus once the buffer is a `terminal`, so the bar +
  spinner show on the very first open.

## Tree hover — `neotree-hover.lua` (required from `init.lua`)

- The row under the mouse pointer in a neo-tree window gets a full-line
  `NvTreeHover` wash (`base01` — the same canonical row-wash role as
  `NvMenuSel`/`CursorLine`, solid on purpose so it survives transparent mode;
  re-applied on `ColorScheme`) via a `line_hl_group` extmark in the
  `nvsinner_neotree_hover` namespace — the modals' hover feel, on the tree.
- **Driven from ui-touch's single global `<MouseMove>` map**, synchronously
  before the LSP-hover debounce: only one global map per mode can exist, and
  `<MouseMove>` resolves against the FOCUSED buffer's maps — a buffer-local
  map on the tree (the modal pattern) would only fire while the tree itself is
  focused, but the common case is hovering it from the code pane. ui-touch's
  `request_hover` already skips `buftype ~= ""` buffers, so the two features
  never both act on the tree; while a modal is focused its buffer-local map
  shadows the global one and the wash pauses (the backdrop covers the tree).
- Guards, in order: invalid/zero win, floats (`relative ~= ""`), buffer
  `filetype ~= "neo-tree"`, same cached win+line (a stationary pointer costs
  nothing), out-of-range line, blank padding rows. A second tree window
  (git_status/buffers source) hands the wash over — the old buffer's
  namespace is cleared first.
- Teardown beyond the clear-branch: `WinClosed`/`WinScrolled` on the cached
  window (neo-tree keeps its buffer, so a stale extmark would resurface on
  reopen; extmarks track buffer lines, not screen rows) and `FocusLost`
  (the pointer left the app, `<MouseMove>` stops firing).
- **Documented limitation**: the global map covers n+i only, so the wash
  freezes while focus sits in a terminal (t mode, e.g. the AI column). A
  t-mode map was deliberately NOT added — terminal mode forwards mouse events
  to the program's own mouse reporting, which the AI-column TUIs rely on.
  `getmousepos().line` clamps to the last buffer line below the tree's last
  row, so the last row stays washed there (matches click semantics).
- Seams: `M.update(mp)` (a `getmousepos()`-shaped table — mouse events can't
  be synthesized headless), `M._ns`, `M._reset`. Spec:
  `tests/core/neotree_hover_spec.lua`.

## File badge — `filebadge.lua` (required from `init.lua`)

The native per-window filename badge — the in-repo replacement for
incline.nvim (`lua/plugins/ui/incline.lua` is kept `enabled = false` as a
one-line revert). Shows which file each window holds and where the focus is:
a right-aligned `● <icon> <filename> ●` badge (focus dot `base09` · devicons
filetype icon as fg-only color · name `base04` bold when focused / `base03`
muted otherwise · modified dot `base10`) rendered **in the winbar**, so it
owns its own line and never floats over buffer text (incline's float
overlapped line 1 on winbar-less windows).

One renderer (`M.parts(buf, focused)` → `M.fragment()`), two delivery paths:

- **Code windows** — `breadcrumbs.lua` owns that winbar and appends `M.fragment()`
  (text + display width, focus decided at draw time via `g:actual_curwin`).
  `M.section()` / `M.SECTION_EXPR` remain only for the barbecue revert.
- **Markdown windows** (skipped by breadcrumbs) — this module owns the winbar:
  `FileType markdown` / `BufWinEnter` autocmds set it to `M.EXPR`
  (`%{%v:lua.require'core.filebadge'.winbar()%}`, re-evaluated per redraw;
  focus detected via `g:actual_curwin`). The line renders
  `󰈙 Open view │ ● 󰍔 file.md`: the "Open view" reading-view chip is a native
  `%@…%X` click region driving `_G.NvMdReader.click` — chip state/label/toggle
  live in `lua/core/markdown.lua`.

Highlights (`NvBadgeDot/File/FileNC/Mod/Chip/Sep`) are carbon roles applied in
`apply_hl()` and re-applied on `ColorScheme`; per-icon-color groups are
created on demand and their cache dropped on `ColorScheme` (a colorscheme
switch clears them). devicons is `pcall`-required inside the render (this
module loads before lazy.nvim). Spec: `tests/core/filebadge_spec.lua`.

## Breadcrumbs — `breadcrumbs.lua` (required from `init.lua`)

Owns the winbar of code windows. Markdown stays with `filebadge`, terminals with
`ui-touch`/`ai-activity`. Skips floats, nameless buffers, any non-empty
`buftype`, `netrw`, and every window in diff mode (a bar on one side only would
misalign the rows). It only removes its own `M.EXPR`, never a foreign winbar.

- `M.winbar()` runs on every redraw and **only reads caches**: no LSP request, no
  path resolution.
- Symbols: one debounced `documentSymbol` request per buffer, driven by
  `LspNotify`/`LspAttach`/`LspDetach`, so disk reloads in unfocused windows count
  too. `vue_ls` > `vtsls` > first client. A reply is dropped if a newer request
  exists; if the text changed meanwhile, it asks again.
- Truncation: directories first, then outer symbols, then the file crumb. The
  badge stays.
- Dropdown: `M.open(level, win)`. No backdrop; it closes when focus leaves. It is
  positioned editor-relative because a south anchor on a bordered float landed on
  top of the bar.
- `OptionSet` does not fire inside plenary specs, so the diff case runs in an
  `--embed` child. Spec: `tests/core/breadcrumbs_spec.lua`.

## Toasts — `toast.lua` (required from `init.lua`, right after settings)

Owns `vim.notify`; replaces nvim-notify and keeps its one-line look.

- **`noice` must not route `vim.notify`** (FA-14). noice's `:echo`/error routes
  still draw through `require("notify")`, so `noice.lua` serves this module under
  that name with `package.preload`, unless the nvim-notify tombstone is active.
- `opts.id` updates a toast in place; `opts.percent` draws the bar and keeps the
  toast until an update without it. Neovim's `Progress` event feeds the same path.
- **Time on screen** = `timeout` + `M.LINGER_MS`: nvim-notify's fade ran on top of
  `timeout`, so callers passing 250 always got about two seconds. No animation.
- With no UI attached nothing is drawn; the message goes to the builtin.
- Under textlock a toast waits and retries; the history already has the message.
- Spec: `tests/core/toast_spec.lua`, `tests/plugins/noice_toast_spec.lua`.

## Start screen — `dashboard.lua` (required from `init.lua`, after wallpaper)

Opens on an empty interactive `nvim` (not with files, stdin, `-c`/`+cmd` or
headless) and with `:NvSinnerDashboard`. Filetype `nvsinner-dashboard`: a module
that skips special buffers needs it in its denylist.

- **No timer, no process.** Redraws come from events (`User NvSinnerAgentState`,
  `core.version.on_change`, resizes, `DirChanged`), coalesced per loop turn, and an
  unchanged screen is not redrawn.
- *Resume* reads `sessions.info()` and `v:oldfiles`; *Agents* reads
  `agents.snapshot()`, so it always agrees with the cockpit.
- `SHRINK` is the order in which a short window loses rows. The buttons never go.
- **No random dev quote; it was removed on request.** The version line stays static
  while checking.
- Stands down when alpha-nvim is enabled again. Spec:
  `tests/core/dashboard_spec.lua`.

## Mode tint and yank flash — `mode-tint.lua`, `yank-flash.lua`

- `mode-tint` blends the mode's accent into `CursorLine`/`CursorLineNr`. The map is
  `carbon.mode_accents`, shared with lualine: change it there. Only ordinary
  buffers drive it. Required **after** `ui-touch`, which writes the same groups.
- `yank-flash` uses `vim.hl.hl_op` where it exists (0.13 deprecates
  `vim.hl.on_yank`) and adds put flashes only when `TextPutPost` exists.
- Settings `mode_tint` / `yank_flash` (default on). Specs:
  `tests/core/mode_tint_spec.lua`, `tests/core/yank_flash_spec.lua`.

## Agent activity — `ai-activity.lua` (required from `init.lua`)

- Detects whether the program in a terminal — an AI CLI (`claude`, `kiro`,
  `opencode`, …) or any command — is **working vs. idle**, and renders it as a
  spinner in the terminal `winbar` (the content side of `ui-touch.lua`'s bar).
  Generic on purpose: vertical AI columns AND the horizontal `<leader>t`
  terminals light up (a long build shows `working…`).
- **Signal: `nvim_buf_attach` `on_lines`, NOT changedtick polling.** A `TermOpen`
  autocmd attaches an output listener to each terminal buffer; every chunk of
  output (including an agent's own "thinking" spinner) marks that buffer busy and
  stamps `uv.now()`. Polling `b:changedtick` was tried and **rejected**: Neovim
  doesn't materialise a terminal buffer's lines (so doesn't bump the tick) unless
  something is attached or the buffer is rendered — verified empirically — so the
  tick can sit frozen while output streams. An attached listener is always
  notified. The `on_lines` callback runs in a **fast event context**: it touches
  only the plain Lua `state` table, `uv.now()`, and uv timer ops (all
  fast-context legal); no `vim.*` API calls there.
- A light `vim.uv` timer (`POLL_MS` 120ms) animates the spinner and flips a
  buffer back to idle after `IDLE_MS` (1.2s) of quiet, redrawing only while
  something is busy or a state just changed (no idle redraws). The timer is
  **busy-gated**: created at require (handle on `M._timer` so luv won't GC it)
  but NOT started — `on_lines` starts it with the first output chunk
  (`ensure_ticking`; proven fast-context safe by the real-PTY spec) and
  `tick()` stops it once nothing is busy, right after the idle-flip's final
  redraw, so an idle editor costs zero wakeups. `M._ticking` is the
  loop-running flag (and test seam); "awaiting" needs no ticks (`_on_osc`
  repaints on its own).
- **Redraw: `nvim__redraw{ winbar = true, flush = true }`, NOT `:redrawstatus`.**
  When focus is INSIDE a terminal (the usual case while watching an agent),
  `:redrawstatus` does NOT repaint the winbar, so the spinner looked frozen —
  verified in a real PTY render. `nvim__redraw` re-evaluates + flushes the winbar
  in terminal mode too (with a `pcall` fallback to `redrawstatus!`).
- **`M.winbar(buf)` takes its buffer as an ARGUMENT** — `ui-touch.lua` bakes the
  buffer number into each window's string (`…winbar(<buf>)`). It must NOT use
  `vim.g.statusline_winid`: that global is populated for 'statusline' evaluation
  but **not** for 'winbar' evaluation (verified), so relying on it made the bar
  render empty in real use. Busy is wrapped in `%#NvAiBusy#…%*` (a carbon-pink
  `base12` chip, `apply_hl` re-applied on `ColorScheme`) so it shows even on an
  unfocused/dim bar; idle is plain and inherits the focus-aware WinBar
  highlight. Tunables (`POLL_MS`, `IDLE_MS`, `SPINNER`, labels) live at the top
  of the file.
- **Per-terminal label** — `M.winbar(buf)` also prefixes a buffer var
  `b:nv_term_label` if present (e.g. `AI · 3 ⠹ working…`). `toggleterm.lua`
  sets it in `on_panel_open` from the term id: AI panels use the reserved ids
  100+ (`AI · <id-99>`), the `<leader>t` horizontals use 1–9 (`term <id>`);
  an AI column opened as a *plain terminal* (CLI picker) carries the
  `__nv_label` override and is titled `term` instead. Plain `:terminal`
  buffers have no label and just show the spinner.
- **Third state: "needs input" (opportunistic, via OSC)** — a `TermRequest`
  autocmd feeds `M._on_osc(buf, seq)` (test seam): OSC `133;B` (prompt-input
  start — it fires AFTER the prompt renders, so the prompt's own output can't
  clobber it via `on_lines`) sets `awaiting`; `133;C` (command start) clears
  it; OSC `9` / `777` terminal notifications also set it. The winbar renders a
  `◆ needs input` chip (`NvAiAwait`, `base10` — carbon's attention magenta —
  re-applied on `ColorScheme`); any fresh output clears `awaiting` in
  `on_lines` (output trumps a stale prompt mark; still a plain table write —
  fast-context legal). Probed on NVIM 0.12.3: `TermRequest`'s `ev.data` is a
  **table** `{ sequence = … }` (a string on 0.11 — the handler normalizes
  both) and the callback is NOT a fast event context. **Honest limits:** this
  only lights up for OSC emitters — shells with OSC-133 integration and CLIs
  that send notification sequences (unverified for `claude`); the 1.2s idle
  heuristic remains the primary signal. `_on_osc` repaints via the same
  `nvim__redraw` path (the idle-skipping timer wouldn't).
- **Subscriber failures never reach the spinner** — `emit()` is `pcall`-guarded
  and reports the first failure once via a scheduled WARN notify
  (`M._emit_warned`), so a broken `User NvSinnerAgentState` subscriber cannot
  kill `tick()`. (Neovim itself already catches errors thrown inside a Lua
  autocmd callback and echoes them; the guard covers the exec call failing.)
- **Cockpit API** — `M.status(buf)` → `"working" | "awaiting" | "idle" |
  nil` (nil for untracked buffers) is the public per-buffer state, consumed
  by the `<leader>ja` picker labels and `ai-ask`'s session picker (the
  lualine statusline badge that used to aggregate it was removed for
  performance — statusline components re-evaluate on every redraw). `<leader>ja` opens a
  `vim.ui.select` picker (telescope-ui-select skins it) that jumps to a
  session's window (or reopens a hidden one via the toggleterm opener); like
  `<leader>j2…`, it costs a bare `<leader>j` one `timeoutlen` (300 ms, tunable
  in `:NvSinnerMenu` → "Key timeout").

## Auto-reload — `autoreload.lua`

- When the AI CLI edits a file from the terminal column, the on-disk version is
  reloaded into the buffer automatically (no W11/W12 prompt). Done via
  `autoread` + a `FileChangedShell` handler that sets `v:fcs_choice = "reload"`,
  plus `checktime` on focus/window-enter events and a 1s `vim.uv` timer. The
  timer handle is anchored on the module table (`M._timer`) — an unreferenced
  active luv timer can be GC-reaped and silently stop the poll (same guard as
  `ai-activity.lua`). **The poll is deliberately free-running from require**
  (`M._timer`): gating it on live terminals was tried on 2026-10-30 and
  rejected, because an agent running in an external pane (herdr/tmux) with no
  terminal inside Neovim would stop live-reloading in the pane the user is
  watching.
- Trade-off: **disk wins** — unsaved in-Vim edits to a buffer the AI changes are
  discarded. Intended for the viewer-style workflow (edit in the AI pane).
- **Edit toast** — a small `vim.notify` (`🤖 AI · edited <file>`) names the file
  an external process just wrote. Hooked on **both** `FileChangedShell` (the
  conflict case) **and** `FileChangedShellPost`: with `autoread` on and the
  buffer unmodified — the common case — Neovim reloads silently and fires
  *only* `FileChangedShellPost`, NOT `FileChangedShell` (verified empirically),
  so the Post event is required to catch the usual AI edit. A 250ms per-file
  dedup keeps the two events from double-toasting one write. Only loaded
  buffers fire either, so you're notified for files you actually have open.
- **Focus a terminal → start typing.** A `WinEnter`/`BufEnter` autocmd (augroup
  `term_focus_startinsert`) drops you into terminal-INSERT when you focus a
  terminal window — by mouse OR by `<C-h/j/k/l>` — so a click on any AI column or
  `<leader>t` terminal is immediately typable. **This module is the single
  authority on terminal focus mode**; `lua/plugins/terminal/toggleterm.lua` sets
  `persist_mode = false` precisely to stand down (see that file's contract for
  the fight it was losing).
- **`M.should_insert(buf)` is the seam, and the gate.** Only terminals whose job
  is still ALIVE qualify: an AI column runs `close_on_exit = false`, so a column
  whose CLI exited stays open as a readable log where normal mode is what you
  want. **`b:terminal_job_id` SURVIVES the job's death** (verified), so its
  presence proves nothing — `jobwait({id}, 0)[1] == -1` is the liveness probe.
  It is a seam because headless Neovim cannot enter terminal mode synchronously
  (`tests/core/ai_sessions_spec.lua`), so the predicate is the only assertable
  half; the mode itself is pinned by a real-PTY A/B.
- **The insert is scheduled and re-checked**, not fired inline: `startinsert`
  from an autocmd only takes effect once the autocmd finishes, and toggleterm
  shuffles windows on exactly this path (`restore_layout()` runs `wincmd J/H/L`
  over every open panel; the `ai_side` handler then restores the previously
  current window). Re-asserting that the same terminal window is still current
  turns that race into a no-op instead of stray insert mode in a code buffer.
- **Known duplication**: four other sites carry the same `win valid →
  nvim_set_current_win + startinsert!` idiom (`ai-sessions.send_to`,
  `ai-sessions`' `<leader>ja`, `agents.focus`, toggleterm's
  `focus_and_prime_ai_panel`). They are explicit user-intent focus calls, not
  reactive ones, and were left alone deliberately — `persist_mode = false` is
  what unbroke all of them at once.

## AI edit highlights — `ai-edits.lua` (required from `init.lua`)

- The lines an external write changed get a **full-width background wash in
  the user's accent** (`NvAiEdit`: `base09` — follows the :NvSinnerMenu accent
  pack — blended into `base00` at low alpha, computed per-channel since
  highlights have no opacity; a CursorLine-subtle wash that carries the accent
  hue, so code text keeps contrast and the marks never read as git state;
  retinted live on ColorScheme). A per-buffer snapshot of the last
  *user-blessed* content (first read, last save, last clear) is `vim.diff`-ed
  against the reloaded buffer on `FileChangedShellPost`; deliberately NOT
  re-snapshotted on every `BufReadPost`, or the reload would overwrite the
  pre-reload content before the diff runs. Marks survive while focus stays in
  the AI column and clear the moment the user **takes over the file** — cursor
  move, edit, or insert in that buffer (autocmds armed one scheduled tick late
  so the reload's own cursor restore can't wipe them). Deletion-only hunks are
  skipped (no surviving line to wash); buffers over `M.MAX_LINES` (20000) and
  special buftypes are skipped. `M.flash(buf, srow0, erow0)` washes an **explicit**
  0-based, end-exclusive row range with the same accent + arms the same take-over
  clear, but **without** a snapshot-diff — reused by `ai-complete.lua` to flag
  code the user just **accepted** from inline completion (an in-buffer insert has
  no external write to diff, and the caller already knows the rows). It
  re-snapshots after washing so a later disk edit won't diff against the
  pre-accept content and re-flag those lines.
  `M.mark`/`M.clear`/`M.flash`/`M._reset`/`M._ns` are the test seams.

## Updater — `update.lua` (required from `init.lua`)

- Defines the `:NvSinnerUpdate` command (à la `:NvChadUpdate` / `:AstroUpdate`):
  `git -C <config> pull --ff-only` (async via `vim.system`) →
  `require("lazy").restore()` → `:checkhealth`, then a toast reminding you to
  **restart** (the pull rewrites the Lua files on disk but the running Neovim
  keeps the old modules loaded).
- **`restore`, not `sync`** — updates check every plugin out to the commit pinned
  in the committed `lazy-lock.json`, so installs/updates reproduce the tested
  plugin set instead of floating to latest (`:Lazy sync` is the opt-in "float"
  path). `install.sh` uses `Lazy! restore` for the same reason.
- **No-op-with-warning when the config dir isn't a git clone** (`is_git_repo`
  checks for a `.git` dir OR file): the dev machine's `~/.config/nvsinner` is a
  symlink to this repo and a manual copy has no remote — neither can `git pull`.
  `M.update({ dir = … })` takes an optional dir override purely as a test seam.
- **Dirty-tree guard** — before pulling it runs `git status --porcelain
  --untracked-files=no` and aborts with a WARN (commit/stash, then re-run) if
  tracked files are modified; untracked files are ignored (only a path
  collision matters, and git reports that itself). **`lazy-lock.json` is the
  one exception**: lazy rewrites it from the installed state, so real installs
  carry drift in it, and aborting on that locked users out of updating. When it
  is the ONLY modified file it is discarded and the pull proceeds. Details:
  - The discard is `git checkout HEAD -- lazy-lock.json` (index AND worktree;
    plain `checkout -- file` copies the index and would keep a staged drift).
  - Before discarding, the drifted file is copied to
    `stdpath("state")/nvsinner-lazy-lock.drift.json` (outside the repo,
    overwritten each time; seam `M._backup_path`) and the INFO toast names that
    path. If the copy fails nothing is discarded. This matters because an
    uncommitted `:NvSinnerSync` result lives only in that file: `:NvSinnerUpdate`
    discards it, and the copy is the way back.
  - A discard ALWAYS runs the restore, even when HEAD did not move: the
    installed plugins were built for the drifted lockfile, not the one on disk.
  - Porcelain paths are repo-root relative. When the config dir is a subdirectory
    of a bigger repo, the lockfile appears as `<prefix>lazy-lock.json`; the
    prefix (`git rev-parse --show-prefix`) is only fetched when a same-named path
    shows up, so ordinary dirty trees cost no extra call.
  - With any other modified file the guard aborts as before and the lockfile is
    left untouched.
- **"Updated" vs "no-op" is a `git rev-parse HEAD` compare** taken before and
  after the pull — never git's English "Already up to date" text, which is
  localised. Unreadable HEADs fall through to the update path (restore is
  idempotent). Seams: `M._system` (job runner) and `M._restore`, swapped by
  table field in `tests/core/update_spec.lua`, so no spec touches git remotes
  or lazy.

## Plugin/Mason sync — `sync.lua` (required from `init.lua`)

- Defines **`:NvSinnerSync`** — the explicit **opt-in "float" path** that the
  non-negotiable `restore`-doctrine reserves for developers:
  `require("lazy").sync()` (install missing + update to latest + clean removed
  — **rewrites `lazy-lock.json`**, so retest and commit it) followed by a
  **Mason package update** phase. It never replaces `:NvSinnerUpdate`, which
  stays pinned to the lockfile; install/update paths are untouched.
- **Chaining via `User LazySync`, not a runner** — lazy's `sync()` returns
  nothing (unlike `restore()`, which returns a waitable runner — verified in
  `lazy/manage/init.lua`); it fires the `User LazySync` autocmd when the whole
  clean+install+update pipeline settles, so the Mason phase hooks that event
  with a one-shot autocmd.
- **Failure is visible** — `lazy.sync()` is `pcall`ed: a throw notifies ERROR,
  deletes the orphaned `LazySync` autocmd and skips Mason (previously the
  Mason phase vanished without a word). A one-shot `vim.defer_fn` watchdog
  (window = `M.TIMEOUT_MS`; skipped or silenced once `LazySync` has fired,
  including synchronously inside `lazy.sync()` — not a poller) WARNs if
  completion never arrives; it only warns, the hook stays armed.
- **Mason phase** (mason 2.x API, verified against the installed plugin):
  loads `mason.nvim` via `require("lazy").load` (it's `cmd = "Mason"` lazy),
  `registry.refresh(cb)` (async; a failed refresh just falls back to cached
  specs), then `M.outdated()` compares `pkg:get_installed_version()` vs
  `pkg:get_latest_version()` per installed package (both pcall-guarded —
  `get_latest_version` throws on a malformed purl; a nil installed version /
  missing receipt is skipped) and `pkg:install(nil, cb)` updates the stale
  ones, with one summary toast (or an ERROR listing failures). When
  mason/lazy aren't on the rtp (tests, bare boot) it warns and skips instead
  of erroring. `M.outdated(pkgs)` is the pure test seam.
- **Branch-jump guard** — a spec without a `branch` pin follows the *upstream
  default* branch, and sync re-resolves it, so an upstream default-branch flip
  silently swaps the plugin for whatever lives there. Incident 2026-07-03:
  nvim-treesitter flipped master → `main` (a full rewrite — no
  `nvim-treesitter.configs`, parser rebuilds failed to link on arm64, error
  flood); rolled back via `git restore lazy-lock.json` + `Lazy! restore`, and
  the spec now pins `branch = "master"`. Sync snapshots the lockfile's
  per-plugin `branch` before running and diffs it after (`M.branch_jumps`,
  the second pure test seam), WARN-ing about every jump with the rollback
  recipe. Full post-mortem: FA-24 in `nvsinner-failure-archaeology`.

## Version check — `version.lua` (required from `init.lua`)

- The version surface: `M.current()` reads `require("nvsinner").version` (the
  single source of truth, bumped per release), `M.display()` renders it as
  `v1.0.0` (the `v` is only prefixed when `vim.version.parse` accepts the
  string — an old "beta" never reads as "vbeta"), and `M.check()` runs the
  **once-per-session** async remote check. State machine:
  `idle → checking → latest | outdated | error`, read via `M.status()` /
  `M.latest()`; consumers subscribe with `M.on_change(fn)` (a plain list, no
  unsubscribe — both consumers live for the session and guard their own UI
  validity).
- **The remote source is raw `main`, not tags/releases**: `M._fetch` curls
  `raw.githubusercontent.com/anderssonq/nvsinner/main/lua/nvsinner/init.lua`
  (the repo publishes no remote tags/releases) and `M._parse_remote`
  pattern-matches the `version = "…"` line — that one-line shape is
  load-bearing, documented in `lua/nvsinner/init.lua` itself. Because
  `:NvSinnerUpdate` is `git pull` of main, "remote main carries a newer
  semver" is exactly "updating would deliver a newer version". curl rides
  `vim.system` (`--connect-timeout 3`, `--max-time 10`), the callback is
  `vim.schedule_wrap`ped, and the HTTP status is split off a `-w` tail (the
  `ai-complete._request` shape).
- **Compare policy** (`M._compare`, pure, `vim.version.parse/cmp` with
  `strict = false`, pcall-guarded): remote > local → `outdated`; unparseable
  REMOTE → `latest` (until a semver lands on main the remote says "beta" — it
  can never be declared newer and must not warn on every launch in the
  interim); unparseable LOCAL vs a semver remote → `outdated` (an old "beta"
  install pulling main WOULD get a newer version).
- **Triggers**: the dashboard footer's first draw
  (`lua/plugins/ui/dashboard.lua`) and `help.open()` — whichever comes first;
  the once-guard makes later triggers free. `check()` sets `checking`
  **synchronously** so the draw that triggered it already renders the spinner
  state, and **emits are always `vim.schedule`d**: the footer function calls
  `check()` from inside the dashboard's draw, so a synchronous emit → redraw
  would recurse into a draw mid-draw.
- **Headless never checks** (`M._headless`, the `health.lua` bail pattern) —
  the installer's headless boot and the test suite stay off the network.
  Failures (no curl, curl error, non-200, unparseable body) degrade to status
  `error` — consumers fall back to an empty footer / no title suffix — plus
  ONE warning written to `:messages` history (`nvim_echo`), deliberately NOT
  a `vim.notify` toast: an offline launch must not nag.
- Seams: `M._fetch` (the only network toucher, swapped in specs),
  `M._parse_remote`, `M._compare`, `M._headless`, `M._warn`, `M._emit`, and
  `M._reset()` (keeps `_subs` — subscriber registration is load-time wiring,
  not session state). Spec: `tests/core/version_spec.lua`.

## Health check — `health.lua` (required from `init.lua`)

- Surfaces missing or incompatible external tools (ripgrep, Node 20+, stylua,
  prettier, eslint_d, a Nerd Font) so features fail *loudly* instead of silently
  no-op-ing. **One tool table (`M.tools`), two entry points:**
  - **`:checkhealth nvsinner`** — `lua/nvsinner/health.lua` is a thin provider
    (`{ check = … }`) that Neovim discovers by module path
    (`lua/<name>/health.lua` → checkhealth name `<name>`); it delegates to
    `core.health.report()`, which walks `check_tools({ with_version = true })`
    and emits `vim.health.ok/warn/error` with an install hint per missing or
    incompatible tool. Node has a version floor of 20 because it runs the
    JS/TS/Vue servers; its row also prints `vim.fn.exepath("node")`, making a
    stale GUI/terminal PATH visible. It shows in the full `:checkhealth` (and
    the one `:NvSinnerUpdate` runs) under "nvsinner" too.
  - **First-run toast** — `M.setup()` (called at require time) registers a
    `User VeryLazy` autocmd that, after an 800ms defer (so startup
    noise settles), runs `M.first_run_notify()`: if any tool is missing or incompatible
    it fires a one-time `vim.notify` pointing at `:checkhealth nvsinner`. A marker file
    under `stdpath("state")` makes it **greet once** (written even when
    nothing's missing, so it never nags). `M.first_run_notify({ marker = … })`
    takes a marker override as a test seam (mirrors `update.lua`'s
    `{ dir = … }`).
- **Headless never consumes the first run** — `setup()` bails when
  `#vim.api.nvim_list_uis() == 0`, so the installer's headless `Lazy! restore`
  and the test harness don't write the marker or toast; the user's first
  *interactive* launch gets the greeting.
- **Version probing is selective** — the full report calls every present tool's
  `--version`; the first-run path stays presence-only except for tools carrying
  `minimum_major` (currently Node), whose tiny synchronous version probe is
  required to catch "installed but too old". `M._run_version` is the test seam.
- **Nerd Font is info-only** — it's a terminal/GUI font setting that can't be
  probed from inside Neovim, so it's reported as `vim.health.info` and left OUT
  of the issue count that drives the toast. Tool presence checks use
  `vim.fn.executable`; version subprocesses follow the selective rule above.

## Image viewer — `image-open.lua` (required from `init.lua`)

- Opening an image file shows it instead of dumping binary bytes. By default
  (setting `image_preview = "inline"`, `:NvSinnerMenu` → *Image preview*) the
  picture is painted **inside the buffer** as `▄` half-block extmarks, reusing
  `wallpaper.lua`'s pipeline (`parse_bmp` → `pixels` → `paint_grid`; see the
  `nvsinner-image-rendering` skill). `"quicklook"` restores the old behaviour:
  a text placeholder plus **macOS Quick Look** (`qlmanage -p`).
- **Decode path, no new dependency**: macOS `sips -s format bmp [-Z M.MAXPX]
  <in> --out <cache>.part` (async `vim.system`, renamed on success) into
  `stdpath("cache")/nvsinner/img/<sha256(path, mtime, size)>.bmp`
  (`M.cache_path`). Probed output: 32-bit `BI_BITFIELDS`, **top-down**
  (negative height), BGRA; `wallpaper.parse_bmp` also reads 24-bit and
  bottom-up. `-Z` is skipped when the image is already within `M.MAXPX`, so
  small pixel art isn't upscaled. A cache hit skips the process; alpha is
  dropped (a transparent PNG shows whatever RGB sips left under it).
- **Fit and paint**: `wallpaper.contain` (no crop, centred) inside the window's
  text area *below the 3-line header* (filename, `dims · size · EXT` + key hints,
  blank), strength **1.0** (no fade), the **black-is-transparent key OFF**
  (`opts.key = false` — a photo has real blacks), own namespace
  (`nvsinner_image_preview`), `M.STEP` 12. Window size comes from `getwininfo`
  (`height`, `width - textoff`), not `nvim_win_get_*`, which count the winbar row
  and the sign/number columns. `paint_grid` returns its distinct-group count; a
  paint over `M.MAX_GROUPS` (3000) repaints with a doubled step (≤ 48), bounding
  the `NvWallpaper_*` groups a noisy photo creates (the groups from the
  discarded pass linger until the next `ColorScheme`).
- **Lifecycle**: a debounced (`M.DEBOUNCE_MS`) repaint on `WinResized` /
  `VimResized` / `WinScrolled`, an immediate one on `BufWinEnter`, a repaint on
  `ColorScheme` (scheduled, so it runs after wallpaper's own synchronous cache
  reset; `:hi clear` wiped the groups), state dropped on `BufWipeout`. State is per buffer (`M._state`).
- **SVG is not an image here**: it is XML text, so it is left out of `M.exts`
  and opens as its source code, editable like any file.
- **Fallbacks → the text placeholder + Quick Look**: heic / heif
  (`M.NO_INLINE`), no `sips`, `image_preview = "quicklook"`, a `sips` failure or
  an unreadable BMP (the async callback swaps the header for the placeholder).
  Quick Look does **not** auto-pop when the inline paint is in charge.
- **`BufReadCmd` takes over the read** for the image extensions (`png`, `jpg`,
  `webp`, …, both cases; never `svg`) and sets `buftype = "nofile"` so `:w` can never
  overwrite the image with the placeholder text. Setting `filetype` last fires
  the `nvsinner_image` `FileType` autocmd, which binds `<cr>` (Quick Look) and
  `gO` (Preview.app).
- **Auto Quick Look is interactive-only** — it bails when `#nvim_list_uis() == 0`
  (headless/tests) and skips **floating** windows (`win_config.relative ~= ""`),
  so telescope's preview doesn't spawn a Quick Look storm; a `b:` flag makes it
  pop once per buffer.
- Seams: `M.cache_path`, `M.mode`, `M.inline_possible`, `M.decode`, `M.paint`,
  `M._state`. Spec: `tests/core/image_open_spec.lua` (the real-`sips` cases skip
  themselves when `sips` isn't executable).

## Inline git blame — `git-blame.lua` (required from `init.lua`)

- Replaces git-blame.nvim (its spec is kept disabled as a one-line revert).
  The cursor line gets an eol virtual-text annotation
  ` <summary> • <date> • <author> • <sha7>` in `NvGitBlame` (carbon `base03`
  italic — the comment tone).
- **Debounce discipline**: movement clears the annotation immediately (a
  stale blame under a new cursor line reads as wrong data) and re-arms a
  `vim.uv` timer (`M.DELAY` 350ms, handle anchored on `M._timer`). The timer
  fires one async `git blame -L <line>,<line> --porcelain` via `vim.system`;
  a **generation counter** drops any in-flight result whose request predates
  the latest movement.
- **The buffer contents are blamed**, not the file on disk (`--contents -`
  with the buffer lines on stdin), so unsaved edits above the cursor don't
  shift annotations onto the wrong commit. All-zero shas (uncommitted lines)
  render nothing — no fake annotation.
- Untracked/non-repo buffers are cached as **dead** after the first failed
  blame (cleared on `BufWritePost`) so a scratch note doesn't spawn a git
  process per cursor move. While typing (`CursorMovedI`/`InsertEnter`) it
  only clears — re-blaming per keystroke is churn.
- **A second chunk names the branch the commit was merged from** — ` <branch>
  #<pr>` in `NvGitBlameRef` (carbon `base09` italic, so it follows the accent
  pack and reads as a reference, not more comment prose). It is a SEPARATE
  `virt_text` chunk on purpose: chunk 1 is the annotation contract the spec
  pins, so the ref can never disturb it.
- **How the branch is resolved, and why the second git call is not optional.**
  `git log --merges --ancestry-path --reverse <sha>..HEAD` yields the merges
  descending from the blamed commit; the first one introduced it. That alone
  is NOT enough: a commit made straight on the mainline is also an ancestor of
  every later merge, so it would borrow an unrelated branch's name. The
  candidate is therefore kept only when `git merge-base --is-ancestor <sha>
  <merge>^1` **fails** — i.e. the commit genuinely arrived through the merged
  side. `tests/core/git_blame_spec.lua` pins both halves with a real two-branch
  repo. `M._parse_ref` reads the subject shapes that actually occur (GitHub's
  `Merge pull request #N from <owner>/<branch>`, cutting the owner at the FIRST
  slash because branch names carry slashes; git's own `Merge branch '<x>'`;
  the remote-tracking form) — never `git name-rev`, which only answers while
  the merged branch still exists, and merged branches get deleted.
- **"No merge found" has TWO causes, and conflating them was the first
  version's bug.** The commit may have LANDED without leaving a merge (squash-
  or rebase-merge, or a direct push), or it may simply **not be merged yet** —
  the everyday case of reading a line you just wrote on a feature branch, which
  reported no branch at all. One `git branch --all --contains <sha>
  --format=%(HEAD)%09%(refname)` separates them in a single call: it names every
  branch holding the commit AND marks the current one with `*`. If a branch in
  `M.TRUNKS` (`main`/`master`/`trunk` — extend it for a repo whose mainline is
  called something else) holds it, it landed, and the `summary` the blame
  already parsed is the fallback (forges append `(#123)`, so the PR number costs
  no extra process). Otherwise it is in flight, and the branch is named with
  `M.REF_ICON_LOCAL` (a pull-request glyph) instead of the branch glyph, so
  "still on this branch" never reads as "merged from". Full refnames are
  requested rather than `refname:short` so `refs/remotes/origin/main` reduces to
  `main` exactly while a local branch really called `feature/main` does not.
  The trunk check is also what stops a single-branch repo from labelling every
  line.
- **Cost**: measured 13 ms on this repo and 22 ms on a 1900-commit one, and
  **memoised per `dir + sha`** (`M.REF_CACHE_MAX` entries, negatives cached
  too) — a sha is immutable, so it resolves once per distinct commit, not per
  cursor settle. A shallow clone or a repo without merges must not re-spawn
  two processes on every line. **The in-flight verdict is the one volatile
  answer** — it becomes a merge the moment the branch lands, and the branch
  itself changes on checkout — so it alone expires (`M.REF_TTL_MS`, 15 s) while
  a resolved merge is kept for the session. Paint is two-phase: the annotation lands at
  `M.DELAY` as before and is repainted when the ref answers, through a **fixed
  extmark id** so the second paint replaces rather than stacks, and behind the
  same generation counter so it can never land on a moved cursor.
  `M.SHOW_REF = false` turns the whole thing off.
- `:NvSinnerBlameToggle` flips the whole feature. Seams: `M._ns`,
  `M.refresh(buf)` (immediate, no debounce — cursor autocmds don't fire
  headless), `M._format(porcelain)`, `M._parse_ref(subject)`,
  `M._parse_branches(stdout)`, `M._on_trunk(names)`, `M._ref_text(ref)`,
  `M._ref_for(dir, sha, summary, cb)`, `M._reset()`.

## Symbol occurrences — `illuminate.lua` (required from `init.lua`)

- Replaces vim-illuminate (spec kept disabled). Two providers: LSP buffers
  use the builtin `vim.lsp.buf.document_highlight()` (rendered through
  `LspReferenceText/Read/Write`, styled here with the panel-gray underlines —
  `base01`, writes `base02`); buffers without a capable client get a
  **visible-range word-boundary scan** (extmarks in `nvsinner_illuminate`),
  gated to buffers with a treesitter parser so prose doesn't light up.
- Parity constants from the old spec: `M.DELAY` 120ms, `M.MAX_LINES` 4000,
  `M.DENYLIST` (neo-tree, alpha, dashboard, TelescopePrompt, toggleterm,
  lazy, mason, help). Same clear-then-debounce shape as `git-blame.lua`
  (`M._timer` anchored). Seams: `M._ns`, `M.refresh(buf)`, `M.clear(buf)`,
  `M._reset()`.

## Sessions — `sessions.lua` (required from `init.lua`)

- Replaces persistence.nvim (spec kept disabled). A thin `:mksession`
  wrapper: one session per cwd (percent-encoded path) under
  `stdpath("state")/sessions/` — NVIM_APPNAME-scoped, so nvsinner sessions
  never collide with another config's. `vim.o.sessionoptions` keeps the old
  `options` list verbatim (`buffers,curdir,tabpages,winsize`).
- **Autosave gate**: `VimLeavePre` saves only after a real file
  (`buftype == ""`) was opened this run (quitting straight from the dashboard
  must not overwrite a real session with an empty one), and not after
  `stop()`. `stop()` pauses ONLY the autosave — explicit `save()`/`load()`
  still work.
- Surface: `<leader>Sc` restore cwd session, `<leader>Sl` restore the newest
  session anywhere (mtime scan via `M.last()`), `<leader>SQ` quit no-save —
  plus `:NvSinnerSessionLoad/Last/Stop` so `:NvSinnerHelp` lists them. Seams:
  `M._reset({dir=…})`, `M._started()`.

## Indent guide — `indent.lua` (required from `init.lua`)

- Replaces indentmini.nvim (spec kept disabled), which ran `only_current =
  true`: ONE vertical guide on the indent level enclosing the cursor line, in
  `IndentLineCurrent` (carbon `base02` — same role the old spec set).
- **Compute/paint split**: cursor autocmds (`CursorMoved(I)`, `TextChanged(I)`,
  `BufEnter`, `WinScrolled`) recompute the scope into per-buffer state —
  normal context, so `vim.fn.indent` is safe — and a **decoration provider**
  paints it with *ephemeral* overlay extmarks (`virt_text_win_col`) at redraw
  time: nothing to clear, nothing stale. `on_win` gates to the window the
  scope was computed against (the "current" scope is a cursor concept). The
  autocmd carries a **same-position early-exit** (per-buffer cache of
  win/line/viewport/changedtick): column-only moves and duplicate events skip
  the recompute; `M.refresh` itself stays unconditional for the specs.
- Scope = contiguous lines indented past `indent(cursor) - shiftwidth`
  (blank lines ride along, blank edges are trimmed; a blank cursor line takes
  the deeper of its neighbors). The scan is **clamped to the visible range**,
  so huge files cost the same as small ones. Columns are display cells
  (`vim.fn.indent` expands tabs), so tab-indented files line up.
- Guards: `buftype == ""` only, `M.DENYLIST` filetypes (illuminate's list +
  markdown — prose has no indent scopes). Seams: `M._ns`, `M.refresh(buf,
  win)`, `M._scope(buf)`, `M._reset()`.

## Per-buffer debounce — `debounce.lua` (NOT required from `init.lua`)

- `require("core.debounce").per_buffer({ fn, delay, name })` returns
  `{ timers, trigger(buf), cancel(buf) }`: the timer map, the stop+start re-arm
  and the `BufWipeout` cleanup that `colorizer.lua`, `todo.lua` and
  `markdown.lua` each carried a copy of. `delay` may be a function, read on
  every trigger, so a consumer's `M.DEBOUNCE_MS` stays tunable; `name` suffixes
  the cleanup augroup and must be unique per consumer. `timers` is also the luv
  GC anchor, and each consumer exposes it as `M._debounce` (a test seam).
- The three `eligible()` guards stay local on purpose: colorizer's and todo's
  are identical one-liners, but markdown's also requires `filetype ==
  "markdown"`, so a shared helper would need a parameter for a single line.
- `image-open.lua` and `minimap.lua` debounce with ONE module-wide timer, not
  one per buffer, so they do not use this.
- Spec: `tests/core/debounce_spec.lua`.

## Hex color chips — `colorizer.lua` (required from `init.lua`)

- Replaces nvim-colorizer.lua (spec kept disabled): `#rgb` / `#rrggbb` /
  `#rrggbbaa` literals in the **visible range** get a bg chip in their own
  color. Hex codes were the only used surface — the plugin's
  css-function/tailwind/name machinery was dead weight.
- Chip bgs are by definition the buffer's literal colors (user data, not
  config choices — the no-hardcoded-hex rule is about the latter); the chip
  **fg is a carbon role**: `base00` on light chips, `base06` on dark ones,
  split at luminance 140. Groups (`NvColorRRGGBB`) are created on demand and
  the cache drops on `ColorScheme` (a colorscheme apply starts from
  `hi clear`).
- Boundary rules: only exact 3/6/8-digit runs, rejected when glued to a word
  char or another `#` (`abc#fff`, `##fff`); the alpha byte is dropped.
  Rescans: `BufWinEnter` / `InsertLeave` paint immediately; `TextChanged(I)` /
  `WinScrolled` coalesce through a per-buffer `M.DEBOUNCE_MS` (50 ms) one-shot
  timer (`core/debounce.lua`'s per-buffer debouncer; `M._debounce` aliases its
  timer map) so typing/scroll bursts land as one rescan; `buftype == ""` only. Seams: `M._ns`,
  `M.refresh(buf, win)` (immediate — the debounce lives in the autocmds).

## TODO keyword chips — `todo.lua` (required from `init.lua`)

- Replaces todo-comments.nvim (spec kept disabled; drops a plenary consumer):
  `TODO:` / `FIXME(author):` / `HACK:` … get a solid accent chip (dark
  `base00` text, bold) scanned over the **visible range**. The colon is
  required (plugin-default parity) so prose mentions never light up; an
  optional `(author)` tag joins the chip.
- **Sign-column glyph too** — the same extmark carries `sign_text` +
  `sign_hl_group`, so each keyword also shows its Nerd Font icon left of the
  line number (todo-comments' default glyphs; `M.ICONS` is the public
  keyword→glyph map, mirroring `M.KEYWORDS`). The sign groups are
  `<chip group> .. "Sign"` (`M.sign_group`), defined **fg-only** in the
  family's role — a solid chip in the gutter reads as a block. `HACK` and
  `WARN` share `NvTodoWarn` but not the glyph, which is why the warn family
  is two `FAMILIES` rows with the same group/role (defining a group twice in
  `apply_hl` is harmless).
- **No `priority` on the extmark, and `signcolumn` stays untouched.**
  `priority` is shared by the inline highlight and the sign, so setting it
  would also drop the chip below treesitter; the extmark default (4096)
  already outranks gitsigns' `sign_priority` 6, so on a line that is both a
  TODO and a git hunk the TODO icon takes the single `auto` gutter cell —
  todo-comments' own default behavior. Showing both would mean
  `signcolumn = "auto:2"` in `core/options.lua`, at the cost of a gutter that
  widens by a cell; deliberately not done.
- Families → carbon roles, semantic: TODO `base13` (carbon's Todo green),
  FIX/FIXME/BUG/FIXIT/ISSUE `base10` (attention magenta), HACK/WARN/
  WARNING/XXX `base14` (the DiagnosticWarn purple), PERF/OPTIM/… `base15`,
  NOTE/INFO `base08`, TEST/TESTING/PASSED/FAILED `base07`. Groups `NvTodo*`,
  re-applied on `ColorScheme`; `M.KEYWORDS` is the public keyword→group map.
- `:TodoTelescope` is intentionally NOT replicated — telescope live-grep
  covers it until NvSinnerFind exists (roadmap). Same event set, debounce
  (`M.DEBOUNCE_MS` 50 ms on the edit/scroll events), and guards as
  `colorizer.lua`. Seams: `M._ns`, `M.refresh(buf, win)`.

## Window picker — `window-picker.lua` (required from `init.lua`)

- Replaces nvim-window-picker (spec kept disabled). Sole consumer is
  neo-tree's `open_with_window_picker` (`w`), which does
  `pcall(require, "window-picker")` → `picker.pick_window({})` — so this
  module registers itself in **`package.preload["window-picker"]`** and
  neo-tree works unchanged. The preload shim first checks the rtp for the
  real plugin (`nvim_get_runtime_file`) and defers to it when found, so
  flipping the stub back to `enabled = true` stays a one-line revert.
- `pick_window`: candidates are the tab's non-floating windows minus
  `M.BT_IGNORE` (terminal/prompt/quickfix) and `M.FT_IGNORE` (neo-tree,
  notify, noice); a single candidate is returned without prompting; otherwise
  each gets a small centered non-focusable float chip (`NvWinPick`, `base00`
  on `base09`) with a letter from `M.CHARS`, and `getcharstr()` picks
  (case-insensitive; anything unmapped/interrupt → nil). Overlays are always
  torn down. Seams: `M._candidates()`, `M._getchar` (stub point).
- **`M.editable_win(tabpage)`** generalises the same predicate (`M._editable`,
  shared with `_candidates`) to ANY tabpage: the tab's current window when it
  is an ordinary editor pane, else the first one that is, else nil. It exists
  because moving a file into another tabpage lands it in whatever window that
  tab last focused — as often neo-tree or an AI terminal column as a code
  pane. Consumer: `lua/plugins/git/diffview.lua`'s `<leader>gi`/`<leader>go`
  exit, which points the target tab at a real pane before diffview's
  `goto_file_edit` runs.

## Mouse geometry — `mouse.lua` (NOT required from `init.lua`)

- A pure library — no autocmds, no commands, nothing to set up — so it is
  deliberately absent from `init.lua`; consumers `require` it inside their
  click handlers. Sole export: **`M.clicked_line(winid, mp)`**, the missed-row
  guard shared by the two explorers that open a row on click — neo-tree
  (`lua/plugins/navigation/neo-tree.lua`) and diffview's file panels
  (`lua/plugins/git/diffview.lua`).
- **Why it exists**: `getmousepos().line` **clamps to the last buffer line**,
  so a click on the empty space below the last row reports that row — which
  would open the last file. The true row is recovered from the window's own
  geometry instead: `getwininfo()`'s `topline` plus the screen row inside the
  text area, `nil` past the last line. It also answers `nil` for a click that
  belongs to another window (a drag released elsewhere) and for the winbar row
  itself, which owns its own `%@…@` click regions (neo-tree's source selector,
  filebadge's "Open view" chip).
- The `topline + winrow` math is exact for both consumers: neo-tree and
  diffview's panels (`diffview/ui/panel.lua`) all run `wrap = false` and
  `foldenable = false`, so screen rows map 1:1 onto buffer lines. A future
  consumer that wraps or folds would need a different approach.
- **`M.in_text_area(winid, mp)` + `M.lock_selection(buf)`** — the second export
  pair: "click, never drag-select" for the same two explorers. `lock_selection`
  installs buffer-local **expr** maps over `M.SELECT_KEYS` (the six
  selection-starting gestures) that return `""` to swallow a sweep across rows,
  and the **literal key** otherwise so the BUILTIN still runs. `'mouse'` is
  global-only, so buffer-local maps are the only lever; a blanket `<Nop>` was
  rejected because drag keys resolve against the FOCUSED buffer even when the
  pointer is on the border, which would have killed separator resize-drag.
- **The predicate's winid clause is the load-bearing half, and it is not the
  obvious one.** During a separator resize-drag the pointer leaves the panel, so
  `getmousepos()` reports the NEIGHBOUR's winid with an ordinary line number —
  `line` is NOT 0. A real-PTY probe (child Neovim driven with SGR mouse escapes)
  resized 39 → 54 columns with the winid predicate and stayed stuck at 39 with a
  `line == 0`-only predicate derived from `:h getmousepos()`. The `line == 0`
  clause is kept for the documented static case (pointer resting on a status line
  or separator), but it must never be the only test.
- **`replace_keycodes = true` is load-bearing**, not decorative: without it the
  returned `"<LeftDrag>"` is fed through as literal text and the fall-through
  dies silently (verified both ways).
- **Coupling**: the lock is sufficient only while each consumer's own
  `<LeftRelease>` stays a plain consuming callback. Vim finalises a mouse
  selection on the RELEASE, from the remembered press position, so a
  fall-through `<LeftRelease>` resurrects drag-select despite every drag gesture
  being locked. Both explorers map it to a plain function; their specs pin it.
- `mp` (a `getmousepos()`-shaped table) is the test seam — mouse events cannot
  be synthesized headless, the same shape as `neotree-hover`'s `M.update(mp)`.
  Spec: `tests/core/mouse_spec.lua`.

## Copy on select — `copy-on-select.lua` (required from `init.lua`)

- herdr's behaviour: a mouse selection is copied to the `+` register the moment
  the button is released. That covers a drag, a double-clicked word and a
  triple-clicked line, in code buffers and in terminal columns. The selection
  stays active, so a keyboard operator can still act on it. A `📋 Copied N
  chars|lines` INFO toast confirms it, and `quiet` mutes it. Gated live on the
  `copy_on_select` setting (default on, *Copy on select* row in `:NvSinnerMenu`).
- **Observed through `vim.on_key`, never mapped.** A global Visual
  `<LeftRelease>` map would sit under every buffer-local `<LeftRelease>` (the
  modals and both explorers). It would also take over the release Vim uses to
  finalise a selection (see *Mouse geometry* → **Coupling**). `on_key` only
  watches, so no existing mouse behaviour changes.
- **The gate is "a release that leaves Visual mode active".** Probed in an
  `--embed` child with `nvim_input_mouse`: a plain click releases in Normal mode
  and even ends an existing Visual selection. A drag releases as `<LeftRelease>`
  and multi-clicks release as `<2-LeftRelease>` / `<3-LeftRelease>` (**not**
  `<LeftRelease>`). In each of those Visual mode is already active. So a
  keyboard-made `v` selection is never copied, and no "did it drag" flag is
  needed. The copy is `vim.schedule`d, because `on_key` fires before the key is
  processed.
- **No `y` is fed.** `getregion()` + `setreg("+", lines, regtype)` leaves the
  cursor and selection where they are. It goes through `'clipboard'` /
  `vim.g.clipboard`, so OSC 52 over SSH (`core/options.lua`) works unchanged.
- **Known trade-off.** `clipboard=unnamedplus` makes `p` read `+`. So
  "mouse-select a word, then `p` to replace it" pastes the word over itself,
  which is X11 primary-selection behaviour. Turn the setting off for that flow.
- **Honest limit.** In a terminal column the selection only happens when the
  program inside has NOT enabled mouse reporting. A TUI that captures the mouse
  gets the drag itself, and Neovim never enters Visual mode.
- Seams: `M.copy()` (copies the active Visual selection, returns the lines or
  nil), `M.ns`. Spec: `tests/core/copy_on_select_spec.lua`.

## Treesitter query compat — `ts-compat.lua` (NOT required from `init.lua`)

- **What it fixes.** Neovim 0.12 changed the treesitter predicate/directive
  contract to `fun(match: table<integer, TSNode[]>, …)` — `match[capture_id]`
  is a **list** of nodes. nvim-treesitter is pinned to `branch = "master"`
  (frozen `cf12346a`, archived upstream) and still reads it as one node; its
  `query_predicates.lua:19` passes `{ force = true, all = false }`, and on 0.12
  `all` no longer exists and is silently ignored. Every affected handler then
  does `get_node_text(<list>)` and throws
  `runtime/lua/vim/treesitter.lua:197: attempt to call method 'range' (a nil
  value)`.
- **This is the "0.12.x markdown treesitter crash" this repo carried for
  months, and the diagnosis was wrong** — it is not a Neovim defect. It also
  silently broke HTML (`<script type=…>`) and bash (heredoc) injections; only
  markdown was ever reported, because only markdown had a label attached to it.
  Evidence and probes: `nvsinner-empirical-verification` Recipe 7. The archive
  contained its own disproof the whole time — FA-09 recorded "does not occur on
  stable 0.11.x", which a *runtime* regression could not explain.
- **Scope: three directives**, the only ones any shipped query uses —
  `set-lang-from-mimetype!` (html), `set-lang-from-info-string!` (markdown,
  hurl), `downcase!` (bash, hcl, php, ruby). The plugin also registers `nth?`,
  `is?` and `kind-eq?` with the same defect, but **zero query files reference
  them** in this pin; an unused handler cannot crash, and stubbing `is?` would
  mean reimplementing the plugin's locals machinery, so they are left alone.
  Re-check with `grep -rl '#nth?\|#is?\|#kind-eq?' <lazy>/nvim-treesitter/queries`.
- **The lookup tables mirror the plugin's verbatim** (`html_script_type_languages`,
  `non_filetype_match_injection_language_aliases` + `vim.filetype.match`). The
  shim fixes HOW the node is read, never WHAT the directive decides — that is
  what makes it a compat shim and not a fork.
- **`first()` takes the strict list form**, not a `type()` dual-mode guard: the
  floor is 0.12, and a guard would let a future API flip pass silently — exactly
  the failure mode that produced this incident. `tests/core/ts_compat_spec.lua`
  pins the contract so a flip fails pointing HERE, not three layers away as
  "markdown crashes".
- **Load order is load-bearing.** `apply()` must run AFTER nvim-treesitter has
  registered its handlers, so it is called from that plugin's spec `config()`
  right after `configs.setup{}` — **not** from `init.lua`. Verified: register
  pre-lazy and the plugin's own `add_directive` silently overwrites it, the shim
  never runs, and the crash returns. Do NOT reason from `markdown.lua`'s old
  pre-lazy patch: that set a *query*, a different mechanism.
- Idempotent (`M._applied`) and pcall-guarded — a failure warns and leaves the
  plugin's handlers in place rather than aborting boot. Seam: `M._reset()`.
  Specs: `tests/core/ts_compat_spec.lua`, `tests/plugins/treesitter_predicates_spec.lua`.

## Markdown reading view — `markdown.lua` (required from `init.lua`)

- Replaces render-markdown.nvim (spec kept disabled — but reverting is NOT a
  one-liner: re-enabling the plugin must be paired with removing the
  `require("core.markdown")` line from `init.lua`, or `_G.NvMdReader` and
  `<leader>m` double-register). An opt-in, per-session reading view on
  markdown buffers, OFF by default and deliberately not persisted in
  core/settings: toggled via `<leader>m` (buffer-local, `FileType markdown`)
  or the winbar "Open view" chip.
- **The `_G.NvMdReader` seam**: the module itself is the global —
  `.on` (bool), `.label()` (`"󰈙 Reading view · on"` / `"󰈙 Open view"`),
  `.toggle()`, `.click()` — consumed duck-typed by `filebadge.lua`'s markdown
  winbar evaluator (which draws the `%@…%X` click region). Keep the shape or
  update filebadge in lockstep.
- **Feature set (minimal on purpose)**: accent heading bars (overlay `▎` over
  the `#…` run + `line_hl_group` `NvMdH1`–`H6`), `•`/`◦` bullet overlays,
  checkbox glyphs (`󰄱`/`󰱒`, done lines dimmed `NvMdDone`), blockquote `▍`
  bars + dim italic body, code-fence block shading (`NvMdCode`, bg-only on
  `blend`), and full-width `─` horizontal rules. NO tables, link concealing,
  or inline-code chips — this is a reading aid, not a renderer.
- **Pattern-based on purpose — never the markdown TS tree.** Plain Lua
  patterns over the visible range (same shape, event set, debounce
  (`M.DEBOUNCE_MS` 50 ms on the edit/scroll events) and guards as
  `colorizer.lua`/`todo.lua`; `eligible()` additionally requires
  `filetype == "markdown"`). Parsing markdown with treesitter is the 0.12.x
  `node:range` nil-node crash zone; the old plugin's startup injection-query
  patch (keep only `markdown_inline`, drop the code-fence language directive)
  now lives at the TOP of this module — core loads pre-lazy, before any
  markdown LanguageTree caches its injection query — as insurance for future
  TS consumers; deletable once upstream fixes the crash.
- **Fence parity above the viewport**: `fence_open_at(buf, first)` counts
  fence-delimiter parity over `[0, first)` so a block opened above the
  visible window still shades; the pre-scan (fence shading only) is skipped
  past `M.MAX_SCAN` (10000) lines. Inside a fence nothing else decorates (a
  `# heading` in code is code). Any ```` ``` ````/`~~~` line toggles the
  state — indented-code and mixed-fence edge cases are not modeled.
- **Insert-mode skip**: the cursor line stays raw while inserting in the
  current buffer (`TextChangedI` keeps it live, `InsertLeave` restores —
  InsertLeave stays un-debounced for exactly that restore). Toggling off
  clears the namespace on every loaded markdown buffer; the autocmds stay
  installed and cost one `M.on` boolean while off (guard first in the
  callbacks — no call, no timer churn). Seams: `M._ns`,
  `M.refresh(buf, win)`, `M.MAX_SCAN`.

## Code minimap — `minimap.lua` (required from `init.lua`)

`:NvSinnerMinimap` / `<leader>xn` / the *Minimap* row in `:NvSinnerMenu`. A VS
Code-style overview of the file on the right edge of the focused window, drawn
with braille dots. **Off by default** — it covers `WIDTH` columns of text, so it
is opt-in. State lives in the persisted `minimap` setting: `M.toggle()` writes
through `core/settings`, whose applier calls `M.set_enabled()`, so the command
and the menu row can never disagree (the `<leader>lh` / `inlay_hints` pattern).

- **A float, not a split — deliberately.** `relative = "win"`, `focusable =
  false`, anchored to the host window. A real right-hand split was rejected:
  `toggleterm.lua`'s `restore_layout()` runs `wincmd L` on **every** AI-panel
  open and would shove it around, and a split would have to be denylisted in
  `window-picker` (`FT_IGNORE`), `ui-touch` (`SKIP_FT`), `indent`, `illuminate`
  and satellite. A float needs none of that — every one of those guards already
  skips floats or non-`""` buftypes, and `tests/core/minimap_spec.lua` pins
  `window-picker._editable(pane) == false`.
- **Sizing is `getwininfo().height`, NOT `nvim_win_get_height()`.** The API call
  counts the winbar row (measured: 28 vs 27 on a window carrying
  `filebadge`'s badge), and every code window here has a winbar — a pane sized
  from it hangs one row past the text area, straight over the statusline. This
  was a reported bug, not a theoretical one.
- **`GUTTER` columns stay free at the edge** so satellite's hunk/diagnostic
  ruler renders *beside* the map instead of under it (minimap + overview ruler,
  as an IDE does it). `ZINDEX = 35` sits below `backdrop.lua`'s dimming layer
  (modal zindex − 10 = 40), so the NvSinner modals still dim the pane.
- **Vertical zoom was measured, not guessed.** `ROWS_PER_CELL = 2` (each source
  line lights two of the cell's four dot rows). At 4 the OR of four lines fills
  ~70% of the cells and the map reads as a heat smear; at 2 it drops to ~57%
  and indentation blocks and line-length falloff are legible. `SPAN = 100`
  source columns map across the width, and anything past it is **clipped, not
  clamped** — clamping paints a fake solid right edge on any file with long
  lines.
- **The pane follows the editor group, not the focus.** A window that is not
  itself a code window — a cmdline/telescope/hover float, neo-tree, the AI
  terminal column — leaves the pane where it is as long as its host is still a
  live code window; only a dead or ineligible **host** hides it. Measured: with
  a plain "hide when the focused window is ineligible" rule, every `:` command
  in a noice session tore the pane down for good.
- **Click to jump** — `<LeftMouse>` / `<LeftDrag>` / `<LeftRelease>` are claimed
  by GLOBAL expr maps, installed on enable and deleted on disable, using
  `mouse.lua`'s fallthrough idiom (return `""` over the pane, return the literal
  key everywhere else, `replace_keycodes = true`). Two findings from the PTY
  probe behind this, both load-bearing:
  1. **The jump must be `vim.schedule`d.** An expr mapping is evaluated under
     textlock; moving the cursor or switching windows inside it raises E565 and
     the mapping dies silently — the click kept landing on the text *under* the
     pane.
  2. **The press must be claimed too.** With only `<LeftRelease>` mapped, Vim's
     builtin press has already moved the cursor under the pane before the
     release is delivered.
  The hit test (`M._clicked_line(mp, rect)`) goes through **screen**
  coordinates via `win_screenpos()`, not `getmousepos().winid`: a non-focusable
  float is not guaranteed to be reported as the mouse window.
- **Cheap by construction**: only the visible slice is encoded (≈ `2 × height`
  lines, never the whole file), one module-wide `vim.uv` debounce timer
  (`M.DEBOUNCE_MS`, anchored on `M._timer` against luv GC), and indent.lua's
  same-position early-exit key. Every callback guards on `M.on` FIRST, so while
  the minimap is off a scroll or keystroke costs one boolean — no call, no
  timer, no mouse map.
- Seams: `M._ns`, `M._encode(lines, { width, span, tabstop, per })`,
  `M._slice(total, w0, ws, rows, per)`, `M._eligible(win)`, `M._win()`,
  `M._clicked_line(mp, rect)`, `M.jump(line)`, `M._reset()`.

## Panel slide-in — `slide.lua` (required on demand, NOT from init.lua)

- `slide.open(win, "width"|"height", opts?)` grows a freshly opened split
  from 1 cell to its target over `DURATION` = 80 ms, ease-out cubic, one
  `vim.uv` timer at 15 ms frames, pinned in the module's `active` table (FA-05)
  and stopped + closed on finish. `opts` is `{ target = n, on_done = fn(win) }`
  (a bare number is the target; default target = the current size — call it
  right AFTER the plugin sized the panel). The shrink is synchronous, so the
  full-size frame is never painted.
- Callers: `toggleterm.lua`'s `on_panel_open` (AI columns + `<leader>t`
  terminals, after focus + `startinsert!`), the first-open CLI picker (the
  CLI column replacing it snaps via a one-shot `skip_slide`, reset even when
  the open throws), and `neo-tree.lua`'s `neo_tree_window_after_open` handler
  (new left/right windows only — a window that existed at `window_before_open`
  is a reused sidebar and never slides).
- **A terminal never slides along its width.** Neovim resizes a terminal's
  PTY to its window on every frame, and the terminal does not reflow its
  visible screen back after a shrink: the CLI got a SIGWINCH per frame and
  every visible row was cut to the narrowest width it passed (50 → 1 → 50 left
  each row as its first character; in agent mode the PTY size is the min over
  every window on the buffer, so the other tab's column was damaged too). So a
  width slide of a terminal window slides a **placeholder**: a wiped, unlisted
  `nofile` scratch wearing the window's own options (winhighlight, winbar — so
  the text area keeps its height). The terminal goes back at full size on
  EVERY exit where the window survives (finish, interruption, `stop`, a
  replacing `open`, `release`), and ALWAYS at the target size — even when the
  ending was a foreign resize; a buffer shown in no window keeps its PTY
  size, so the CLI only ever sees the final width. Height slides keep the
  terminal (10 → 1 → 10 rows was verified harmless).
  - The swap-in runs under `eventignore=all` (no handler sees the placeholder,
    toggleterm's close/hidden logic never runs) and `:stopinsert`s the pending
    `startinsert!`; a buffer-local InsertEnter guard stops toggleterm's own
    scheduled `startinsert` — it must itself be scheduled (`:stopinsert`
    inside InsertEnter does not take; probed).
  - Only the swap-back at the slide's NATURAL end, in the FOCUSED window, is
    an ordinary buffer enter: BufEnter lets `autoreload.lua` (the focus-mode
    authority) and toggleterm restore terminal-insert exactly as on an
    unanimated open. Every other swap-back runs under `eventignore`: in an
    UNfocused window toggleterm's BufEnter would schedule an unconditional
    `startinsert` into the window that really has focus (ui-touch's
    `WinLeave` is replayed instead, so the column is not left wearing its
    focus style), and an early one (`stop`, `release`) runs right before the
    caller closes or re-shows the column, where that scheduled `startinsert`
    would land in the code window.
  - The placeholder's buffer options are set only AFTER it is in the window:
    setting a `vim.bo` option on an undisplayed buffer borrows the autocmd
    window, which Neovim creates on the current buffer — the terminal — at
    full screen width, and that alone resized the PTY (measured 50 → 80).
  - `M.release(buf)` lands any slide holding `buf` out of its window and
    drains a pending swap-back; toggleterm's `win_here()` and its clearer
    (before `shutdown`) call it. `M.held_term(placeholder)` maps a placeholder
    back to its terminal, so `win_here()` and `<M-J>` still see the column
    while a swap-back is pending.
  - **A refused swap-back stays pending.** The cmdline window (`q:`) refuses a
    buffer switch (E11); the hold is kept in `holds`, retried every
    `RETRY_MS` until it lands or the window/terminal/placeholder is gone, and
    `on_done` waits for it. A terminal wiped mid-slide (`<leader>jc`, the
    cockpit's `d`, `:bd!`) closes its placeholder column instead of leaving it
    ownerless.
  - Keys typed during the slide land in the placeholder, not the CLI
    (accepted).
- **`on_done(win)`** runs once when the slide ends with the window still
  valid (normal finish, interruption, stop/replacement), after a held terminal
  is back; never for a closed window or a slide that snapped. neo-tree uses it
  to re-record `state.win_width` and redraw: `window_after_open` fires before
  the first draw, which otherwise laid rows out for the 1-column start width
  until neo-tree's 500 ms resize monitor caught up.
- **Neighbours end where the plugin left them**: the tab's window sizes are
  snapshotted at start and restored on the last frame — except a window
  someone else resized mid-slide (detected per frame), whose size wins.
- **Interruptions stop it cleanly**: window closed → stop; layout structure /
  `lines` / `columns` changed → the panel lands at its target and stops (no
  neighbour restore: the structure it was taken from is gone); the panel
  resized by someone else → their size wins (a held terminal still lands at
  the target); `stop()` / `release()` / a second `open` on the same window →
  lands at the target and, with the layout unchanged, settles the neighbours.
  **Entering the panel mid-slide is not a foreign resize**: Neovim raises the
  current window to `'winwidth'`/`'winheight'` (20 by default), and the slide
  carries on from that floor. Reading it as foreign once put a terminal back
  at 20 columns (PTY 50 → 20, rows cut).
- **Off** (instant, full size) when `vim.g.minianimate_disable` (the
  :NvSinnerMenu "Animations" row, off by default — slide only READS it) or
  `b:minianimate_disable` is truthy, when mini.animate is not loaded, and with
  no UI attached (headless — every other spec stays deterministic).
- **No double animation**: `busy(win)` / `busy()` are read by
  `lua/plugins/ui/mini-animate.lua`'s `open.winconfig` and
  `resize.subresize` predicates, so mini's open float skips the sliding
  window and its resize easing skips every resize while a slide runs, plus a
  `GRACE` (60 ms) tail — WinScrolled for the last frame fires after the timer
  callback that caused it.
- Seams: `M._has_ui`, `M._size_at`, `M._count` (and the tunables
  `M.DURATION` / `M.GRACE` / `M.RETRY_MS` the specs wait on). Public API:
  `open`, `stop`, `release`, `held_term`, `busy`. Specs:
  `tests/core/slide_spec.lua` (incl. a real PTY logging `stty size` on
  SIGWINCH; a refused swap-back is simulated with `'winfixbuf'`, E1513, the
  headless stand-in for the cmdline window's E11),
  `tests/plugins/panel_slide_spec.lua`.

## Dashboard wallpaper — `wallpaper.lua` (required from `init.lua`)

ONE image painted **behind** the start screen (`dashboard.lua`). It is **on by default**,
and on/off is the only knob: the `wallpaper_on` setting, the *Wallpaper* row in
`:NvSinnerMenu`, and `:NvSinnerWallpaper [on|off]` (no argument toggles; it
writes through `core/settings`, so the command and the row can never
disagree).

**Choosing an image was removed on purpose.** So were the user-image path
through chafa, the per-size ANSI cache, the strength setting, and the other
built-ins. Don't reintroduce them without asking.

- **Zero runtime dependencies.** The image is `assets/wallpapers/angel.ppm`
  (`M.IMAGE`, resolved through the runtimepath): a binary P6 PPM, 320×180,
  ~173 KB (the spec caps it at 192 KB). It is raw pixels, so pure Lua decodes
  it (`M.parse_ppm`). A user installing NvSinner needs **no chafa, no Python,
  nothing**. Python/PIL was used once, offline, to *author* the asset.
  chafa was only ever used for the removed user-image path.
- **Why a PPM and not ANSI.** A chafa `.ansi` file is fixed to one window size
  (~300 KB). A PPM is resampled by `M.sample` to any size: cover-fit (scale to
  fill, crop the overflow, centred), bilinear, two pixel rows per `▄` cell.
  Ship at least the screen's half-block pixel size (~210×116 full-screen): a
  smaller asset is UPscaled and looks blurred. `M.sample` precomputes the
  separable per-column / per-row weights (17 ms → 5 ms at 210×59).
  `M.grid` memoizes the decoded image and the last sample.
- **Paint rules** (`M.paint_grid`):
  - Blank cells get an overlay `virt_text_win_col` chunk with the image glyph.
  - Text cells keep their character and only get `bg` = the average of the
    cell's two pixels, so the menu's fg highlights still apply.
  - **A lone space between two non-spaces counts as text.** Otherwise the gap
    in "Find file" got an image glyph that cut the label's patch and the hover
    pill.
  - A prototype also darkened the bg under text. That painted a dark box
    behind every word, so it was dropped.
  - Colours mix toward carbon `base00` by `M.STRENGTH` (0.35), then quantize
    to `M.STEP`, which bounds the `NvWallpaper_*` groups. The group cache is
    dropped on `ColorScheme`.
  - `M.PRIORITY` (10) keeps the wallpaper under the hover pill (1000).
- **Black is transparent.** A pixel at or below `M.KEY_MAX` (6) on every
  channel means "no image". A cell keyed on BOTH halves gets **no extmark at
  all**, so the window's real `Normal` bg shows through under any theme,
  variant or transparency setting. The asset therefore stores its backdrop as
  pure black.
  - The first `angel` build remapped its backdrop onto `base00` instead, and
    ran `autocontrast` on RGB. Per-channel stretching tinted it blue, and even
    a neutral match fits only one theme. On screen it showed as a bluish panel
    around the figure.
  - The asset is grayscale. Its backdrop is thresholded (≤ 24) to 0, and the
    figure is lifted into 40–255, clear of the key.
- **Composition of `angel`.** The figure was cut from a 640×1138 portrait and
  placed **off-centre** on a 16:9 canvas, at 79% across and 74% of the height.
  The centre is where the logo and menu sit. Expect it to sit closer to the
  menu in a narrow window, because cover-fit crops the sides.
- **Padding.** The buffer is padded with empty lines up to the window height,
  so rows below the menu have a line to anchor on.
- **Repaint hook.** `dashboard.lua` calls `M.paint` after each of its draws.
  The rest of this bullet is only for the alpha tombstone: `alpha.draw` runs `nvim_buf_clear_namespace(buf, -1, …)`
  (every namespace) and rewrites the lines. So `M.attach_alpha(alpha)` (called
  from `dashboard.lua`) wraps the **`alpha.draw` field**. Alpha's own start,
  redraw and resize autocmds look the field up at call time, so all of them
  land on the wrapper, and so do the version check's redraws.
- **Lua `and/or` trap, hit twice here.** `ok and s.get(k) or nil` turns a
  `false` setting into `nil`, and `transparent(x) and nil or x` always yields
  `x`. Both were caught by the spec; keep the plain `if` forms.
- **The float.** With the *Animations* setting on (it is off by default), the
  angel hovers in place while a dashboard is on screen: a sine of `M.FLOAT_PX`
  pixel rows over `M.FLOAT_MS`, sampled every `M.FRAME_MS`. Switching the
  wallpaper off stops it too.
  - **Animations off = a still picture.** `M.start()` does nothing while
    `vim.g.minianimate_disable` is truthy, so `M.paint` paints once and neither
    it nor `FocusGained` starts a timer. `User NvSinnerSetting` (key
    `animations`) applies a change live, reading the **flag**, not the event's
    value: off stops the loop, resets `M.off` to 0 and repaints; on restarts it
    if a dashboard is on screen. The timer callback checks `M._running`, because
    a frame already queued by `schedule_wrap` would otherwise run after the stop
    and leave the picture shifted.
  - **Resample once, re-pair per frame.** `M.pixels` (the cover-fit bilinear
    resample) is memoized per window size; `M.frame(px, cols, rows, off)` only
    picks which two pixel rows fill each `▄` cell. One pixel row is half a cell,
    which is what keeps the motion smooth.
  - **Edges repeat, never blank.** Rows shifted in from beyond the canvas
    repeat the edge row, so a figure the canvas crops never opens a band.
  - **A tick repaints only when the integer offset changes** (a few times per
    cycle), and paints at `M.off` — `M.paint` uses it too, so the dashboard's own
    redraws (the version check) never snap the float back to rest.
  - **The timer is gated like statusmark's**: started from `M.paint`, never
    headless (`M._headless`), stopped by the first tick that finds no start-screen
    window in the current tab or the setting off, and by `FocusLost`
    (`FocusGained` restarts it). Every start begins the cycle at rest.
  - **A continuous fall was tried first and dropped**: wrapping the image
    through the screen showed the figure split between the top and bottom
    edges, and the owner preferred the float. Measured in a real PTY (pyte):
    the float keeps the figure on the same ~35 rows before and after `:e` →
    `:Alpha`, with no output while a file is open.
- **Shared with the image preview** (`image-open.lua`): `M.parse_bmp(raw)` (24/32
  bpp, top-down or bottom-up, same `{ w, h, data }` shape as `parse_ppm`),
  `M.contain(img, cols, rows)` (no-crop fit + centring), `M.mix(c, base, a,
  step)` and `M.paint_grid(win, buf, grid, strength, opts)` where `opts` =
  `ns` / `priority` / `key` / `step` / `col0` / `row0` / `width` / `height`
  (returns the distinct group count). Every default
  reproduces the wallpaper exactly — the dashboard passes no `opts`.
- Seams: `M.parse_ppm`, `M.parse_bmp`, `M.contain`, `M.pixels`, `M.frame`, `M.sample`, `M.float_offset`,
  `M.tick(now)`, `M.mix`, `M.paint_grid`, `M.path`, `M.grid`, `M.enabled`,
  `M.paint`, `M.refresh`, `M.attach_alpha`, `M.command`, `M._headless`,
  `M._reset`. Spec: `tests/core/wallpaper_spec.lua`.

## Font family — `font.lua` (NOT required from `init.lua`)

Behind four `:NvSinnerMenu` rows: *Italic font* (`italic_family`: `"match"`
default | `core.font.ITALICS`), *Cursor trail* (`cursor_trail`, default off; both
Ghostty only, both written to the owned file, which always holds the whole
state), *Font* (`font_family`: `"terminal"` default | the bundled
families, both in `fonts/`; the one list is `core.font.FAMILIES`, which the menu
row reads — `M.valid()` refuses anything else in `apply()` and `render()`, so a
hand-edited JSON value can never inject Ghostty keys) and
*Animations* (`animations`, default off). `core/settings` requires `core.font`
lazily from the `font_family` applier and, at boot, from `M.boot(family)`
(passed the value, because requiring settings back would recurse).

- **Ghostty** (`$TERM_PROGRAM == "ghostty"` or `$GHOSTTY_RESOURCES_DIR`; both
  survive herdr). NvSinner writes ONLY `<XDG_CONFIG_HOME or ~/.config>/ghostty/nvsinner-font`
  (`font-family = ""` reset line + the family; empty for `"terminal"`, because
  `font-family` is a repeatable key and a bare second line would append a
  fallback instead of replacing). Then `osascript` asks Ghostty to
  `reload_config`. **It never edits the user's Ghostty config**: when no known
  config (`~/.config/ghostty/config[.ghostty]`, `~/Library/Application Support/com.mitchellh.ghostty/config[.ghostty]`)
  includes the file (each `config-file` value is resolved like Ghostty does —
`?` and quotes stripped, `~` expanded, a relative path taken relative to the
INCLUDING file — and compared with `owned_file()`; commented lines ignored) it WARNs with the exact `config-file = ?<absolute path>`
  line. The include is ABSOLUTE on purpose: a relative `config-file` resolves
  against the including file, and the user's config may live outside
  `~/.config/ghostty`. Ghostty has no per-surface family, so the notice says it
  applies to all Ghostty windows.
- **Neovide**: `guifont` (an existing `:hN` / `:hN.5` size is kept); the
  pre-NvSinner `guifont` is remembered on the first change and restored when
  the row goes back to `"terminal"`. **Other
  terminals**: one INFO notice, nothing spawned.
- **Testing contract**: every process call goes through `M._run` (async,
  `cb(ok, detail)`), and paths/env through `M._home` / `M._config_home` /
  `M._getenv` / `M._is_mac`. Specs and manual probes must stub these and use a
  temp dir — never run `osascript` or write under the real `~/.config/ghostty`.
  The live reload re-fonting already-open surfaces is a manual check.
- **Italic font**: `font-family-italic` and `font-family-bold-italic`, each with a
  reset line. Neovide's `guifont` has no equivalent, so there it is a notice.
- **Cursor trail**: `custom-shader = ?"<absolute path>"` to the bundled
  `assets/shaders/cursor_warp.glsl` (MIT, third-party, kept unmodified). The GPU
  draws it. The `?` keeps Ghostty quiet once NvSinner is uninstalled.
- **Animations** has no module: the applier sets `vim.g.minianimate_disable =
  true` (off) and records `vim.g.nvsinner_animations_off_by_menu`; on clears the
  flag ONLY when NvSinner set it, so a user's own `minianimate_disable = true`
  survives. `setup()` seeds it at boot unless the user already set the flag, and
  because the default is off, a session with no settings file gets it too. It
  covers all decorative motion: mini.animate, `core/slide.lua`, the
  `core/wallpaper.lua` float and the `core/statusmark.lua` shimmer all read it
  (the last two also listen to `User NvSinnerSetting`, since they own a loop).
