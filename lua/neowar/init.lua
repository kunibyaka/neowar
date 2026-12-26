-- neowar: Warcraft III map development in Neovim, over the same
-- `wc3` binary and project model as WarRaft's VS Code extension
-- (WarRaft/wc3-rs). Language logic lives in `wc3 server`; this plugin
-- is its Neovim shell: filetypes, binary-files-as-text buffers, an
-- in-process LSP translator, and `:Wc3*` commands.

local M = {}

local attached = {}

local function attach(buf)
  if attached[buf] then return end
  if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  if vim.b[buf].neowar_read_error or vim.b[buf].neowar_map_page then return end
  if vim.b[buf].neowar_preview then return end
  local ft = vim.bo[buf].filetype
  if not require('neowar.lang').supported(ft) then return end
  attached[buf] = true
  require('neowar.lsp').start_client(buf)
end

local function register_commands()
  local commands = require('neowar.commands')
  local function cmd(name, fn, opts)
    opts = opts or {}
    if not opts.desc then opts.desc = 'neowar: ' .. name end
    vim.api.nvim_create_user_command(name, fn, opts)
  end
  local function path_arg(a)
    return a and a.args ~= '' and { path = vim.fn.expand(a.args) } or nil
  end
  local function first_arg(a)
    return a and a.fargs and a.fargs[1] or nil
  end

  cmd('Wc3Build', function(a) commands.build(nil, a.args ~= '' and a.args or nil) end,
    { nargs = '?', complete = function(lead) return require('neowar.commands').complete_build(lead) end,
      desc = 'neowar: build the map ([name])' })
  cmd('Wc3BuildLast', function() require('neowar.commands').build_last() end,
    { desc = 'neowar: rebuild the last build target' })
  cmd('Wc3StopBuild', function() commands.stop_build() end,
    { desc = 'neowar: stop the running build' })
  cmd('Wc3ToggleBuildOnSave', function() commands.toggle_build_on_save() end,
    { desc = 'neowar: toggle rebuilding the map on file save' })
  cmd('Wc3ToggleWatch', function() commands.toggle_watch_build() end,
    { desc = 'neowar: toggle rebuilding the map on external file changes' })
  cmd('Wc3TestMap', function(a) commands.test_map(nil, first_arg(a)) end,
    { nargs = '?', complete = function(arglead) return require('neowar.commands').complete_build(arglead) end,
      desc = 'neowar: build and run the map in the game ([build])' })
  cmd('Wc3TestMapLast', function() commands.test_map_last() end,
    { desc = 'neowar: run the last tested map again' })
  cmd('Wc3TestLog', function(a) commands.test_log(a.fargs) end,
    { nargs = '*', complete = 'file', desc = "neowar: open the last Test Map game's log (errors|warnings|history|path)" })
  cmd('Wc3Diagnostics', function(a) commands.diagnostics(a.fargs) end,
    { nargs = '*', complete = function(lead)
      return vim.tbl_filter(function(w) return w:find(lead, 1, true) == 1 end, { 'errors', 'warnings', 'all' })
    end, desc = 'neowar: project diagnostics picker + quickfix (errors|warnings|all)' })
  cmd('Wc3Wts', function(a) commands.wts(a.fargs) end,
    { nargs = '*', complete = 'file', desc = 'neowar: pick a war3map.wts string (path/map, query)' })
  cmd('Wc3Grep', function(a) commands.grep(a.args ~= '' and a.args or nil) end,
    { nargs = '*', desc = 'neowar: search project text files (code, .trg, .wts, ...)' })
  cmd('Wc3TriggerFunctions', function(a) commands.trigger_functions(a.fargs) end,
    { nargs = '*', desc = 'neowar: World Editor trigger functions picker (insert ready line)' })
  cmd('Wc3TriggerTypes', function(a) commands.trigger_types(a.fargs) end,
    { nargs = '*', desc = 'neowar: World Editor trigger types and presets picker' })
  cmd('Wc3Natives', function(a) commands.natives(a.fargs) end,
    { nargs = '*', desc = 'neowar: JASS natives/functions/globals picker (common.j, Blizzard.j, ...)' })
  cmd('Wc3Symbols', function(a) commands.symbols(a.fargs) end,
    { nargs = '*', desc = 'neowar: document/workspace symbols picker (workspace [query])' })
  cmd('Wc3CodeActions', function(a)
    commands.code_actions({ range = a.range, line1 = a.line1, line2 = a.line2 })
  end, { nargs = 0, range = true, desc = 'neowar: LSP code actions (fixes/refactorings) picker' })
  cmd('Wc3Help', function() commands.help() end,
    { desc = 'neowar: contextual commands and keys for this buffer' })
  cmd('Wc3JassState', function(a) commands.jass_state(a.fargs) end,
    { nargs = '*', desc = "neowar: run the map's script without the game (wc3 tool jass_state; [seconds] [players=...] [chat=...] [spells=...])" })
  cmd('Wc3JassStateDiff', function(a) commands.jass_state_diff(a.fargs) end,
    { nargs = '*', complete = 'file', desc = "neowar: compare the map's script state with the last saved build (or a map/script/state)" })
  cmd('Wc3JassStateCompare', function(a) commands.jass_state_compare(a.fargs) end,
    { nargs = '*', complete = 'file', desc = "neowar: compare VM script state with a game-recorded state.json" })
  cmd('Wc3GamePlay', function(a) commands.game_play(a.args ~= '' and a.args or nil) end,
    { nargs = '?', complete = 'file', desc = 'neowar: play a .scenario in the game out of sight (wc3 tool game_play)' })
  cmd('Wc3GamePlayLast', function() commands.game_play_last() end,
    { desc = 'neowar: replay the last scenario' })
  cmd('Wc3NewScenario', function(a) commands.new_scenario(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: create a .scenario template (or open it)' })
  cmd('Wc3TakeCodeOut', function(a) commands.take_code_out(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = "neowar: take a map's trigger code into the project's files" })
  cmd('Wc3TriggerSearch', function(a) commands.trigger_search(a.args ~= '' and a.args or nil) end,
    { nargs = '*', desc = 'neowar: search triggers and variables in the project' })
  cmd('Wc3StopTestMap', function() commands.stop_test_map() end,
    { desc = 'neowar: stop the running Test Map game' })
  cmd('Wc3Hub', function(a) commands.hub(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: the WC3 hub (project status, actions, settings, object editor)' })
  cmd('Wc3SettingsForm', function(a) commands.settings_form(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = "neowar: edit the project's settings as a form buffer" })
  cmd('Wc3ProjectInfo', function(a) commands.project_info(first_arg(a)) end,
    { nargs = '?', desc = 'neowar: project settings and Test Map state' })
  cmd('Wc3ProjectSettings', function(a) commands.project_settings(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: edit the project\'s settings (wc3.bni / wc3.local.bni)' })
  cmd('Wc3OpenProject', function(a) require('neowar.commands').open_project(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: open the project wc3.bni' })
  cmd('Wc3ProjectRoot', function(a) require('neowar.commands').project_root(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: show the project root' })
  cmd('Wc3CdProject', function(a) require('neowar.commands').cd_project(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: cd to the project root' })
  cmd('Wc3AllSettings', function(a) commands.all_settings(first_arg(a)) end,
    { nargs = '?', desc = 'neowar: wc3.bni with every setting (read-only)' })
  cmd('Wc3ChooseGame', function(a) commands.choose_game(first_arg(a)) end,
    { nargs = '?', desc = "neowar: choose the project's game folder" })
  cmd('Wc3Fix', function() commands.fix() end, { desc = 'neowar: Fix (what has one meaning; AS/Zinc/Lua quick fixes)' })
  cmd('Wc3QuickFix', function(a)
    commands.quickfix({ bang = a.bang, all = a.bang, buf = vim.api.nvim_get_current_buf() })
  end, { bang = true, desc = 'neowar: AS/Zinc/Lua quick fixes picker (! applies all)' })
  cmd('Wc3ExpandMacros', function() commands.expand_macros() end,
    { desc = 'neowar: the file as its textmacros make it' })
  cmd('Wc3ShowJass', function() commands.show_jass() end, { desc = "neowar: a trigger as JASS" })
  cmd('Wc3ShowLua', function() commands.show_lua() end, { desc = "neowar: a trigger as Lua" })
  cmd('Wc3ShowAngelScript', function() commands.show_angelscript() end,
    { desc = 'neowar: a trigger as AngelScript' })
  cmd('Wc3Split', function() commands.split() end, { desc = 'neowar: split a .j into files' })
  cmd('Wc3ModelConvert', function() commands.model_convert() end,
    { desc = 'neowar: convert a model MDX <-> MDL' })
  cmd('Wc3ImageConvert', function(a)
    local format, quality, files = nil, nil, {}
    for _, f in ipairs(a.fargs) do
      if f:match('^quality=%d+$') then
        quality = tonumber(f:sub(9))
      elseif not format and (f == 'blp' or f == 'png' or f == 'jpg' or f == 'jpeg' or f == 'tga') then
        format = f == 'jpeg' and 'jpg' or f
      else
        files[#files + 1] = f
      end
    end
    commands.image_convert({ format = format, quality = quality, files = files })
  end, { nargs = '*', complete = 'file', desc = 'neowar: convert images to BLP/PNG/JPEG/TGA' })
  cmd('Wc3ImageInfo', function() commands.image_info() end, { desc = 'neowar: image format/mips info' })
  cmd('Wc3PreviewImage', function() commands.preview_image() end, { desc = 'neowar: preview the image' })
  cmd('Wc3ImageEdit', function(a) commands.image_edit(a.fargs) end,
    { nargs = '*', complete = 'file', desc = 'neowar: edit an image interactively (trim/square/pow2/rotate/flip/resize/crop)' })
  cmd('Wc3IconSets', function(a) commands.icon_sets(a.fargs) end,
    { nargs = '*', desc = 'neowar: project icon sets, parameters and variants (icon_sets)' })
  cmd('Wc3IconPreview', function(a) commands.icon_preview(a.fargs) end,
    { nargs = '*', complete = 'file', desc = 'neowar: render an image as icon variants (icon_preview)' })
  cmd('Wc3ImageGridCut', function(a) commands.grid_cut(a.fargs) end,
    { nargs = '*', complete = 'file', desc = 'neowar: cut a picture sheet into cells' })
  cmd('Wc3Hex', function(a) commands.hex(path_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: open a file in a hex buffer (xxd)' })
  cmd('Wc3SaveAs', function(a) commands.save_as(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: copy this file elsewhere' })
  cmd('Wc3RevealFolder', function(a) commands.reveal_folder(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = "neowar: open the file's folder in the OS file manager" })
  cmd('Wc3NewProject', function(a) commands.new_project(path_arg(a)) end,
    { nargs = '?', complete = 'dir', desc = 'neowar: new project in a folder' })
  cmd('Wc3NewAngelScriptProject', function(a) commands.new_angel_script_project(path_arg(a)) end,
    { nargs = '?', complete = 'dir', desc = 'neowar: new AngelScript/UjAPI project (script=as, ujapi=1, war3map.as)' })
  cmd('Wc3SwitchToAngelScript', function(a) commands.switch_to_angel_script(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: switch a project to AngelScript/UjAPI (script=as, ujapi=1)' })
  cmd('Wc3NewProjectFromMap', function(a) commands.new_project_from_map(path_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: new project from a .w3x/.w3m' })
  cmd('Wc3AsIncludes', function(a) commands.as_includes(a.fargs) end,
    { nargs = '*', complete = 'file', desc = 'neowar: AngelScript #include graph and composition picker' })
  cmd('Wc3AsApi', function(a) commands.as_api(a.fargs) end,
    { nargs = '*', desc = 'neowar: AngelScript/UjAPI API reference picker (types, add-ons, UjAPI functions)' })
  cmd('Wc3Ujapi', function(a) commands.ujapi(a.fargs) end,
    { nargs = '*', desc = 'neowar: UjAPI and AngelScript project status (folder/files/warnings)' })
  cmd('Wc3UjapiInstall', function(a) commands.ujapi_install(a.fargs) end,
    { nargs = '*', complete = 'dir', desc = 'neowar: copy UjAPI files to ~/.wc3/ujapi' })
  cmd('Wc3Preflight', function(a) commands.preflight(a.fargs) end,
    { nargs = '*', desc = 'neowar: pre-test check (build, code, objects, SLK, missing assets) into one quickfix' })
  cmd('Wc3MissingAssets', function(a) commands.missing_assets(a.fargs) end,
    { nargs = '*', desc = 'neowar: missing asset audit (game_missing) into quickfix and picker' })
  cmd('Wc3AssetAudit', function(a) commands.asset_audit(a.fargs) end,
    { nargs = '*', desc = 'neowar: alias for :Wc3MissingAssets' })
  cmd('Wc3MapImage', function(a) commands.map_image(a.fargs) end,
    { nargs = '*', desc = 'neowar: render a map terrain/pathing PNG (w3e_image / wpm_image)' })
  cmd('Wc3MapDerive', function(a) commands.map_derive(a.fargs) end,
    { nargs = '*', desc = 'neowar: regenerate pathing, minimap, icons and shadows (map_derive)' })
  cmd('Wc3MapInfo', function(a) commands.map_info(path_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: a map\'s info' })
  cmd('Wc3MapRestoreNames', function(a)
    commands.map_restore_names({ path = path_arg(a) and path_arg(a).path, deep = a.bang })
  end, { nargs = '?', bang = true, complete = 'file', desc = 'neowar: restore a map\'s (listfile) names' })
  cmd('Wc3MapToFolder', function(a) commands.map_to_folder(path_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: convert a map to a folder project' })
  cmd('Wc3MapFiles', function(a) commands.map_files(path_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: list and open a map\'s files' })
  cmd('Wc3Units', function(a) commands.units(a.fargs) end,
    { nargs = '*', desc = 'neowar: placed units picker (war3mapUnits.doo; filters/query)' })
  cmd('Wc3Doodads', function(a) commands.doodads(a.fargs) end,
    { nargs = '*', desc = 'neowar: placed doodads picker (war3map.doo; filters/query)' })
  cmd('Wc3Regions', function(a) commands.regions(a.fargs) end,
    { nargs = '*', desc = 'neowar: map regions picker (war3map.w3r; query)' })
  cmd('Wc3Cameras', function(a) commands.cameras(a.fargs) end,
    { nargs = '*', desc = 'neowar: map cameras picker (war3map.w3c; query)' })
  cmd('Wc3Sounds', function(a) commands.sounds(a.fargs) end,
    { nargs = '*', desc = 'neowar: map sounds picker (war3map.w3s; query)' })
  cmd('Wc3Imports', function(a) commands.imports(a.fargs) end,
    { nargs = '*', desc = 'neowar: map imports picker (war3map.imp; query)' })
  cmd('Wc3MinimapIcons', function(a) commands.minimap_icons(a.fargs) end,
    { nargs = '*', desc = 'neowar: minimap icons picker (war3map.mmp; query)' })
  cmd('Wc3MapNewFile', function(a) commands.map_new_file(a.args ~= '' and a.args or nil) end,
    { nargs = '?', desc = 'neowar: create a new file inside a map' })
  cmd('Wc3MapRenameFile', function(a) commands.map_rename_file(a.args ~= '' and a.args or nil) end,
    { nargs = '?', desc = 'neowar: rename a file inside a map' })
  cmd('Wc3MapDeleteFile', function(a) commands.map_delete_file(a.args ~= '' and a.args or nil) end,
    { nargs = '?', desc = 'neowar: delete a file inside a map' })

  cmd('Wc3MapImportFile', function(a) commands.map_import_file(a.args ~= '' and a.args or nil) end,
    { nargs = '?', complete = 'file', desc = 'neowar: import a local file into a map' })
  cmd('Wc3Maps', function() commands.maps() end, { desc = 'neowar: projects and maps under here' })
  cmd('Wc3PickProject', function() require('neowar.picker').open_project() end,
    { desc = 'neowar: pick and open a wc3.bni project' })
  cmd('Wc3PickBuild', function() require('neowar.picker').build() end,
    { desc = 'neowar: pick a build target and build' })
  cmd('Wc3PickMap', function() require('neowar.picker').maps_picker() end,
    { desc = 'neowar: pick and open a map file' })
  cmd('Wc3Pick', function() require('neowar.picker').pick() end,
    { desc = 'neowar: pick a WC3 project/build/map/object' })
  cmd('Wc3PickObject', function() require('neowar.picker').object_codes() end,
    { desc = 'neowar: pick an object rawcode from project' })
  cmd('Wc3AssetPlan', function(a) commands.asset_plan(path_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: what publishing an asset uploads' })
  cmd('Wc3DeclarationsCheck', function() commands.declarations_check() end,
    { desc = "neowar: check the game's declarations at warraft.org" })
  cmd('Wc3ServerLog', function() commands.server_log() end, { desc = 'neowar: the server\'s log' })
  cmd('Wc3ServerStatus', function() commands.server_status() end, { desc = 'neowar: what the server is busy with' })
  cmd('Wc3Status', function() commands.status() end, { desc = 'neowar: plugin/server/build status' })
  cmd('Wc3RestartServer', function() commands.restart_server() end, { desc = 'neowar: restart wc3 server' })
  cmd('Wc3RootsChanged', function() commands.roots_changed() end, { desc = 'neowar: re-send the workspace roots' })
  cmd('Wc3BuildServer', function(a) commands.build_server(path_arg(a)) end,
    { nargs = '?', complete = 'dir', desc = 'neowar: build wc3 from source (aarch64)' })
  cmd('Wc3McpConfig', function() commands.mcp_config() end, { desc = 'neowar: .mcp.json for `wc3 mcp`' })
  cmd('Wc3ObjectBrowser', function(a) commands.object_browser(first_arg(a)) end,
    { nargs = '?', desc = "neowar: objects of the project/map (open one)",
      complete = function(a) return require('neowar.objbrowser').complete_rawcode(a) end })
  cmd('Wc3ObjectDiff', function(a) commands.object_diff(a.fargs) end,
    { nargs = '*', complete = function(lead) return require('neowar.objbrowser').complete_rawcode(lead) end,
      desc = "neowar: changed fields of an object vs the game's standard" })
  cmd('Wc3ObjectFind', function(a) commands.object_find(a.fargs) end,
    { nargs = '*', desc = 'neowar: find standard/map objects by name or field condition' })
  cmd('Wc3ObjectInfo', function(a) commands.object_info(a.fargs) end,
    { nargs = '*', desc = 'neowar: rawcodes resolved to names/kinds',
      complete = function(a) return require('neowar.objbrowser').complete_rawcode(a) end })
  cmd('Wc3ObjectNew', function(a) commands.object_new(first_arg(a)) end,
    { nargs = '?', desc = 'neowar: add a custom object (rawcode + base)' })
  cmd('Wc3ObjectStandards', function(a) commands.object_standards(first_arg(a)) end,
    { nargs = '?', desc = "neowar: the game's standard objects (info / changed copy)",
      complete = function(a) return require('neowar.objbrowser').complete_kind(a) end })
  cmd('Wc3ObjectEditor', function(a) commands.object_editor(nil, first_arg(a)) end,
    { nargs = '?', desc = 'neowar: object fields of the current object file (edit)',
      complete = function(a) return require('neowar.objbrowser').complete_rawcode(a) end })
  cmd('Wc3ObjectDelete', function(a) commands.object_delete(a.args ~= '' and a.args or nil) end,
    { nargs = '?', desc = 'neowar: delete object section in current object file',
      complete = function(a) return require('neowar.objbrowser').complete_rawcode(a) end })
  cmd('Wc3ObjectDuplicate', function(a) commands.object_duplicate(a.args ~= '' and a.args or nil) end,
    { nargs = '?', desc = 'neowar: duplicate object section in current object file',
      complete = function(a) return require('neowar.objbrowser').complete_rawcode(a) end })

  cmd('Wc3ObjectRename', function(a) commands.object_rename(a.args ~= '' and a.args or nil) end,
    { nargs = '?', desc = 'neowar: rename object section in current object file',
      complete = function(a) return require('neowar.objbrowser').complete_rawcode(a) end })
  cmd('Wc3ObjectCopy', function(a) commands.object_copy(a.args ~= '' and a.args or nil) end,
    { nargs = '?', desc = 'neowar: copy object section from current object file',
      complete = function(a) return require('neowar.objbrowser').complete_rawcode(a) end })
  cmd('Wc3ObjectPaste', function(a) commands.object_paste(a.args ~= '' and a.args or nil) end,
    { nargs = '?', desc = 'neowar: paste copied object section into current object file' })
  cmd('Wc3ObjectRefs', function(a) commands.object_refs(a.args ~= '' and a.args or nil) end,
    { nargs = '?', desc = 'neowar: find rawcode references in project (quickfix)',
      complete = function(a) return require('neowar.objbrowser').complete_rawcode(a) end })
  cmd('Wc3ObjectRenameRefs', function(a) commands.object_rename_refs(a.fargs[1], a.fargs[2]) end,
    { nargs = '*', desc = 'neowar: rename rawcode references in project text files',
      complete = function(a) return require('neowar.objbrowser').complete_rawcode(a) end })
  cmd('Wc3AiCondition', function(a) commands.ai_condition(a.args ~= '' and a.args or nil) end,
    { nargs = '*', desc = "neowar: an AI condition parsed (name/phrase/errors)" })
  cmd('Wc3AiEditor', function(a) commands.ai_editor(path_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: the AI editor (view + condition menu)' })
  cmd('Wc3AiScript', function() commands.ai_script() end,
    { desc = 'neowar: export a .wai as its AI script (.ai)' })
  cmd('Wc3MergeMade', function(a) commands.merge_made(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = "neowar: a script's main/config beside the build's" })
  cmd('Wc3MergeApply', function() commands.merge_apply() end,
    { desc = "neowar: put the merge's main/config back into its file" })
  cmd('Wc3MergeDiscard', function() commands.merge_discard() end,
    { desc = 'neowar: close the merge without applying' })
  cmd('Wc3Txt2Preview', function() commands.txt2_preview() end,
    { desc = 'neowar: preview a .txt2 as HTML in the browser' })
  cmd('Wc3TriggerView', function(a) commands.trigger_view(path_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: the trigger editor (buffer UI)' })
  cmd('Wc3SlkTable', function(a) commands.slk_table(path_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: the SLK table (buffer UI)' })
  cmd('Wc3Storage', function(a) commands.storage(first_arg(a)) end,
    { nargs = '?', desc = "neowar: explore the game's files" })
  cmd('Wc3ExtractTriggers', function(a) commands.extract_triggers(path_arg(a)) end,
    { nargs = '?', complete = 'file', desc = 'neowar: extract a map\'s triggers into project files' })
  cmd('Wc3CustomPiece', function(a) commands.custom_piece(a.args ~= '' and { path = a.args } or nil) end,
    { nargs = '?', desc = 'neowar: open a trigger\'s custom-script piece (or header)' })
  cmd('Wc3ConvertCustomText', function() commands.convert_custom_text() end,
    { desc = 'neowar: convert the trigger to custom text' })
  cmd('Wc3RefactorMove', function(a)
    commands.refactor_move({ name = a.fargs[1], to = a.fargs[2] })
  end, { nargs = '*', desc = 'neowar: move a JASS declaration to another file' })
  cmd('Wc3RefactorExtractFunction', function(a)
    commands.refactor_extract_function({ name = a.fargs[1] })
  end, { nargs = '?', desc = 'neowar: extract selected JASS lines to a function' })
  cmd('Wc3RefactorExtractLocal', function(a)
    commands.refactor_extract_local({ name = a.fargs[1] })
  end, { nargs = '?', desc = 'neowar: extract a selected JASS expression to a local' })
  cmd('Wc3RefactorInline', function()
    commands.refactor_inline()
  end, { desc = 'neowar: inline a JASS local, call or function' })
  cmd('Wc3Transitions', function(a)
    commands.transitions({ name = a.fargs[1], language = a.fargs[2] })
  end, { nargs = '*', desc = 'neowar: pick a screen transition and insert its script' })
  cmd('Wc3TransitionsLast', function(a)
    commands.transitions_last({ language = a.fargs[1] })
  end, { nargs = '?', desc = 'neowar: insert the last screen transition (kept settings)' })
  cmd('Wc3GameCheck', function(a) commands.game_check(a.fargs) end,
    { nargs = '*', complete = 'file', desc = "neowar: check folders as the game's (wc3 game)" })
  cmd('Wc3AngelScript', function(a) commands.angelscript(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = "neowar: a map's own AngelScript (wc3 angelscript)" })
  cmd('Wc3CheckWE', function(a) commands.check_we(a.fargs) end,
    { nargs = '*', complete = 'file', desc = "neowar: our tools against World Editor's save (wc3 check-we)" })
  cmd('Wc3Assets', function(a) commands.assets(first_arg(a)) end,
    { nargs = '?', complete = 'file', desc = "neowar: download the project's assets.bni files (wc3 assets)" })
  cmd('Wc3AssetAdd', function(a) commands.asset_add(a.fargs) end,
    { nargs = '*', desc = "neowar: add a WarRaft asset to the project's map (wc3 asset-add)" })
  cmd('Wc3McpInstall', function(a) commands.mcp_install(a.fargs) end,
    { nargs = '*', complete = 'file', desc = 'neowar: install wc3 and write .mcp.json (wc3 install)' })
  cmd('Wc3Tool', function(a) commands.tool(a.fargs) end,
    { nargs = '*', desc = "neowar: run one of wc3 mcp's tools (wc3 tool)",
      complete = function(arglead, cmdline, cursorpos)
        return require('neowar.cli').complete_tool(arglead, cmdline, cursorpos)
      end })
  cmd('Wc3Run', function(a) commands.run(a.fargs) end,
    { nargs = '*', complete = 'dir', desc = "neowar: run Warcraft III 1.26a by wc3-run (wc3 run)" })
end

local done = false

--- @param user table|nil see `neowar.config`
function M.setup(user)
  local config = require('neowar.config')
  config.apply(user)
  if done then return M end
  done = true

  local lang = require('neowar.lang')
  lang.register_filetypes()
  require('neowar.lsp').wire()
  require('neowar.ui').setup()
  require('neowar.objects').register()
  require('neowar.commands').register_hex_autocmd()
  if config.get().build_on_save then
    require('neowar.commands').register_build_on_save()
  end
  if config.get().build_on_external_change then
    require('neowar.commands').register_watch_build()
  end
  register_commands()

  local group = vim.api.nvim_create_augroup('neowar', { clear = true })
  vim.api.nvim_create_autocmd({ 'BufReadPost', 'FileType' }, {
    group = group,
    callback = function(ev)
      lang.apply_commentstring(ev.buf)
      attach(ev.buf)
    end,
  })
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    callback = function(ev) attached[ev.buf] = nil end,
  })
  -- Workspace folders changed: re-send roots (the server reloads).
  local refresh = require('neowar.util').debounce(300, function()
    require('neowar.lsp').refresh_roots()
  end)
  vim.api.nvim_create_autocmd('DirChanged', { group = group, callback = refresh })
  -- Telescope is loaded lazily sometimes: wrap its file previewer just
  -- before the first picker opens (and the extension does it too).
  vim.api.nvim_create_autocmd('User', {
    group = group,
    pattern = 'TelescopeFindPre',
    callback = function()
      pcall(function() require('neowar.telescope_preview').install() end)
    end,
  })

  -- Attach buffers already open.
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      lang.apply_commentstring(buf)
      attach(buf)
    end
  end

  if not config.get().lazy then
    local ok, reason = require('neowar.server').ensure()
    if not ok then
      require('neowar.util').error('neowar: ' .. (reason or 'cannot start wc3 server'))
    end
  end
  return M
end

--- Status snapshot for statuslines/integrations.
function M.status()
  local srv = require('neowar.server')
  local cmd = require('neowar.commands')
  local cfg = require('neowar.config').get()
  local busy = srv.state.status or {}
  return {
    server = srv.is_running(),
    busy = busy,
    busy_count = #busy,
    building = cmd._building == true,
    test_running = cmd._test_job ~= nil,
    last_build = vim.deepcopy(cmd._last_build or {}),
    last_build_result = vim.deepcopy(cmd._last_build_result or {}),
    last_test_result = vim.deepcopy(cmd._last_test_result or {}),
    build_on_save = cfg.build_on_save == true,
    build_on_external_change = cfg.build_on_external_change == true,
  }
end

--- Compact statusline string (empty when server is not running).
function M.statusline()
  local st = M.status()
  if not st.server and not st.build_on_save and not st.build_on_external_change then return '' end
  local parts = { 'wc3' }
  if st.build_on_save then parts[#parts + 1] = 'save' end
  if st.build_on_external_change then parts[#parts + 1] = 'watch' end
  if st.building then parts[#parts + 1] = 'build' end
  if st.busy_count > 0 then parts[#parts + 1] = tostring(st.busy_count) .. ' busy' end
  return '[' .. table.concat(parts, ':') .. ']'
end

M.config = require('neowar.config')
M.lsp = require('neowar.lsp')
M.server = require('neowar.server')
M.commands = require('neowar.commands')
M.picker = require('neowar.picker')
M.ui = require('neowar.ui')
M.hub = require('neowar.hub')
M.settings = require('neowar.settings')
M.events = require('neowar.events')
M._attached = attached

return M
