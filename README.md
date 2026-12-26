# neowar

Warcraft III map development in Neovim, over the same `wc3` binary and
project model as [WarRaft's VS Code extension](https://github.com/WarRaft/wc3-rs)
(`wc3-rs`): a map is a project of plain files (`wc3.bni`) — scripts,
triggers, object data, terrain, placed things, imports — edited as text
and built into a `.w3x`.

neowar is the Neovim shell around `wc3 server`. All language logic
(parsing JASS/vJASS/Zinc/Lua/AngelScript, lint, the project/layer model,
builds) lives in that one Rust binary; this plugin is pure Lua: a port
of the extension's binary wire protocol, an in-process LSP translator
(`vim.lsp.start` with a Lua `cmd`), binary-files-as-text buffers, and
`:Wc3*` commands.

## Features

Implemented and tested headless against a locally built `wc3` + a
Classic (1.26a) game folder:

- **Full LSP surface** via the shim: project-wide diagnostics (lint
  rule codes, quick fixes, related locations — including files never
  opened), semantic highlighting, hover (with warraft.org declaration
  docs, `@pure`/`@color`/`@rawcode`/`@file`/`@frame` extensions and
  post links), go-to-definition, references, document highlight,
  rename (with the map-rewrite warning), document/workspace symbols,
  completion (code names, FDF frames/keys in strings, `wc3.bni` path
  completion), signature help, formatting, folding, inlay hints
  (object-field names and types, header settings), document colors,
  document links, code actions (diagnostic fixes, the server's Fix
  actions, whole-file Fix, and JASS refactorings: Move to File,
  Extract to Function, Extract to Local, Inline) and code lenses (Build buttons in
  `wc3.bni`, the generated-script note). Works with any completion
  engine / Trouble / Telescope setup the user already has.
- **Languages**: JASS + vJASS-in-`.j` (and `.vj`, a common toolchain
  extension), Zinc, Lua, AngelScript, BNI
  (`wc3.bni`, game tables like `TriggerData.txt`, `X.patch.txt`),
  WTS, txt2, FDF/TOC, MDL and `.scenario` (game_play steps) — detected
  as filetypes, analyzed by the server under each project's `wc3.bni`
  settings. Custom filetypes get a `commentstring` (so Neovim's `gcc` /
  `gc` work). Minimal regex `syntax/` files cover editing with no server
  running.
- **Binary files as text**: object data (`.w3a/.w3b/.w3d/.w3h/.w3q/.w3t/.w3u`,
  `.w3o`), cameras, regions, sounds, terrain header, map info,
  doodads/units (`war3map.doo`, `war3mapUnits.doo`), replays, imports,
  minimap icons, the custom script (`.wct`), triggers (`.wtg`),
  AI editor data (`.wai`) and models (`.mdx` as MDL) open as their
  text form (`wc3obj://` buffers) and save back into the binary file;
  unreadable files show the error with `:Wc3Hex` as the way to the
  bytes; `.wtg`/`.wct` save paired. Files *inside* a map open the
  same way (`wc3map://…/map.w3x/war3map.w3i`) through the server's
  map filesystem; opening a `.w3x` shows an info page, and a WC3 image
  (`.blp`/`.dds`/`.tga`) shows its format, size and mips with the
  picture commands (`image_page`). Telescope file previews decode the
  same binary-as-text files through the server and show `.bni` files
  with the `bni` filetype/syntax (instead of raw bytes or INI).
- **Commands**: `:Wc3Build [name]` (build-name completion; errors go to quickfix),
  `:Wc3BuildLast`, `:Wc3StopBuild`, `:Wc3ToggleBuildOnSave` /
  `:Wc3ToggleWatch` (runtime toggles for `build_on_save` and
  `build_on_external_change`; `require('neowar').statusline()` shows
  `[wc3:save:watch]` when enabled), `:Wc3TestMap [build]` (game in a floating
  terminal; a failed game's log stays open, its full output is saved
  in the project's `.wc3/test-map.log` and a timestamped copy under
  `.wc3/test-map-logs/`, and its errors/warnings are parsed into
  quickfix automatically; `:Wc3StopTestMap` stops it),
  `:Wc3TestMapLast` (same build as last test),
  `:Wc3TestLog [errors|warnings|all|history] [path]` (the last Test Map
  log in a split with `wclog` highlighting, source locations in the
  quickfix list and `<CR>` to jump to the source line; `history` picks
  a timestamped archived log),
  `:Wc3Diagnostics [errors|warnings|all] [--all-projects]` (project-wide
  diagnostics picker including unopened files: source preview, quickfix
  items, Enter to jump, a scope row switching current project/all
  projects, the `--all-projects` flag, a fix row for one quick fix and
  `Apply all fixable fixes` editing the affected buffers unsaved),
  `:Wc3Help` (contextual cheatsheet for the current buffer: its keys,
  editor mappings and relevant `:Wc3*` commands),
  `:Wc3Hub [project]` (optional project overview on demand — by default
  a neogit-style single full-window buffer in its own tab, kind via
  `hub.kind` — `wc3hub://<wc3.bni>`: foldable Project / Map / Builds &
  Test / Diagnostics / Settings / Objects / Projects sections with live
  counts, Enter actions and transient action menus — `b` build/test
  menu, `t` Test Map, `d` diagnostics, `p` project, `m` map, `o`
  objects, `s` settings form, `g` refresh, `?` help; live refresh on
  server pushes, build/test finishes and settings writes; opening files,
  diagnostics, the settings form or the object editor reuses the hub
  window (the hub buffer is hidden; `q` in the editors returns to it,
  `<C-^>` from a file, or `:Wc3Hub`); workspace projects switch in
  place; `q` closes the hub tab; no persistent workbench layout — normal
  files, buffers, splits, quickfix and pickers stay the primary
  workflow),
  `:Wc3SettingsForm [project]` (project settings as an editable form
  buffer `wc3settings://<wc3.bni>`: rows edit in anchored inline popups
  with `project_write` validation, add/remove build, choose game and
  test build; `q` restores the previous buffer when opened in a host
  split; keys via `keymaps.settings_form`),
  `:Wc3Wts [map-or-wts] [query]` (pick a `war3map.wts` string via
  `wc3 tool wts_list`: `TRIGSTR_<n>`, comment/origin, text preview;
  Enter opens the `.wts` at its `STRING` line; the `Edit a string
  (wts_set)…` action opens a small editor buffer where `:w` saves via
  `wts_set`),
  `:Wc3Grep [options] [query]` (case-insensitive literal search over
  project text files: code, `.trg`, `.wts`, `.bni`, map root text —
  plus map-root `.w3x`/`.w3m` text members like `war3map.j`,
  `war3map.wts`, `Scripts\...`; options `--regex` (Vim regex,
  case-insensitive very-magic by default), `--ext=j,trg` (only those
  extensions), `--no-archives`; preview with context and Enter jumps to
  file/line/column; loaded buffers searched with unsaved edits),
  `:Wc3JassState [seconds] [players=…] [chat=…] [spells=…]` (build
  then run the map's script on wc3-run's VM without the game; JSON state
  in a `wc3state://` buffer, saved to `.wc3/jass-state.json` and the
  current map copy to `.wc3/jass-prev.w3x`; `players=0,1:computer`,
  `chat=1.5@0:hello;2@1:bye`, `spells=1@Hpal:A000:2`, or inline JSON
  arrays),
  `:Wc3JassStateDiff [previous] [options]` (build current, compare VM
  state with the saved previous build via `with`/`with_archive`, or a
  given map/script/recorded `.json`; updates previous; result in
  `wc3state://#diff` and `.wc3/jass-state-diff.json`),
  `:Wc3JassStateCompare [state.json] [options]` (compare VM state with
  a game-recorded state, default `.wc3/play/state.json`, via
  `with_recorded`; result in `wc3state://#compare`),
  `:Wc3GamePlay [file]` (play a `.scenario` in the game out of sight via
  `wc3 tool game_play`: writes `.wc3/play/result.md`, archives each run
  in `.wc3/play/<timestamp>/` and offers shots, state and log; step
  parse errors go to quickfix and jump to the scenario line; `.scenario`
  has its own syntax/filetype),
  `:Wc3GamePlayLast` (replay the last scenario),
  `:Wc3NewScenario [file]` (create a `.scenario` template or open it),
  `:Wc3ProjectInfo` (read-only project/Test Map state),
  `:Wc3ProjectSettings` (interactive editor over `wc3 settings` and
  `wc3 tool project_write`: edit game, roots, sources, builds, script,
  compatible, test options and player slots; `Add build…` /
  `Remove build…` / `Choose test build…`, file/dir completion for path
  fields, `project_write` warnings shown after saving; a section present
  in `wc3.local.bni` is edited there),
  `:Wc3OpenProject`, `:Wc3ProjectRoot`, `:Wc3CdProject`, `:Wc3AllSettings`
  (read-only view with defaults, following `wc3.bni` as typed),
  `:Wc3ChooseGame`, `:Wc3Fix`, `:Wc3ExpandMacros`, `:Wc3ShowJass` /
  `:Wc3ShowLua` / `:Wc3ShowAngelScript` (a trigger's generated code,
  live), `:Wc3Split`, `:Wc3ModelConvert`, `:Wc3ImageConvert`,
  `:Wc3ImageInfo`, `:Wc3PreviewImage`, `:Wc3ImageGridCut` (cut a
  sheet into cells), `:Wc3Hex` (xxd buffers),
  `:Wc3SaveAs` (copy a file, in a map too, elsewhere),
  `:Wc3RevealFolder`,
  `:Wc3NewProject`, `:Wc3NewProjectFromMap`, `:Wc3MapInfo`,
  `:Wc3MapRestoreNames`, `:Wc3MapToFolder`, `:Wc3MapFiles` (map files
  picker with actions: New file…, Import file…, Rename file…, Delete
  file…, plus Enter to open and a preview of text files' contents;
  binary files show their size),
  `:Wc3Units [--id=..] [--player=N] [--rect=l,b,r,t] [--limit=N] [--map=..] [query]`
  and `:Wc3Doodads [options] [query]` (what the map places via
  `wc3 tool doo_list`: name from the game's files, id, owner/position,
  detail preview; Enter opens the decoded `war3mapUnits.doo` /
  `war3map.doo` at that section),
  `:Wc3AsApi [query]` (AngelScript/UjAPI API reference picker: `string`,
  `array<T>`, `dictionary`, `table`, `any`, `datetime`, `ref`, `weakref`,
  `grid<T>`, math, `Jass::`, UjAPI functions `print`/`FourCC`/`yield`/
  `createThread`/`std::...`; Enter inserts the name/snippet),
  `:Wc3AsIncludes [file|--project]` (AngelScript `#include` picker:
  resolves includes beside each file and in `sources=`/map roots, marks
  missing ones, or lists all `.as` files as entry/included/stray with
  their include graph),
  `:Wc3NewAngelScriptProject [folder]` (new project with `[build]
  script=as`, `[test] ujapi=1`, `root/` and a `src/war3map.as`
  template), `:Wc3SwitchToAngelScript [project]` (sets `script=as` on
  every build, `[test] ujapi=1`, creates `war3map.as` when no entry
  exists; respects `wc3.local.bni` section overrides),
  `:Wc3Ujapi [project]` (UjAPI/AngelScript status: resolved UjAPI
  folder and its `UjAPI.dll`/`UjAPI.mpq`/`Modules/AngelScript.dll`,
  candidates `$WC3_UJAPI` / `<plugin>/ujapi` / `~/.wc3/ujapi` /
  `config.ujapi`, project `script=as`, `[test] ujapi`, `[as] natives`,
  `.as` files and warnings), `:Wc3UjapiInstall [folder]` (copies the
  three UjAPI files to `~/.wc3/ujapi`); `:checkhealth`,
  `:Wc3ProjectInfo` and `:Wc3Status` show UjAPI state,
  `:Wc3Preflight [--no-build] [--build=name] [--errors] [project]`
  (pre-test check: build, `code_check`, `obj_check` on map object data,
  `slk_lint` on project `.slk` files, UjAPI/AngelScript checks
  (`script=as`/`ujapi` mismatch, UjAPI files, missing `#include`, stray
  `.as`, missing `[as] natives=` files) and `game_missing`; everything
  in one quickfix list plus a per-step report float),
  `:Wc3MissingAssets` / `:Wc3AssetAudit` (missing asset audit via
  `game_missing`: paths the map's objects, sounds and script name that
  neither the map nor the game have; quickfix entries and a picker
  where Enter copies the missing path),
  `:Wc3ImageEdit [file] [--to=out] [--quality=N]` (interactive
  `image_edit` builder: trim, square, power of two, rotate 90/180/270,
  flip, resize, crop, undo/clear, save),
  `:Wc3IconSets [project]` (available icon sets, parameters, variants
  and issues via `icon_sets`; Enter copies the set name),
  `:Wc3IconPreview [file] [--set=..] [--params=k=v,...] [--out=dir]`
  (renders icon variants through `wc3 mcp` `icon_preview`, writes PNGs
  under `.wc3/icons/<name>/`; Enter opens a variant),
  `:Wc3MapImage [terrain|pathing] [--scale=N] [--show=..] [--region=..]`
  (renders `w3e_image` / `wpm_image` through `wc3 mcp`, writes the PNG
  under `.wc3/images/` and opens it in the image viewer command),
  `:Wc3MapDerive [--what=..] [--into=root]` (regenerates
  `war3map.wpm`, minimap, icons and shadows with `map_derive`),
  `:Wc3Regions [--map=..] [query]`, `:Wc3Cameras`, `:Wc3Sounds`,
  `:Wc3Imports`, `:Wc3MinimapIcons` (the map's `war3map.w3r/w3c/w3s/imp/mmp`
  entries through `w3r_list`/`w3c_list`/`w3s_list`/`imp_list`/`mmp_list`,
  with detail previews and Enter opening the decoded file at the
  entry's section/line),
  `:Wc3MapNewFile`, `:Wc3MapRenameFile`, `:Wc3MapDeleteFile`, `:Wc3MapImportFile`,
  `:Wc3Maps`, `:Wc3PickProject`, `:Wc3PickBuild`, `:Wc3Pick` (a picker over
  every `:Wc3*` command with its description), `:Wc3PickMap`, `:Wc3PickObject`,
  `:Wc3AssetPlan`, `:Wc3DeclarationsCheck`,
  `:Wc3ServerLog`, `:Wc3ServerStatus`, `:Wc3Status`, `:Wc3RestartServer`,
  `:Wc3RootsChanged`, `:Wc3Txt2Preview`, `:Wc3McpConfig`,
  `:Wc3ObjectBrowser` (pick an object, open its file at its section),
  `:Wc3ObjectInfo` (rawcodes resolved to names; defaults to rawcode under cursor),
  `:Wc3ObjectNew` (add a custom object),
  `:Wc3ObjectStandards` (the game's, with changed copies),
  `:Wc3ObjectEditor` (one object's fields, edited in a side buffer; defaults to rawcode under cursor),
  `:Wc3ObjectDiff [rawcode] [kind]` (`wc3 tool obj_values` changed
  fields only: current vs standard value, with base/name/type/level),
  `:Wc3ObjectFind [kind] [name-or-field op value]` (`wc3 tool obj_find`
  over the game's standard objects and the map's own; Enter opens a map
  section when present),
  `:Wc3ObjectDelete` / `:Wc3ObjectDuplicate` / `:Wc3ObjectRename` / `:Wc3ObjectCopy` / `:Wc3ObjectPaste` (manage/copy object sections),
  `:Wc3ObjectRefs` / `:Wc3ObjectRenameRefs` (find/rename rawcode refs in project files),
  `:Wc3AiCondition` (an AI condition parsed: phrase and errors),
  `:Wc3AiEditor` (the AI's sections with condition/catalog/edit menus),
  `:Wc3AiScript` (the AI exported as its `.ai` JASS script),
  `:Wc3MergeMade`/`:Wc3MergeApply`/`:Wc3MergeDiscard` (a deprotected
  script's main/config beside the build's, and back),
  `:Wc3TriggerFunctions [--kind=..] [query]` (World Editor trigger
  functions from `UI\TriggerData.txt` via `trg_functions`: summary
  preview, Enter fetches full details and inserts the ready line below
  the cursor), `:Wc3TriggerTypes [type] [query]` (trigger types and
  presets via `trg_types`; insert a preset code at the cursor),
  `:Wc3Natives [--kind=..] [--script=..] [--as] [query]` (JASS natives,
  functions and globals from `common.j`/`Blizzard.j`/`common.ai` via
  `jass_natives`: declaration, comment, script/line preview; Enter
  inserts the name at the cursor, with a `Jass::` prefix in AngelScript
  buffers or with `--as`),
  `:Wc3Symbols [workspace] [query]` (Telescope picker over the current
  file's document symbols or the project's workspace symbols with
  kind/parent/source preview and Enter to jump),
  `:Wc3QuickFix` / `:Wc3QuickFix!` (whole-file quick fixes for
  AngelScript, Zinc and Lua from `QUERY.ACTIONS`: picker with edit
  preview, `!` applies all non-overlapping fixes; `:Wc3Fix` on those
  buffers opens the same picker, while JASS whole-file Fix stays
  `:Wc3Fix`),
  `:Wc3CodeActions` (or `:'<,'>Wc3CodeActions` for a line range: LSP
  fixes and refactorings at the cursor/selection with edit/diagnostic
  preview; Enter applies the edit and/or runs the command),
  `:Wc3RefactorMove`/`:Wc3RefactorExtractFunction`/
  `:Wc3RefactorExtractLocal`/`:Wc3RefactorInline` (JASS refactorings,
  also as LSP code actions; block closers are inserted on Enter,
  configurable with `close_blocks = false`),
  `:Wc3Transitions [name] [jass|zinc]` (screen transitions: pick one,
  preview its description/parameters, set time/parameters, insert the
  generated JASS/Zinc script), `:Wc3TransitionsLast` (the last one with
  its kept time and parameters),
  `:Wc3GameCheck` (game-folder check; marks folders carrying UjAPI files),
  `:Wc3AngelScript`, `:Wc3CheckWE`, `:Wc3Assets`,
  `:Wc3AssetAdd`, `:Wc3McpInstall`, `:Wc3Tool`, `:Wc3TakeCodeOut [map]`
  (`wc3 tool wct_extract`: pick custom script/custom-text triggers into
  `[code] sources=`, map backed up), `:Wc3TriggerSearch [query]` (search
  `.trg` files and the map's `war3map.wtg` triggers/variables; preview
  and jump to `:Wc3TriggerView`), `:Wc3Run` (the newer
  `wc3` CLI modes: game folders, AngelScript, World Editor checks,
  WarRaft assets, MCP install and one-shot MCP tools with name
  completion, and `wc3 run` in a floating terminal; `:Wc3Tool` without a
  name picks one of the MCP server's tools with its description and
  arguments as a preview), and
  `:Wc3BuildServer` (below). New projects (`:Wc3NewProject`,
  `:Wc3NewProjectFromMap`) write the current `wc3.bni` template;
  `:Wc3NewProjectFromMap` asks **Files in a Folder** or **Keep the Map
  as It Is** (map stays, code in `src/`, build output under `build/`),
  and a game folder outside the project goes into `wc3.local.bni`
  (ignored) instead of `wc3.bni`. A map whose script is its author's
  AngelScript (`wc3 angelscript`) gets `script=as` and `[test] ujapi=1`.
  `:Wc3ChooseGame` and new-project game prompts list known games with
  their version from `wc3 game` (and a preview of the check:
  classic/Reforged, Test Map can run it or why not).
- **Pickers**: Telescope when it is on the runtimepath (fuzzy search,
  previews, the user's mappings), falling back to `vim.ui.select`
  (dressing.nvim or another handler) when it isn't. Any list mixing the
  map's own with the game's (object browser, standard objects, trigger
  and AI parameter object choices) has **Custom only** / **Changed only**
  switches with counts (in Telescope `<C-o>` / `<C-s>` toggle them too;
  both on show either). Previews cover transitions (description,
  parameters and ranges), objects (rawcode, name, kind, state, source),
  `wc3.bni` projects (the manifest text), maps, files, tool arguments,
  trigger/AI parameter choices, function catalogs, places and Extract
  Triggers. `:Telescope neowar` exposes projects, maps, builds, objects,
  object_browser, standards, transitions, transitions_last, games,
  tools, extract_triggers, storage and pick.
- **Buffer editors (phase 2)**: the trigger editor as buffers
  (`:Wc3TriggerView` — tree + trigger view over `TRIGGER_VIEW/EDIT/
  CHOICES/CATALOG`, toggle/move/copy/paste/new/params/variables/
  convert-to-custom-text, custom-script pieces as `wc3code:` buffers),
  the SLK table grid (`:Wc3SlkTable`, cell edits written to the text),
  the game-files storage picker (`:Wc3Storage`, over the `wc3 model`
  backend; models open as MDL, binary forms converted, copy into the
  project), Extract Triggers (`:Wc3ExtractTriggers`), the AI editor
  (`:Wc3AiEditor` over a `.wai`'s sections) and the object field editor
  (`:Wc3ObjectEditor`; also opened in the hub window from `:Wc3Hub`,
  where `q` returns to the hub).
  The hub and settings form use the shared UI primitives in `ui.lua`.
- **warraft.org declarations**: hover descriptions for the game's
  natives fetched and cached (`stdpath('state')/neowar/declarations.json`,
  shared with `wc3 mcp`), version-checked hourly.
- **tiles.bni**: when a map's own `Terrain.slk` is gone and its tiles'
  pathing differed from the game's, the server's `TilesLost` push asks
  whether to keep them (`Keep in tiles.bni` answers `KeepTiles`; or
  `Use the Game's`).

Deliberately not in neowar (no TUI form; removed from the plans):
the WebGL panels (World Editor, model viewer, in-game UI editor,
units console, FDF layout view), the DAP debugger, background-removal
networks, model-preview rendering, and Publish to WarRaft (browser
OAuth + secret store upstream; `:Wc3AssetPlan` shows what publishing
would upload). Their files edit as text forms above.

## Requirements

- Neovim ≥ 0.11 (`vim.uv`, `vim.lsp.start` in-process `cmd`,
  `vim.system`, `vim.ui.open`).
- The `wc3` binary (the one binary: `wc3 server` is the language
  backend; `build`/`test`/`settings`/`split` ride along). A lone
  `wc3-server` binary also works for editing (build/test commands
  then point at `:Wc3BuildServer`).
- For name/object/trigger checks: a game folder in the project
  (`[project] game=` in `wc3.bni`) — `:Wc3ChooseGame` writes it.
- `xxd` for `:Wc3Hex`; `curl` for declaration docs; `cargo` + `cmake`
  only for `:Wc3BuildServer`.

### Getting the binary

Resolution order: `bin` in setup → `$WC3_BIN` → `<plugin>/bin/wc3`
(then `wc3-server`) → PATH.

- x86-64 Linux/macOS/Windows: the
  [GitHub release](https://github.com/WarRaft/wc3-rs/releases/latest)
  (`wc3-linux`/`wc3-macos`/`wc3-windows.exe`). Note the x86-64 Linux
  binary **aborts on aarch64/16K-page machines** (jemalloc built for
  4K pages) — verified on this machine.
- Any platform, native: `:Wc3BuildServer` (or
  `scripts/build-server.sh [dir]`) clones the ~37 sibling WarRaft
  crates next to `wc3-rs` (they are path dependencies by design) and
  `cargo build --release`s the CLI + server into `<plugin>/bin/`.
  Needs `git`, `cargo`, a C compiler and `cmake`.

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  dir = '~/bowa/neowar', -- or your clone path; no build step
  lazy = false, -- loads at startup; the wc3 server itself still starts lazily
  opts = {
    bin = '/path/to/wc3', -- optional; see resolution order above
  },
}
```

(Lazy-loading by `cmd`/`ft` instead needs *every* `:Wc3*` command and
supported filetype listed — see `lua/neowar/init.lua` and
`lua/neowar/lang.lua` — or those commands/files silently won't load
the plugin.)

Or manually: clone anywhere, add it to `runtimepath`, and call
`require('neowar').setup({})` (auto-setup runs unless
`vim.g.neowar_no_auto_setup` is set; a second `setup()` call only
updates the configuration). See `:h neowar` and
`lua/neowar/config.lua` for every option.

Quick start:

1. `:Wc3NewProjectFromMap` on a `.w3x`, or `:Wc3NewProject` in a
   folder; point `[project] game=` at your Warcraft III folder
   (`:Wc3ChooseGame`).
2. Edit code and the map's files as text — binary files open decoded.
3. `:Wc3Build`, `:Wc3TestMap` to run it (errors land in quickfix,
   `:Wc3TestLog` opens the log, `neowar.statusline()` shows state);
   `:Wc3Hub` is an optional overview on demand, `:Wc3SettingsForm` an
   inline-edited settings form. `:checkhealth neowar` diagnoses
   binary/game setup; type `:Wc3Help` for commands/keys that fit the
   current buffer.

Statusline integration: `require('neowar').statusline()` / `require('neowar').status()` (also reports `test_running`, `last_build_result`, `last_test_result`).

UI helpers & events: `require('neowar').ui` (theme-aware highlights, open kinds, foldable sections/tree nodes with icons and actions, transient menus, anchored inline input/choice popups, winbar, refresh bus), `.hub`, `.settings`, `.events`; `User` events `NeowarFile`, `NeowarStatus`, `NeowarBuildDone`, `NeowarTestStarted`, `NeowarTestDone`, `NeowarSettingsChanged` and `NeowarUiRefresh` carry data in `ev.data` (see `:h neowar-ui`).

Pickers: `:Wc3Pick`, `:Wc3PickProject`, `:Wc3PickBuild`, `:Wc3PickMap`, `:Wc3PickObject` (vim.ui.select; also Telescope extension `neowar`: projects/maps/builds/objects).

## Architecture

```
Neovim buffers ──filetypes──► objects.lua (BufRead/WriteCmd)
      │  :Wc3TriggerView/SlkTable/Storage ──► triggers.lua/slk.lua/storage.lua (+ wc3 model backend)
      │                                │  Objects/Fs requests
      ▼                                ▼
vim.lsp client ──LSP──► lsp.lua (in-process shim, utf-16)
                              │  Query/File/Legend (binary protocol)
                              ▼
                        wc3 server (Rust, one process)
                              │  CLI for one-shot jobs
                              ▼
                        wc3 build/test/settings/split/asset-plan
```

The wire protocol is upstream's (`server/src/protocol.rs` ↔
`extension/protocol.js`); `lua/neowar/protocol.lua` is its third twin —
keep all three in step when it changes. One server process serves the
whole session; roots are sent on `DirChanged`; the server watches the
disk itself and pushes `File` messages (diagnostics for every project
file, tokens for open ones).

## Development

```bash
tests/run.sh [path-to-wc3] [path-to-game-folder]
```

Headless specs (protocol roundtrips; integration against a fixture
project and, when given, a real game folder; a commands spec for the
one-shot `:Wc3*` commands, with a sample `.w3x` built by the fixture
step when the full `wc3` CLI is at hand). `NEOWAR_TEST_BUILD=1` also
runs `:Wc3Build` on the fixture (a game folder is required for that).
See `AGENTS.md` before changing protocol/LSP/object-buffer behaviour.

## License / upstream

neowar is MIT (see `LICENSE`). It is not affiliated with WarRaft;
`wc3` itself, its project format and its binary protocol are
upstream's (CC0-1.0, https://github.com/WarRaft/wc3-rs), and the
`wc3.bni` template under `templates/` is copied from there.
