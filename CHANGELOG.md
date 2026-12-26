# Changelog

## Unreleased

- Native-workflow cleanup: the persistent workbench layout (modes,
  sidebar/tray, main tabs and tasks) was dropped; normal files, buffers,
  splits, quickfix, commands and pickers remain the primary workflow.
- Optional `:Wc3Hub` overview on demand as a neogit-style single
  full-window buffer in its own tab by default (`hub.kind` configurable)
  with hero status, foldable icon sections (Project, Map with
  collapsible roots, Builds & Test, Diagnostics, Settings, Objects
  grouped by kind, Projects), action menus, mouse clicks and live
  refresh; actions that open files, diagnostics, the settings form or
  the object editor reuse the hub window (the editors restore the hub
  buffer on `q`, `q` in the hub closes its tab) instead of splitting the
  screen; buffer-scoped winbars follow buffer changes in the window.
- `:Wc3SettingsForm` form buffer and inline editing in the settings
  form / object field editor (anchored input and choice popups,
  `ui.input_at` / `ui.choice_at`); object editor shows an aligned
  table, header, footer key hints and double-click editing.
- Theme-aware UI helpers (`ui.lua`): highlight groups derived from the
  colorscheme, icons/type glyphs, foldable sections and nested nodes,
  transient menus, open kinds, winbars and refresh bus; `NeowarFile`,
  `NeowarStatus`, `NeowarBuildDone`, `NeowarTestStarted`,
  `NeowarTestDone`, `NeowarSettingsChanged`, `NeowarUiRefresh` events
  and `neowar.ui`/`.hub`/`.settings`/`.events` API; `status()` adds
  `test_running`, `last_build_result` and `last_test_result`; exact
  file-buffer lookups (`util.buf_for_file`) so UI URIs containing a path
  never shadow the file's own buffer.
- Shared UI layer (`lua/neowar/ui.lua`): open kinds (tab/splits/float/
  replace/auto), foldable sections with cursor-kept re-renders, per-line
  actions and highlights, transient action menus, winbar title/hints,
  and a refresh bus; `:Wc3Hub [project]` dashboard buffer with Project /
  Map / Builds & Test / Diagnostics / Settings / Objects / Projects
  sections, live counts, build/test/project/map/objects menus, auto
  refresh on events, workspace project switching and the object field
  editor opened in the hub's window; `:Wc3SettingsForm [project]` settings
  form buffer with `project_write` validation, builds/game/test build
  actions; public `User` events (`NeowarFile`, `NeowarStatus`,
  `NeowarBuildDone`, `NeowarTestStarted`, `NeowarTestDone`,
  `NeowarSettingsChanged`, `NeowarUiRefresh`) and `neowar.ui`/`.hub`/
  `.settings`/`.events` API; `status()` adds `test_running`,
  `last_build_result` and `last_test_result`; `config.hub.kind` and
  `keymaps.hub`/`settings_form`; exact file-buffer lookups
  (`util.buf_for_file`) so UI URIs containing a path never shadow the
  file's own buffer.
- Initial implementation: pure-Lua Neovim plugin over `wc3 server`
  (binary protocol client, in-process LSP shim, binary-files-as-text
  buffers, `:Wc3*` commands, warraft.org declarations, `:Wc3BuildServer`).
- Phase 2 (buffer UIs): trigger editor (`:Wc3TriggerView`, tree + view,
  ops/dialogs, custom-script pieces, convert to custom text), SLK table
  (`:Wc3SlkTable`), game-files storage picker (`:Wc3Storage` over the
  `wc3 model` backend), Extract Triggers (`:Wc3ExtractTriggers`).
- Removed from the plans (no TUI form): World Editor / model viewer /
  console / Edit-UI webviews, DAP debugger, RMBG, model previews,
  WarRaft publish.
- `:Wc3StopBuild` stops a running build (or Test Map preparation).
- Optional `build_on_save`: rebuild the map after a project file is
  written (debounced; writes during a running build are skipped).
