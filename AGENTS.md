# AGENTS.md — working on neowar

neowar is a pure-Lua Neovim plugin that fronts WarRaft's `wc3` binary
(`wc3 server` language backend + `wc3 build/test/settings/split` CLI)
from <https://github.com/WarRaft/wc3-rs>. No other runtime deps.

## Layout

| File | What |
| --- | --- |
| `lua/neowar/protocol.lua` | Wire protocol port (`u32 len \| u8 kind \| body`), encoders/decoders |
| `lua/neowar/server.lua` | One `wc3 server` process over `vim.uv` pipes; frame reassembly; request/response; pushed `File`/`Legend`/`Status`/`Wanted` |
| `lua/neowar/lsp.lua` | In-process LSP shim (`vim.lsp.start({cmd=fn})`): translates LSP ↔ Queries/`File` pushes |
| `lua/neowar/objects.lua` | Binary-as-text buffers (`wc3obj://`, `wc3map://`, map page) via `BufReadCmd`/`BufWriteCmd` |
| `lua/neowar/commands.lua` | All `:Wc3*` commands |
| `lua/neowar/triggers.lua` | Trigger editor buffers (view/tree/ops/dialogs) + custom-script pieces |
| `lua/neowar/ai.lua` | AI editor view, condition ops (view/choices/edit/catalog), `.ai` export |
| `lua/neowar/ui.lua`, `hub.lua`, `events.lua` | Shared UI primitives (open kinds, sections, menus, buffer winbars, refresh bus), `:Wc3Hub` single-buffer dashboard (own tab by default, same-window actions), public `User` events/API |
| `lua/neowar/settings.lua` | Project settings picker and `:Wc3SettingsForm` form buffer |
| `lua/neowar/sections.lua` | BNI-section reading shared by the AI and object editors |
| `lua/neowar/objeditor.lua` | Object field editor buffer over an object file's text form |
| `lua/neowar/slk.lua` | SLK table grid buffer |
| `lua/neowar/storage.lua`, `modelbackend.lua` | Game-files picker over `wc3 model` LIST/READ |
| `lua/neowar/extract.lua` | Extract Triggers (plan, query, write, trash) |
| `lua/neowar/project.lua`, `manifest.lua` | `wc3.bni` finding/editing (port of `manifest-edit.js`), CLI runner, game choosing |
| `lua/neowar/declarations.lua` | warraft.org declaration fetch/cache (port of `declarations.js`) |
| `lua/neowar/lang.lua` | Filetypes ↔ server language ids, BNI-name detection, supported set |
| `lua/neowar/config.lua`, `init.lua`, `health.lua` | `setup()` surface, attach autocmds, `:checkhealth` |
| `syntax/*.vim` | Regex fallback highlighting (server semantic tokens are primary) |
| `templates/wc3.bni.template` | Copied from upstream `extension/wc3.bni.template` |
| `scripts/build-server.sh` | Clones sibling crates + cargo-builds `wc3` into `bin/` |
| `tests/` | Headless specs (`run.sh`) |

## Invariants — break these and things silently corrupt

- **Protocol has three twins**: upstream `server/src/protocol.rs`,
  `extension/protocol.js`, and `protocol.lua` here. When upstream
  changes a kind/field/enum order, update `protocol.lua` in the same
  commit and bump the spec. Unknown frames are skipped, never fatal.
- **Positions are UTF-16 everywhere on the wire.** The shim advertises
  exactly `positionEncodings = { 'utf-16' }`; never add utf-8/32.
  Protocol ranges are `{startLine, startChar, endLine, endChar}`.
- **One server process per Neovim session.** `lsp.start_client` reuses
  the `neowar` client (`reuse_client` by name). Roots go out on
  `initialized` and `DirChanged` (debounced) via `server.send_roots`.
- **Legend race**: the server's `Legend` is its first frame. The
  `initialize` handler waits up to 2 s for it before answering, or
  semantic tokens advertise an empty legend for the whole session.
- **Binary-as-text buffers rename themselves** to `wc3obj:///abs/path`
  in `BufReadCmd`; the document id on the wire is that URI, the Open
  `path` is the real file. `wc3map://` ids are plain inner paths
  (`<map.w3x>/war3map.j`). `.wtg`/`.wct` write paired.
- **Timers**: always `pcall(timer:close())` (and clear registry entries
  on fire) — double-close throws inside scheduled callbacks and aborts
  the triggering command. `util.debounce` reuses one timer.
- **Never notify at ERROR from inside `BufReadCmd`/autocmds without
  deferring** — it aborts the `:edit`. `util.notify` fails soft.
- **Synchronous waits** (`BufReadCmd` conversion) go through
  `server.wait_for` (`vim.wait` pumps `vim.schedule` callbacks and uv
  timers — verified). Server dispatch decodes under `vim.schedule`.
- **LuaJIT has no `string.pack`** — LE integers are packed by hand in
  `protocol.lua`. Bare keywords (`local`, `end`) are invalid as table
  keys; quote them.
- **Lua patterns have no alternation** (`|` is literal, no `(?:...)`,
  no `\\d`/`\\s`): JS regex ports must be hand-scanned (see
  `manifest.unvalue`, `triggers.script_parts`). JSON `null` decodes to
  `vim.NIL` (truthy userdata) — normalize before indexing
  (`triggers.refresh`, variable `initial`).
- **Trigger op lines are 1-based** slice lines; a `.wtg`'s edit/choice
  query text is prefixed `<picked>\n<arg>`, a `.trg`'s is bare.
  `result.wct` edits are in *text-form* coordinates: apply them to the
  loaded text buffer (hidden via `bufadd`+`bufload` if needed), never
  to the binary file on disk.

## Commands

```bash
tests/run.sh [path-to-wc3] [path-to-game]    # specs (needs the binary in/at bin/wc3)
luajit -bl lua/neowar/*.lua                  # parse-check everything
nvim --headless -u NONE -c "set rtp+=." -c "lua require('neowar').setup({bin='...'})" -c qa
```

Getting a `wc3` binary: GitHub releases are x86-64 and abort on
aarch64/16K-page Linux (jemalloc). Native builds need the sibling
repos — that's what `scripts/build-server.sh` automates (needs
`git`, `cargo`, `cc`, `cmake`).

## Conventions

- Mirror the VS Code extension's behaviour and **name things the same**
  (`wc3.build` → `:Wc3Build`, `QUERY.FIX` → Fix). When in doubt, read
  upstream `extension/extension.js` first — it is the reference shell.
- Prefer extending the one home of a concern (protocol in
  `protocol.lua`, CLI runs in `project.run_wc3`, floats in `util`).
- New `:Wc3*` surface belongs in `commands.lua` + registration in
  `init.lua` + a line in `README.md`/`doc/neowar.txt`.
- Only TUI-feasible forms belong here. Deliberately excluded (no
  terminal form, removed from plans): World Editor / model viewer /
  console / Edit-UI / FDF layout webviews, DAP debugging, RMBG,
  model-preview rendering, WarRaft publish. Don't add stubs for them.
- Commit subjects: `feat:`, `fix:`, `docs:`, `test:` prefixes.

## Known upstream quirks (not neowar bugs)

- Replays whose `game=` name is non-ASCII can fail TO_BYTES roundtrip
  unmodified (31-byte field counted in bytes; upstream `w3g-rs`).
  neowar surfaces the refusal; the buffer stays modified.
- The x86-64 release `wc3-linux` aborts under aarch64/16K pages.