- `:Wc3ObjectBrowser` lists a project/map's objects by rawcode, name
  and kind and opens the picked one at its section; `:Wc3ObjectInfo`
  resolves rawcodes to names/kinds in a float; `:Wc3ObjectNew` adds a
  custom object (rawcode + base) to an object file;
  `:Wc3ObjectStandards` lists the game's standard objects by kind
  (info, or a changed copy in the project's object file).
- `:Wc3AiCondition` shows an AI condition's parsed phrase and
  validation errors for the `[condition]` at the cursor in a `.wai`.
- `:Wc3SaveAs` copies the current file (inside a map too) elsewhere.
- `:Wc3MergeMade`/`:Wc3MergeApply`/`:Wc3MergeDiscard`: a deprotected
  script's main/config beside the build's (marked where they match),
  and back into the file; a root's own `war3map.j` is moved into the
  project's code first.
- `:Wc3ImageGridCut` cuts a picture sheet into cells (guessed or
  typed grid) in `<stem>_cells/` beside it.
- `:Wc3StopTestMap` stops the running Test Map game.
- `:Wc3RevealFolder` opens the current file's folder in the OS file
  manager.
- Optional `build_on_external_change`: rebuild the map when a project
  file changes on disk outside Neovim.
- Command-line completion: standard kinds for `:Wc3ObjectStandards`,
  project rawcodes for `:Wc3ObjectBrowser`/`:Wc3ObjectInfo`.
- `.vj` files read as JASS (vJASS has no extension upstream; maps and
  toolchains use this one).
- AI editor (`:Wc3AiEditor`): the `.wai` text form's sections as a
  view, with condition menus over the server's `AiCondition` ops
  (phrase/problems, parameter choices, edits, catalog, insert/replace),
  section add/delete/move/copy/paste, field edits, and `:Wc3AiScript`
  exporting the AI's `.ai` script.
- Object field editor (`:Wc3ObjectEditor`): one object's `key=value`
  fields as a side buffer, edited into the object file's text (value
  edit, add with the server's completions, delete, rawcode rename).
- WC3 images (`.blp`/`.dds`/`.tga`) open as an info page (format,
  size, mips, commands) instead of binary garbage; `image_page` turns
  it off, `:Wc3PreviewImage` still shows the picture.
- Pickers and menus: `:Wc3Pick` lists every registered `:Wc3*` command
  with its description (Telescope search, Enter runs it);
  `:Wc3ProjectSettings` edits project settings one key at a time
  (validated by `wc3 tool project_write`; sections in `wc3.local.bni`
  are edited there), with `Add build…`, `Remove build…`,
  `Choose test build…` (`[test] build=`), file/dir completion on path
  fields and `project_write` warnings shown after saving;
  `:Wc3TriggerSearch` searches `.trg` files and the map's
  `war3map.wtg` triggers/variables and opens the picked trigger in
  `:Wc3TriggerView`; `:Wc3TakeCodeOut` runs `wct_extract` with a toggle
  picker over the custom script/custom-text triggers.
- Object tools: `:Wc3ObjectDiff [rawcode] [kind]` shows an object's
  changed fields against the game's standard values (`wc3 tool
  obj_values`, current vs standard); `:Wc3ObjectFind [kind] [query]`
  searches standard and map objects by name or field condition (`wc3
  tool obj_find`, e.g. `HP > 1000`, `Cool contains Fire`) and opens a
  map section when there is one.
- `:Wc3MapFiles` previews text map files' contents (binary files report
  their size), and has in-picker actions New file…, Import file…,
  Rename file… and Delete file… (plus Enter opens a file); actions
  refresh the picker or open the new/imported file.
- `:Wc3ToggleBuildOnSave` / `:Wc3ToggleWatch` toggle `build_on_save` and
  `build_on_external_change` at runtime; `status()` reports both and
  `statusline()` shows `save` / `watch` indicators (and works when the
  server is off if a toggle is on).
- `:Wc3Help` shows a contextual cheatsheet for the current buffer
  (trigger/AI/object/SLK editor keys, code/project/map commands and any
  described buffer-local mappings).
- `:Wc3Grep [options] [query]` searches the project's text files (code,
  `.trg`, `.wts`, `.bni`, map root text; skips hidden dirs, `build/`,
  `.wc3/`, `ujapi/`) and the text members of map-root `.w3x`/`.w3m`
  archives (`war3map.j`, `war3map.wts`, `Scripts\...`), with context
  preview and jump to the match; loaded buffers' unsaved edits are
  searched. Options: `--regex` (Vim regex), `--ext=j,trg` (extension
  filter), `--no-archives` (disk files only).
- `:Wc3Wts [map-or-wts] [query]` lists a map's `war3map.wts` strings
  (`wc3 tool wts_list`) with number, comment/origin and text preview, and
  opens the `.wts` at the picked string's `STRING` line. Its `Edit a
  string (wts_set)…` action loads the full text (`wts_get`) into a small
  editor buffer: `:w` saves through `wts_set`, `q` cancels.
- `:Wc3Diagnostics [errors|warnings|all] [--all-projects]` lists the
  server's diagnostics for the current project (or all projects) with a
  picker row toggling the scope (also `--all-projects`), a source
  preview, quickfix entries, fix rows and `Apply all fixable fixes`
  editing the affected buffers unsaved (`:wa` saves).
- UjAPI-aware preflight and game check: `:Wc3Preflight` adds a
  UjAPI/AngelScript step (configuration mismatches, UjAPI files, missing
  `#include`, stray `.as` files, `[as] natives=` lookup through
  `game_find`); `:Wc3GameCheck` and the game picker mark folders with
  UjAPI files.
- AngelScript/Zinc/Lua quick fixes: `:Wc3QuickFix` lists the file's
  `QUERY.ACTIONS` quick fixes with edit preview, `:Wc3QuickFix!` applies
  all non-overlapping ones; `:Wc3Fix` on those languages opens the same
  picker (JASS keeps whole-file Fix).
- AngelScript API: `:Wc3AsApi [query]` lists the add-on types and
  UjAPI functions registered for AngelScript (string, array, dictionary,
  table, any, datetime, ref, weakref, grid, math, `Jass::`, print,
  FourCC, yield, createThread, std::...) with docs and insertion.
  `:Wc3Natives` inserts `Jass::Name` in `.as` buffers and with `--as`.
- AngelScript includes: `:Wc3AsIncludes [file|--project]` resolves each
  `#include` like a build (beside the file, sources/map roots), marks
  missing ones and lists project `.as` files as entry/included/stray.
- AngelScript/UjAPI projects: `:Wc3NewAngelScriptProject [folder]`
  creates a project with `script=as`, `[test] ujapi=1` and
  `src/war3map.as`; `:Wc3SwitchToAngelScript [project]` switches an
  existing project's builds/tests and creates `war3map.as` when missing.
- UjAPI/AngelScript status: `:Wc3Ujapi [project]` reports the resolved
  UjAPI folder (`config.ujapi`, `$WC3_UJAPI`, `<plugin>/ujapi`,
  `~/.wc3/ujapi`), required files, project `script=as`/`ujapi`/natives
  and `.as` entry files with warnings; `:Wc3UjapiInstall [folder]` copies
  the UjAPI files to `~/.wc3/ujapi`. `:checkhealth`, `:Wc3ProjectInfo`
  and `:Wc3Status` show it too; `config.ujapi` selects a folder.
- Pre-test check: `:Wc3Preflight [--no-build] [--build=name]
  [--errors]` runs the build, `code_check`, `obj_check` (on map object
  files from directory or archive roots), `slk_lint` (project `.slk` files)
  and `game_missing`, writing all issues to one `WC3 Preflight`
  quickfix list and showing a per-step report float.
- Asset audit: `:Wc3MissingAssets` (alias `:Wc3AssetAudit`) runs
  `game_missing`, puts missing models/textures/sounds into quickfix and
  a picker (Enter copies the missing path).
- Image/icon tools: `:Wc3ImageEdit` (interactive trim/square/pow2/
  rotate/flip/resize/crop builder over `image_edit`), `:Wc3IconSets`
  (sets, parameters, variants, issues; copies the set name) and
  `:Wc3IconPreview` (renders icon variants through `wc3 mcp` into
  `.wc3/icons/<name>/` and opens a picked variant).
- Map images and derived files: `:Wc3MapImage terrain|pathing` renders
  `w3e_image`/`wpm_image` through `wc3 mcp` (keeping the picture bytes
  the CLI drops), writes PNGs to `.wc3/images/` and opens them;
  `:Wc3MapDerive` regenerates pathing, minimap, icons and shadows.
- Editor catalogs: `:Wc3TriggerFunctions` (World Editor trigger
  functions, inserts the ready line), `:Wc3TriggerTypes` (types and
  presets, inserts preset code) and `:Wc3Natives` (JASS
  natives/functions/globals, inserts the name), with detail previews.
- Map metadata pickers: `:Wc3Regions`, `:Wc3Cameras`, `:Wc3Sounds`,
  `:Wc3Imports` and `:Wc3MinimapIcons` list the map's metadata files
  with previews and open the decoded file at the picked section/line.
- Placed things pickers: `:Wc3Units` and `:Wc3Doodads` list a map's
  units/start locations and doodads via `doo_list` (game names, owner,
  position, hp/flags preview; `--id=`, `--player=`, `--rect=`,
  `--limit=`, `--map=` and a text query) and open the decoded
  `war3mapUnits.doo` / `war3map.doo` at the picked section.
- Telescope file previews: binary-as-text WC3 files (`.doo`, `.w3i`,
  `.w3r`, `.w3u`, `.wts`, models ...) are decoded through the server's
  `Objects` request and `.bni` files use the plugin's `bni`
  filetype/syntax, instead of showing raw binary bytes or INI.
- LSP code actions: `:Wc3CodeActions` (range-capable) picks the quick
  fixes and refactorings available at the cursor/selection, previews
  edits and diagnostics, and applies the workspace edit or runs the
  client command on Enter.
- LSP navigation: `:Wc3Symbols [workspace] [query]` picks the current
  file's document symbols or the project's workspace symbols (kind,
  parent and source preview; Enter jumps to the symbol/file).
- Test Map: `:Wc3TestMap [build]` accepts a build name (completion;
  `:Wc3TestMapLast` repeats the same build); on build failure or game
  failure the log is parsed into quickfix automatically (errors/warnings
  count in the error notice); logs are archived under
  `.wc3/test-map-logs/` and `:Wc3TestLog history` picks older runs.
- Game logs and agent tools: `:Wc3TestMap` saves the full output to
  `.wc3/test-map.log` (build failures too); `:Wc3TestLog` opens it with
  `wclog` highlighting and quickfix source locations; `:Wc3JassState`
  builds then shows `jass_state` JSON (accepts `players=`, `chat=`,
  `spells=`; saves `.wc3/jass-state.json` and previous build map);
  `:Wc3JassStateDiff` compares the current build with the previous build
  (or given previous path); `:Wc3JassStateCompare` compares VM state
  with a game-recorded state (`with_recorded`); `:Wc3GamePlay` runs a
  `.scenario` through `game_play`, writing `.wc3/play/result.md` and
  archiving each run in `.wc3/play/<timestamp>/`; scenario step errors
  fill quickfix and jump to the scenario line; `:Wc3NewScenario` creates
  a `.scenario` template, `:Wc3GamePlayLast` replays the last one.
- Tests: `spec_commands.lua` for the one-shot `:Wc3*` commands, and a
  working `NEOWAR_TEST_BUILD=1` fixture (`wc3 mcp map_new` makes the
  fixture's map files; a game folder is required).
- Fixes found by the new specs: `:Wc3Hex` write-back now reverses the
  displayed dump (`xxd -r`; `-p` read the offset column as bytes and
  corrupted the file); a relative `bin`/`cli_bin` is absolutized so
  project-cwd CLI runs resolve it; `wc3 settings` test-section nulls
  are normalized (`vim.NIL`), so `:Wc3ChooseGame` accepts a recognised
  game folder even when wc3-run is missing and `:Wc3ProjectInfo`
  shows no userdata fields; the build error count; `syntax/txt2.vim`
  unmatched pattern group.
