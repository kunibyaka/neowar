-- The WC3 Hub (`:Wc3Hub [project]`): one dashboard buffer per project
-- (`wc3hub://<wc3.bni>`), magit/neogit-style foldable sections with
-- counts and actionable lines, transient action menus, a winbar with
-- key hints, and live refresh on the plugin's `User` events.
--
-- Sections: Project, Map, Builds & Test, Diagnostics, Settings,
-- Objects (the object field editor replaces the hub buffer in its
-- window and `q` returns to the hub) and Projects (workspace
-- switching when there are more). The hub is a single full-window
-- buffer in its own tab by default (neogit-style); actions that open a
-- view navigate in the same window and the settings form / object
-- editor restore the hub buffer on `q`.

local util = require('neowar.util')
local project = require('neowar.project')
local manifest = require('neowar.manifest')
local pick = require('neowar.pick')
local events = require('neowar.events')
local ui = require('neowar.ui')

local M = {}

local states = {} -- hub bufnr -> state
local listener_id = nil

local OBJECT_EXT = {
  w3a = true, w3b = true, w3d = true, w3h = true,
  w3q = true, w3t = true, w3u = true, w3o = true,
}

local function hub_key(name, default)
  return require('neowar.config').key('hub', name, default)
end

local function hub_kind()
  local cfg = require('neowar.config').get()
  return (cfg.hub and cfg.hub.kind) or 'tab'
end

local function short(text, max)
  text = tostring(text or ''):gsub('%s+', ' ')
  if #text > (max or 90) then text = text:sub(1, max or 90) .. '…' end
  return text
end

local function rel_path(st, path)
  if not path or path == '' then return '?' end
  local rel = project.relative(st.root, path)
  if rel:sub(1, 3) == '../' then return path end
  return rel ~= '' and rel or path
end

local function time_text(at)
  return at and os.date('%H:%M:%S', at) or ''
end

-- ------------------------------------------------------------ context

local function safe_manifests(root, limit)
  local ok, list = pcall(project.manifests, root, limit)
  if not ok or type(list) ~= 'table' then return {} end
  local out = {}
  for _, p in ipairs(list) do out[#out + 1] = vim.fs.normalize(p) end
  table.sort(out)
  return out
end

local function resolve_manifest(arg)
  if arg and arg ~= '' then
    local m = project.manifest_of(arg)
    if m then return m end
    if arg:match('wc3%.bni$') then
      local abs = vim.fn.fnamemodify(arg, ':p')
      if vim.uv.fs_stat(abs) then return vim.fs.normalize(abs) end
    end
    return nil
  end
  local m = project.manifest_of(nil)
  if m then return m end
  m = util.manifest_of(vim.uv.cwd())
  if m then return m end
  local all = safe_manifests(vim.uv.cwd(), 50)
  if #all == 1 then return all[1] end
  return nil
end

local function uri_for(manifest_path)
  return 'wc3hub://' .. (manifest_path or '-')
end

-- ------------------------------------------------------------ data

local function fetch_settings(st, force)
  if st.settings_pending then return end
  if st.settings ~= nil and not force then return end
  st.settings_pending = true
  project.settings_of(st.root, project.settings_text(st.manifest), function(settings, err)
    st.settings_pending = false
    st.settings = settings
    st.settings_err = err
    if vim.api.nvim_buf_is_valid(st.buf) then M.render(st, false) end
  end)
end

local function fetch_objects(st)
  if st.objects_loaded or st.objects_loading then return end
  st.objects_loading = true
  vim.schedule(function()
    if states[st.buf] ~= st or not vim.api.nvim_buf_is_valid(st.buf) then return end
    local ok, err = pcall(function()
      require('neowar.objbrowser').collect(st.manifest, function(items, cerr)
        st.objects_loading = false
        st.objects_loaded = true
        st.objects = items or {}
        st.objects_err = cerr
        if vim.api.nvim_buf_is_valid(st.buf) then M.render(st, false) end
      end)
    end)
    if not ok then
      st.objects_loading = false
      st.objects_loaded = true
      st.objects = {}
      st.objects_err = tostring(err)
      if vim.api.nvim_buf_is_valid(st.buf) then M.render(st, false) end
    end
  end)
end

local function workspace_projects(st)
  local root = vim.uv.cwd()
  if st.workspace and (os.time() - st.workspace.at) < 10 then
    local list = vim.deepcopy(st.workspace.list)
    if st.manifest then
      local seen = false
      for _, p in ipairs(list) do if p == st.manifest then seen = true end end
      if not seen then list[#list + 1] = st.manifest table.sort(list) end
    end
    return list
  end
  local list = safe_manifests(root, 50)
  if st.manifest then
    local seen = false
    for _, p in ipairs(list) do if p == st.manifest then seen = true end end
    if not seen then list[#list + 1] = st.manifest table.sort(list) end
  end
  st.workspace = { at = os.time(), list = list }
  return list
end

local function ujapi_info(st)
  if st.ujapi ~= nil then return st.ujapi end
  local ok, uj = pcall(require, 'neowar.ujapi')
  if not ok then
    st.ujapi = { info = nil, lines = { 'UjAPI: unavailable' } }
    return st.ujapi
  end
  local ok2, info = pcall(uj.inspect, st.manifest)
  if not ok2 then
    st.ujapi = { info = nil, lines = { 'UjAPI: ' .. tostring(info) } }
    return st.ujapi
  end
  local lines = {}
  if info then
    local parts = {}
    parts[#parts + 1] = info.found and (': ' .. tostring(info.found)) or ' not found'
    local p = info.project
    if p then
      if p.script_as then parts[#parts + 1] = 'script=as' end
      if p.ujapi then parts[#parts + 1] = 'ujapi=1' end
      if #p.as_files > 0 then parts[#parts + 1] = #p.as_files .. ' .as file(s)' end
    end
    lines[#lines + 1] = 'UjAPI' .. table.concat(parts, ' · ')
    for _, w in ipairs(info.warnings or {}) do lines[#lines + 1] = 'warning: ' .. tostring(w) end
  else
    lines[#lines + 1] = 'UjAPI: (no info)'
  end
  st.ujapi = { info = info, lines = lines }
  return st.ujapi
end

local function build_scripts(effective)
  local out = {}
  for _, sec in ipairs(manifest.parse(effective or '')) do
    if sec.name == 'build' then
      local name, script = '', 'j'
      for _, it in ipairs(sec.items or {}) do
        local k = tostring(it.key or ''):match('^%s*(.-)%s*$')
        if k == 'name' then name = manifest.unvalue(it.raw) end
        if k == 'script' then script = manifest.unvalue(it.raw) end
      end
      out[#out + 1] = (name ~= '' and name or '(default)') .. '=' .. (script ~= '' and script or 'j')
    end
  end
  if #out == 0 then out[1] = '(default)=j' end
  return out
end

local function map_root_list(st, effective)
  local roots = {}
  for _, raw in ipairs(manifest.get(effective or '', 'map', 'root')) do
    local v = manifest.unvalue(raw)
    if v ~= '' then
      local p = v
      if p:sub(1, 1) ~= '/' and not p:match('^%a:') then p = util.join(st.root, p) end
      roots[#roots + 1] = vim.fs.normalize(p)
    end
  end
  if #roots == 0 then roots[1] = vim.fs.normalize(util.join(st.root, 'root')) end
  return roots
end

--- Walking a folder root for its files (bounded; sorted).
local function list_files(root, limit)
  local out = {}
  local function walk(dir, rel, depth)
    if #out >= limit or depth > 6 then return end
    local handle = vim.uv.fs_scandir(dir)
    if not handle then return end
    local entries = {}
    while true do
      local name, typ = vim.uv.fs_scandir_next(handle)
      if not name then break end
      entries[#entries + 1] = { name = name, typ = typ }
    end
    table.sort(entries, function(a, b) return a.name < b.name end)
    for _, ent in ipairs(entries) do
      if #out >= limit then return end
      local full = util.join(dir, ent.name)
      local typ = ent.typ
      if typ == nil then
        local s = vim.uv.fs_stat(full)
        typ = s and (s.type == 'directory' and 'directory' or 'file') or nil
      end
      local relp = rel == '' and ent.name or (rel .. '/' .. ent.name)
      if typ == 'directory' then
        walk(full, relp, depth + 1)
      elseif typ == 'file' then
        out[#out + 1] = { name = relp, path = full }
      end
    end
  end
  walk(root, '', 0)
  return out
end

-- ------------------------------------------------------------ actions

local function switch_project(st, manifest_path)
  if not manifest_path or manifest_path == st.manifest then
    return
  end
  local win = vim.fn.bufwinid(st.buf)
  local nst = M.ensure_state(manifest_path)
  if win ~= -1 and vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_set_buf(win, nst.buf)
    vim.api.nvim_set_current_win(win)
  else
    ui.open_buf(nst.buf, hub_kind(), { reuse = true })
  end
  M.refresh(nst, true)
  return nst
end

local function pick_and_switch(st)
  local list = workspace_projects(st)
  if #list == 0 then
    return util.notify('WC3: no wc3.bni projects under ' .. tostring(vim.uv.cwd()),
      vim.log.levels.WARN)
  end
  local items = {}
  for _, p in ipairs(list) do
    items[#items + 1] = p
  end
  pick.select(items, {
    prompt = 'WC3: switch project',
    format_item = function(p)
      local mark = p == st.manifest and '● ' or '  '
      return mark .. util.basename(util.dirname(p)) .. '  —  ' .. p
    end,
    preview = function(p)
      local text = util.read_file(p) or ''
      local lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
      if #lines > 120 then
        lines = vim.list_slice(lines, 1, 120)
        lines[#lines + 1] = '…'
      end
      return lines
    end,
    preview_title = 'wc3.bni',
  }, function(picked)
    if picked then switch_project(st, picked) end
  end)
end

local function current_anchor(st)
  local win = vim.fn.bufwinid(st.buf)
  if win ~= -1 and vim.api.nvim_win_is_valid(win) then return win end
  return vim.api.nvim_get_current_win()
end

local function open_settings_form(st)
  return require('neowar.settings').open_form(st.manifest, {
    kind = 'replace', win = current_anchor(st),
  })
end

--- Open a file from a hub action in the hub's window (single-buffer
--- navigation; `<C-^>` returns to the hub, or `:Wc3Hub` reopens it).
local function open_path_from_hub(st, path)
  local win = current_anchor(st)
  vim.api.nvim_set_current_win(win)
  vim.cmd('edit ' .. vim.fn.fnameescape(path))
end

--- Open a diagnostic's source in the hub's window.
local function open_diag_from_hub(st, e)
  vim.api.nvim_set_current_win(current_anchor(st))
  require('neowar.diagnostics').open_entry(e)
end

local function open_object(st, item)
  if not item or not item.entry then return end
  local e = item.entry
  local code = item.code or e.code
  return require('neowar.objeditor').open_panel(
    { file = e.file, inner = e.inner }, code,
    { target_win = current_anchor(st) })
end

local function pick_object(st)
  if not st.objects_loaded then
    fetch_objects(st)
    return util.info('WC3: reading objects…')
  end
  if #st.objects == 0 then
    return util.notify('WC3: no objects in this project\'s map files.', vim.log.levels.WARN)
  end
  require('neowar.objbrowser').pick_items(st.objects, {
    prompt = 'WC3 Objects — edit in the panel:',
  }, function(item)
    open_object(st, item)
  end)
end

local function ensure_objects_and_pick(st)
  if st.objects_loaded then return pick_object(st) end
  if not st.objects_loading then fetch_objects(st) end
  local timer = vim.uv.new_timer()
  local tries = 0
  timer:start(50, 50, function()
    vim.schedule(function()
      tries = tries + 1
      if st.objects_loaded or tries > 300 or states[st.buf] ~= st then
        pcall(function() timer:stop() end)
        pcall(function() timer:close() end)
        if st.objects_loaded and vim.api.nvim_buf_is_valid(st.buf) then
          pick_object(st)
        elseif tries > 300 then
          util.notify('WC3: objects are still loading.', vim.log.levels.WARN)
        end
      end
    end)
  end)
end

-- ------------------------------------------------------------ menus

local function menu_defs(st, kind)
  local commands = require('neowar.commands')
  local items = {}
  local function add(key, label, desc, run)
    items[#items + 1] = { key = key, label = label, desc = desc, run = run }
  end
  if kind == 'build' then
    local effective = project.settings_text(st.manifest)
    local test_raw = manifest.get(effective, 'test', 'build')[1]
    local test_build = test_raw and manifest.unvalue(test_raw) or ''
    local last_test_manifest = commands._last_test or st.manifest
    local last_test_build = commands._last_test_build[last_test_manifest]
    local function run_test()
      commands.test_map(st.manifest, test_build ~= '' and test_build or nil)
    end
    add('b', 'Build', 'build the map (current ' .. (commands._last_build[st.manifest] or 'default') .. ')',
      function() commands.build(st.manifest) end)
    add('t', 'Test Map', 'build and run the game',
      run_test)
    add('T', 'Test last', 'rerun the last Test Map build',
      function()
        commands.test_map(last_test_manifest, last_test_build == '' and nil or last_test_build)
      end)
    add('l', 'Test log', ':Wc3TestLog', function() commands.test_log({}) end)
    add('h', 'Test log history…', ':Wc3TestLog history',
      function() commands.test_log({ 'history' }) end)
    add('e', 'Test log (errors)', ':Wc3TestLog errors',
      function() commands.test_log({ 'errors' }) end)
    add('j', 'JASS state VM…', ':Wc3JassState', function() commands.jass_state(nil) end)
    add('c', 'Preflight…', ':Wc3Preflight', function() commands.preflight({ st.manifest }) end)
    add('a', 'Missing assets…', ':Wc3MissingAssets',
      function() commands.missing_assets({ st.manifest }) end)
    add('s', 'Stop build', ':Wc3StopBuild', function() commands.stop_build() end)
    add('S', 'Stop Test Map', ':Wc3StopTestMap', function() commands.stop_test_map() end)
    add('o', 'Toggle build on save', '', function()
      commands.toggle_build_on_save()
      M.render(st, false)
    end)
    add('w', 'Toggle external-change build', '', function()
      commands.toggle_watch_build()
      M.render(st, false)
    end)
    return { title = 'WC3: Build & Test', items = items }
  elseif kind == 'project' then
    add('g', 'Choose game folder…', ':Wc3ChooseGame', function()
      project.choose_game(st.manifest, function(written)
        if written then M.refresh(st, true) end
      end)
    end)
    add('s', 'Settings form…', ':Wc3SettingsForm', function() open_settings_form(st) end)
    add('S', 'Project settings (picker)…', ':Wc3ProjectSettings',
      function() commands.project_settings(st.manifest) end)
    add('a', 'All settings…', ':Wc3AllSettings',
      function() commands.all_settings(st.manifest) end)
    add('b', 'Open wc3.bni', '', function()
      open_path_from_hub(st, st.manifest)
    end)
    add('i', 'Project info…', ':Wc3ProjectInfo',
      function() commands.project_info(st.manifest) end)
    add('u', 'UjAPI status…', ':Wc3Ujapi', function() commands.ujapi({ st.manifest }) end)
    add('p', 'Switch project…', '', function() pick_and_switch(st) end)
    add('n', 'New project…', ':Wc3NewProject', function() commands.new_project(nil) end)
    add('f', 'New project from map…', ':Wc3NewProjectFromMap',
      function() commands.new_project_from_map(nil) end)
    return { title = 'WC3: Project', items = items }
  elseif kind == 'map' then
    add('f', 'Map files…', ':Wc3MapFiles', function() commands.map_files(nil) end)
    add('u', 'Units…', ':Wc3Units', function() commands.units({}) end)
    add('d', 'Doodads…', ':Wc3Doodads', function() commands.doodads({}) end)
    add('r', 'Regions…', ':Wc3Regions', function() commands.regions({}) end)
    add('c', 'Cameras…', ':Wc3Cameras', function() commands.cameras({}) end)
    add('s', 'Sounds…', ':Wc3Sounds', function() commands.sounds({}) end)
    add('i', 'Imports…', ':Wc3Imports', function() commands.imports({}) end)
    add('n', 'Minimap icons…', ':Wc3MinimapIcons', function() commands.minimap_icons({}) end)
    add('w', 'WTS strings…', ':Wc3Wts', function() commands.wts({}) end)
    add('t', 'Terrain image…', ':Wc3MapImage terrain',
      function() commands.map_image({ 'terrain' }) end)
    add('P', 'Pathing image…', ':Wc3MapImage pathing',
      function() commands.map_image({ 'pathing' }) end)
    add('g', 'Derive map files…', ':Wc3MapDerive', function() commands.map_derive({}) end)
    return { title = 'WC3: Map', items = items }
  elseif kind == 'objects' then
    add('c', 'Choose an object (panel editor)…', '', function()
      ensure_objects_and_pick(st)
    end)
    add('b', 'Object browser…', ':Wc3ObjectBrowser',
      function() commands.object_browser(st.manifest) end)
    add('n', 'New object…', ':Wc3ObjectNew', function() commands.object_new(st.manifest) end)
    add('s', 'Standard objects…', ':Wc3ObjectStandards',
      function() commands.object_standards(nil) end)
    add('f', 'Object find…', ':Wc3ObjectFind', function() commands.object_find({}) end)
    add('r', 'Object refs…', ':Wc3ObjectRefs', function() commands.object_refs() end)
    add('D', 'Object diff…', ':Wc3ObjectDiff', function() commands.object_diff({}) end)
    return { title = 'WC3: Objects', items = items }
  end
  return { title = 'WC3', items = items }
end

local function open_menu(st, kind)
  if not st.manifest then
    if kind == 'project' then
      return ui.menu({ title = 'WC3: Project', items = {
        { key = 'n', label = 'New project…', desc = ':Wc3NewProject',
          run = function() require('neowar.commands').new_project(nil) end },
        { key = 'f', label = 'New project from map…', desc = ':Wc3NewProjectFromMap',
          run = function() require('neowar.commands').new_project_from_map(nil) end },
        { key = 'o', label = 'Open project…', desc = ':Wc3PickProject',
          run = function() require('neowar.commands').open_project(nil) end },
      } })
    end
    return nil
  end
  local def = menu_defs(st, kind)
  local rec = ui.menu({ title = def.title, items = def.items })
  return rec
end
M._menu_defs = menu_defs

-- ------------------------------------------------------------ rendering

local function sections_project(st, effective)
  local items = {}
  local game, game_hl = '(reading…)', ui.hl.muted
  if st.settings_err then
    game, game_hl = 'error: ' .. tostring(st.settings_err), ui.hl.error
  elseif st.settings then
    local t = st.settings.test or {}
    if not t.game then
      game, game_hl = '(not chosen)', ui.hl.warn
    else
      local parts = { tostring(t.game) }
      if t.version then parts[#parts + 1] = tostring(t.version) end
      if t.runner then parts[#parts + 1] = tostring(t.runner) end
      if t.error then parts[#parts + 1] = 'error: ' .. tostring(t.error) end
      game, game_hl = table.concat(parts, ' · '), ui.hl.value
      if t.error then game_hl = ui.hl.error end
    end
  end
  local function kv(label, value, key, action, value_hl, icon)
    items[#items + 1] = {
      key = key, action = action, icon = icon,
      segments = {
        { text = label, hl = ui.hl.label },
        { text = '  ' .. value, hl = value_hl or ui.hl.value },
      },
    }
  end
  kv('wc3.bni', st.manifest, 'project:manifest',
    function() open_path_from_hub(st, st.manifest) end, nil,
    { '◈', ui.hl.icon_hub })
  kv('Game', game, 'project:game', function()
    project.choose_game(st.manifest, function(written)
      if written then M.refresh(st, true) end
    end)
  end, game_hl, { '◉', ui.hl.icon_action })
  local scripts = build_scripts(effective)
  kv('Build scripts', table.concat(scripts, ', '), 'project:scripts',
    function() open_settings_form(st) end, nil, { '▶', ui.hl.icon_build })
  local sources = {}
  for _, raw in ipairs(manifest.get(effective, 'code', 'sources')) do
    local v = manifest.unvalue(raw)
    if v ~= '' then sources[#sources + 1] = v end
  end
  kv('Code sources', (#sources > 0 and table.concat(sources, ', ') or '(none)'),
    'project:sources', function() require('neowar.commands').grep(nil) end,
    nil, { 'ƒ', ui.hl.icon_script })
  local uj = ujapi_info(st)
  for i, line in ipairs(uj.lines) do
    local hl = line:match('^warning:') and ui.hl.warn or nil
    items[#items + 1] = {
      text = line, hl = hl, icon = { '◉', ui.hl.icon_action },
      key = 'project:ujapi:' .. tostring(i),
      action = function()
        return require('neowar.commands').ujapi({ st.manifest })
      end,
    }
  end
  return {
    id = 'project', title = 'Project', info = util.basename(st.root),
    items = items,
  }
end

local function section_file_icon(path)
  local ext = util.ext_of(path)
  if ext == 'j' or ext == 'vj' then return { 'J', ui.hl.icon_jass } end
  if ext == 'lua' then return { 'L', ui.hl.icon_lua } end
  if ext == 'as' or ext == 'zn' then return { 'A', ui.hl.icon_script } end
  if ext == 'trg' or ext == 'wtg' or ext == 'wct' then return { 'T', ui.hl.icon_trigger } end
  if ext == 'scenario' then return { 'S', ui.hl.icon_scenario } end
  if ext == 'w3x' or ext == 'w3m' or ext == 'w3e' or ext == 'wpm' then
    return { 'M', ui.hl.icon_map }
  end
  if ext == 'w3u' or ext == 'w3a' or ext == 'w3t' or ext == 'w3h'
    or ext == 'w3d' or ext == 'w3b' or ext == 'w3q' or ext == 'w3o' then
    return { 'O', ui.hl.icon_object }
  end
  return { '·', ui.hl.icon_meta }
end

local function sections_map(st, effective)
  local commands = require('neowar.commands')
  local roots = map_root_list(st, effective)
  st.map_cache = st.map_cache or {}
  local items = {}
  local root_count, file_count = 0, 0
  for ri, root in ipairs(roots) do
    local stat = vim.uv.fs_stat(root)
    local kind = stat and stat.type or 'missing'
    if kind == 'directory' then
      root_count = root_count + 1
      local cached = st.map_cache[root]
      if not cached then
        local files = list_files(root, 40)
        cached = { files = files }
        st.map_cache[root] = cached
      end
      local children = cached.files or {}
      file_count = file_count + #children
      local kids = {}
      for ci, f in ipairs(children) do
        if ci > 12 then break end
        kids[#kids + 1] = {
          text = f.name,
          icon = section_file_icon(f.path),
          key = 'map:file:' .. tostring(ri) .. ':' .. f.name,
          action = function() open_path_from_hub(st, f.path) end,
        }
      end
      if #children > 12 then
        kids[#kids + 1] = {
          text = ('… %d more file(s) — :Wc3MapFiles'):format(#children - 12),
          hl = ui.hl.muted, noicon = true,
          key = 'map:more:' .. tostring(ri),
          action = function() commands.map_files(nil) end,
        }
      end
      if #kids == 0 then
        kids[1] = {
          text = '(empty)', hl = ui.hl.muted, noicon = true,
          key = 'map:empty:' .. tostring(ri),
        }
      end
      local rel = project.relative(st.root, root)
      if rel:sub(1, 3) == '../' then rel = root end
      items[#items + 1] = {
        key = 'map:root:' .. tostring(ri),
        text = rel ~= '' and rel or root,
        icon = { '▤', ui.hl.icon_map },
        info = ('· %s'):format(#children >= 40 and '40+ file(s)' or (#children .. ' file(s)')),
        children = kids,
        collapsed = false,
      }
    elseif kind == 'file' then
      root_count = root_count + 1
      items[#items + 1] = {
        text = root, icon = { 'M', ui.hl.icon_map },
        key = 'map:archive:' .. tostring(ri),
        action = function() open_path_from_hub(st, root) end,
      }
    else
      items[#items + 1] = {
        text = root .. '  (missing)', hl = ui.hl.warn,
        icon = { '!', ui.hl.warn },
        key = 'map:missing:' .. tostring(ri),
        action = function() commands.map_files(nil) end,
      }
    end
  end
  items[#items + 1] = { text = '', blank = true, key = 'map:blank' }
  items[#items + 1] = {
    text = 'Map files…', icon = { '▤', ui.hl.icon_map },
    key = 'map:files_picker',
    action = function() commands.map_files(nil) end,
  }
  items[#items + 1] = {
    text = 'WTS strings…', icon = { '≡', ui.hl.icon_diag },
    key = 'map:wts',
    action = function() commands.wts({}) end,
  }
  return {
    id = 'map', title = 'Map',
    info = ('%d root(s) · %d file(s)'):format(root_count, file_count),
    items = items,
  }
end

local function build_result_text(res)
  if not res then return nil end
  if res.stopped then return 'stopped ' .. time_text(res.at) end
  if res.failed then
    return ('failed (%s%s) %s'):format(tostring(res.code),
      res.errors and (', ' .. tostring(res.errors) .. ' error(s)') or '',
      time_text(res.at))
  end
  if res.code == 0 then return 'ok ' .. time_text(res.at) end
  if res.code == 2 then
    return ('built with %d error(s) %s'):format(res.errors or 0, time_text(res.at))
  end
  if res.phase == 'build' then
    return ('build failed (%s) %s'):format(tostring(res.code), time_text(res.at))
  end
  return ('code %s %s'):format(tostring(res.code), time_text(res.at))
end

local function sections_build_test(st, effective)
  local commands = require('neowar.commands')
  local items = {}
  local builds = manifest.builds_of(effective)
  if #builds == 0 then builds = { { name = '' } } end
  local last_name = commands._last_build[st.manifest]
  local test_raw = manifest.get(effective, 'test', 'build')[1]
  local test_build = test_raw and manifest.unvalue(test_raw) or ''
  for i, b in ipairs(builds) do
    local name = b.name or ''
    local label = name ~= '' and name or '(default)'
    local marks = {}
    if last_name ~= nil and (last_name == name) then marks[#marks + 1] = 'last' end
    if test_build ~= '' and test_build == name then marks[#marks + 1] = 'test' end
    items[#items + 1] = {
      text = ('Build %s%s'):format(label, #marks > 0 and ('  [' .. table.concat(marks, ', ') .. ']') or ''),
      key = 'build:' .. label,
      action = function()
        commands.build(st.manifest, name ~= '' and name or nil)
      end,
    }
  end
  local last_res = commands._last_build_result[st.manifest]
  local last_text = build_result_text(last_res)
  if last_text then
    items[#items + 1] = {
      text = 'Last build: ' .. last_text,
      hl = (last_res and not last_res.stopped and last_res.code == 0) and ui.hl.ok or ui.hl.warn,
      key = 'build:last_result',
    }
  end
  items[#items + 1] = {
    text = 'Test build: ' .. (test_build ~= '' and test_build or '(default)'),
    key = 'test:build',
    action = function()
      require('neowar.settings').choose_test_build(st.manifest, function(ok)
        if ok then M.refresh(st, true) end
      end)
    end,
  }
  local function run_test()
    return commands.test_map(st.manifest, test_build ~= '' and test_build or nil)
  end
  items[#items + 1] = {
    text = 'Test Map',
    key = 'test:run',
    action = run_test,
  }
  local last_test_manifest = commands._last_test
  if last_test_manifest == st.manifest then
    local last_test_build = commands._last_test_build[st.manifest]
    items[#items + 1] = {
      text = 'Test last build: ' .. ((last_test_build and last_test_build ~= '') and last_test_build or '(default)'),
      key = 'test:last',
      action = function()
        commands.test_map(st.manifest, last_test_build == '' and nil or last_test_build)
      end,
    }
  end
  local test_res = commands._last_test_result[st.manifest]
  local test_text = build_result_text(test_res)
  if test_text then
    items[#items + 1] = {
      text = 'Last test: ' .. test_text,
      hl = (test_res and not test_res.failed and not test_res.stopped) and ui.hl.ok or ui.hl.warn,
      key = 'test:last_result',
      action = function()
        local path = test_res and test_res.log
        if path and vim.uv.fs_stat(path) then
          require('neowar.logs').open_path(path, 'all')
        else
          commands.test_log({})
        end
      end,
    }
  end
  if commands._building then
    items[#items + 1] = {
      text = '● building… (Enter: stop)', hl = ui.hl.accent, key = 'running:build',
      action = function() commands.stop_build() end,
    }
  end
  if commands._test_job then
    items[#items + 1] = {
      text = '● Test Map running… (Enter: stop)', hl = ui.hl.accent, key = 'running:test',
      action = function() commands.stop_test_map() end,
    }
  end
  items[#items + 1] = { text = '', blank = true, key = 'build:blank' }
  items[#items + 1] = {
    text = 'Test log (:Wc3TestLog)',
    key = 'test:log',
    action = function() commands.test_log({}) end,
  }
  items[#items + 1] = {
    text = 'Test log history… (:Wc3TestLog history)',
    key = 'test:log_history',
    action = function() commands.test_log({ 'history' }) end,
  }
  items[#items + 1] = {
    text = 'JASS state VM… (:Wc3JassState)',
    key = 'test:jass_state',
    action = function() commands.jass_state(nil) end,
  }
  local cfg = require('neowar.config').get()
  items[#items + 1] = {
    text = 'Build on save: ' .. (cfg.build_on_save and 'on' or 'off'),
    key = 'build:on_save',
    action = function()
      commands.toggle_build_on_save()
      M.render(st, false)
    end,
  }
  items[#items + 1] = {
    text = 'Build on external change: ' .. (cfg.build_on_external_change and 'on' or 'off'),
    key = 'build:on_watch',
    action = function()
      commands.toggle_watch_build()
      M.render(st, false)
    end,
  }
  return {
    id = 'build',
    title = 'Builds & Test',
    info = last_text and ('last: ' .. last_text) or '',
    items = items,
  }
end

local function sections_diagnostics(st)
  local diagnostics = require('neowar.diagnostics')
  local entries = diagnostics.collect({ root = st.root })
  local ecount, wcount = diagnostics.counts(entries)
  local items = {}
  if #entries == 0 then
    items[#items + 1] = {
      text = 'No diagnostics.', hl = ui.hl.muted, key = 'diag:none',
    }
  else
    local fixable = 0
    for _, e in ipairs(entries) do
      if e.fix and type(e.fix.edits) == 'table' and #e.fix.edits > 0 then
        fixable = fixable + 1
      end
    end
    for i, e in ipairs(entries) do
      if i > 5 then break end
      local loc = ('%s:%d:%d'):format(rel_path(st, e.path), e.lnum, e.col)
      local is_err = e.severity == 'error'
      items[#items + 1] = {
        text = ('%s  %s%s'):format(loc,
          e.rule ~= '' and ('(' .. e.rule .. ') ') or '',
          short(e.message, 70)),
        icon = { is_err and 'E' or 'W', is_err and ui.hl.error or ui.hl.warn },
        hl = is_err and ui.hl.error or ui.hl.warn,
        key = 'diag:' .. tostring(e.id) .. ':' .. tostring(e.lnum) .. ':' .. tostring(e.col),
        action = function() open_diag_from_hub(st, e) end,
      }
    end
    if #entries > 5 then
      items[#items + 1] = {
        text = ('… %d more diagnostic(s)'):format(#entries - 5),
        hl = ui.hl.muted,
        key = 'diag:more',
        action = function()
          require('neowar.commands').diagnostics({})
        end,
      }
    end
    items[#items + 1] = { text = '', blank = true, key = 'diag:blank' }
    items[#items + 1] = {
      text = 'Diagnostics picker… (:Wc3Diagnostics)',
      key = 'diag:picker',
      action = function()
        require('neowar.commands').diagnostics({})
      end,
    }
    if fixable > 0 then
      items[#items + 1] = {
        text = ('Apply all fixable fixes (%d)'):format(fixable),
        key = 'diag:fixall',
        action = function()
          diagnostics.apply_all_fixes(entries)
          M.refresh(st, true)
        end,
      }
    end
  end
  return {
    id = 'diagnostics',
    title = 'Diagnostics',
    info = ('%d error(s) · %d warning(s)'):format(ecount, wcount),
    items = items,
  }
end

local function sections_settings(st)
  local items = {}
  items[#items + 1] = {
    text = 'Open settings form… (:Wc3SettingsForm)',
    key = 'settings:form',
    action = function() open_settings_form(st) end,
  }
  items[#items + 1] = {
    text = 'Project settings picker… (:Wc3ProjectSettings)',
    key = 'settings:picker',
    action = function() require('neowar.commands').project_settings(st.manifest) end,
  }
  items[#items + 1] = {
    text = 'All settings (read-only)… (:Wc3AllSettings)',
    key = 'settings:all',
    action = function() require('neowar.commands').all_settings(st.manifest) end,
  }
  items[#items + 1] = {
    text = 'Project info… (:Wc3ProjectInfo)',
    key = 'settings:info',
    action = function() require('neowar.commands').project_info(st.manifest) end,
  }
  return {
    id = 'settings',
    title = 'Settings',
    info = st.settings_err and 'error' or (st.settings and 'wc3.bni' or 'reading…'),
    items = items,
  }
end

local function sections_objects(st)
  local items = {}
  local info = 'loading…'
  if st.objects_loading then
    items[#items + 1] = { text = '(reading objects…)', hl = ui.hl.muted, key = 'obj:loading' }
  elseif st.objects_err then
    info = 'error'
    items[#items + 1] = {
      text = 'cannot read objects: ' .. tostring(st.objects_err),
      hl = ui.hl.error, key = 'obj:err',
    }
  elseif st.objects_loaded then
    local list = st.objects or {}
    info = ('%d object(s)'):format(#list)
    if #list == 0 then
      items[#items + 1] = { text = 'No objects in the map roots.', hl = ui.hl.muted, key = 'obj:none' }
    else
      for i, it in ipairs(list) do
        if i > 8 then break end
        items[#items + 1] = {
          text = it.label,
          key = 'obj:' .. tostring(it.code),
          action = function() open_object(st, it) end,
        }
      end
      if #list > 8 then
        items[#items + 1] = {
          text = ('… %d more object(s)'):format(#list - 8),
          hl = ui.hl.muted,
          key = 'obj:more',
          action = function() pick_object(st) end,
        }
      end
    end
  else
    items[#items + 1] = { text = '(no objects yet)', hl = ui.hl.muted, key = 'obj:idle' }
  end
  items[#items + 1] = { text = '', blank = true, key = 'obj:blank' }
  items[#items + 1] = {
    text = 'Choose an object (panel editor)…',
    key = 'obj:pick',
    action = function() ensure_objects_and_pick(st) end,
  }
  items[#items + 1] = {
    text = 'New object… (:Wc3ObjectNew)',
    key = 'obj:new',
    action = function() require('neowar.commands').object_new(st.manifest) end,
  }
  items[#items + 1] = {
    text = 'Object browser… (:Wc3ObjectBrowser)',
    key = 'obj:browser',
    action = function() require('neowar.commands').object_browser(st.manifest) end,
  }
  return {
    id = 'objects',
    title = 'Objects',
    info = info,
    items = items,
  }
end

local function sections_projects(st)
  local list = workspace_projects(st)
  local items = {}
  if #list == 0 then
    items[#items + 1] = {
      text = 'No wc3.bni projects under ' .. tostring(vim.uv.cwd()),
      hl = ui.hl.muted, key = 'projects:none',
    }
  end
  for i, p in ipairs(list) do
    local name = util.basename(util.dirname(p))
    local current = p == st.manifest
    items[#items + 1] = {
      text = (current and '● ' or '  ') .. name .. '  —  ' .. p,
      hl = current and ui.hl.accent or nil,
      key = 'project_switch:' .. tostring(i) .. ':' .. p,
      action = function()
        if not current then switch_project(st, p) end
      end,
    }
  end
  items[#items + 1] = { text = '', blank = true, key = 'projects:blank' }
  items[#items + 1] = {
    text = 'Switch project…',
    key = 'projects:pick',
    action = function() pick_and_switch(st) end,
  }
  items[#items + 1] = {
    text = 'New project… (:Wc3NewProject)',
    key = 'projects:new',
    action = function() require('neowar.commands').new_project(nil) end,
  }
  items[#items + 1] = {
    text = 'New project from map… (:Wc3NewProjectFromMap)',
    key = 'projects:from_map',
    action = function() require('neowar.commands').new_project_from_map(nil) end,
  }
  items[#items + 1] = {
    text = 'Open project… (:Wc3PickProject)',
    key = 'projects:open',
    action = function() require('neowar.commands').open_project(nil) end,
  }
  return {
    id = 'projects',
    title = 'Projects',
    info = ('%d'):format(#list),
    items = items,
  }
end

local function hub_hints(st)
  local out = {}
  local function add(name, default, label)
    local k = hub_key(name, default)
    if k then out[#out + 1] = { k, label } end
  end
  add('open', '<CR>', 'open')
  if st.manifest then
    add('build', 'b', 'build')
    add('test', 't', 'test')
    add('diagnostics', 'd', 'diag')
    add('project', 'p', 'project')
    add('map', 'm', 'map')
    add('objects', 'o', 'objects')
    add('settings', 's', 'settings')
  else
    add('project', 'p', 'project')
  end
  add('refresh', 'g', 'refresh')
  add('help', '?', 'help')
  add('close', 'q', 'close')
  return out
end

local function title_of(st, ecount, wcount)
  if not st.manifest then return 'WC3 Hub — workspace' end
  local extra = {}
  local commands = require('neowar.commands')
  if commands._building then extra[#extra + 1] = 'building' end
  if commands._test_job then extra[#extra + 1] = 'test map' end
  if ecount and ecount > 0 then extra[#extra + 1] = 'E:' .. ecount end
  if wcount and wcount > 0 then extra[#extra + 1] = 'W:' .. wcount end
  return 'WC3 Hub — ' .. util.basename(st.root) .. (#extra > 0 and (' · ' .. table.concat(extra, ' · ')) or '')
end

local SECTION_ICON = {
  project = { '◈', ui.hl.icon_hub },
  map = { '▤', ui.hl.icon_map },
  build = { '▶', ui.hl.icon_build },
  diagnostics = { '!', ui.hl.icon_diag },
  settings = { '⚙', ui.hl.icon_settings },
  objects = { '◇', ui.hl.icon_object },
  projects = { '◈', ui.hl.icon_hub },
}

local function decorate_sections(sections)
  for _, sec in ipairs(sections) do
    if not sec.icon and SECTION_ICON[sec.id] then
      sec.icon = { SECTION_ICON[sec.id][1], SECTION_ICON[sec.id][2] }
    end
  end
  return sections
end

local function hero_line(st, ecount, wcount)
  local commands = require('neowar.commands')
  local segs = {
    { text = '  ◈ ', hl = ui.hl.hero_title },
    { text = 'WC3 Hub', hl = ui.hl.hero_title },
    { text = '  ' .. util.basename(st.root or 'workspace'), hl = ui.hl.accent },
  }
  local function badge(text, hl)
    segs[#segs + 1] = { text = '  ·  ' .. text, hl = hl }
  end
  if commands._building then badge('building…', ui.hl.accent) end
  if commands._test_job then badge('test map…', ui.hl.accent) end
  if ecount and ecount > 0 then badge(('E:%d'):format(ecount), ui.hl.error) end
  if wcount and wcount > 0 then badge(('W:%d'):format(wcount), ui.hl.warn) end
  if (ecount or 0) == 0 and (wcount or 0) == 0 then badge('clean', ui.hl.ok) end
  return {
    segments = segs, key = 'hub:hero', noindent = true, line_hl = ui.hl.hero,
  }
end

local function render_workspace(st)
  local sections = decorate_sections({ sections_projects(st) })
  ui.render(st.buf, sections, { header = { hero_line(st) } })
  ui.set_buf_hints(st.buf, title_of(st), hub_hints(st))
end

--- Render the hub state into its buffer (re-used by menus/actions and
--- the refresh bus). Missing settings/objects are fetched in the
--- background; the current view stays visible meanwhile.
function M.render(st, force)
  if not st or not vim.api.nvim_buf_is_valid(st.buf) then return end
  if not st.manifest then
    return render_workspace(st)
  end
  local effective = project.settings_text(st.manifest)
  if st.settings == nil and not st.settings_pending and st.settings_err == nil then
    fetch_settings(st, false)
  end
  fetch_objects(st)
  local sections = {
    sections_project(st, effective),
    sections_map(st, effective),
    sections_build_test(st, effective),
    sections_diagnostics(st),
    sections_settings(st),
    sections_objects(st),
  }
  local projects = workspace_projects(st)
  if #projects > 1 or not st.manifest then
    sections[#sections + 1] = sections_projects(st)
  end
  decorate_sections(sections)
  local diags = require('neowar.diagnostics')
  local entries = diags.collect({ root = st.root })
  local ecount, wcount = diags.counts(entries)
  ui.render(st.buf, sections, { header = { hero_line(st, ecount, wcount) } })
  ui.set_buf_hints(st.buf, title_of(st, ecount, wcount), hub_hints(st))
  if force then
    -- caller asked for fresh data (manual refresh)
  end
end

--- Refresh one hub state; `force` drops cached settings/objects/map
--- listings and re-asks.
function M.refresh(st, force)
  if not st then return end
  if force then
    st.settings = nil
    st.settings_err = nil
    st.ujapi = nil
    st.map_cache = nil
    st.objects = nil
    st.objects_loaded = false
    st.objects_loading = false
    st.objects_err = nil
    st.workspace = nil
  end
  return M.render(st, force)
end

-- ------------------------------------------------------------ keys

local function bind_keys(st)
  local buf = st.buf
  local function map(name, default, fn, desc)
    local lhs = hub_key(name, default)
    if not lhs then return end
    vim.keymap.set('n', lhs, function()
      if vim.api.nvim_buf_is_valid(buf) then fn() end
    end, { buffer = buf, nowait = true, silent = true, desc = desc })
  end
  map('open', '<CR>', function() ui.run(buf) end, 'hub: open / toggle')
  map('build', 'b', function() open_menu(st, 'build') end, 'hub: build & test menu')
  map('test', 't', function()
    if not st.manifest then return end
    local effective = project.settings_text(st.manifest)
    local raw = manifest.get(effective, 'test', 'build')[1]
    local test_build = raw and manifest.unvalue(raw) or ''
    require('neowar.commands').test_map(st.manifest, test_build ~= '' and test_build or nil)
  end, 'hub: Test Map')
  map('diagnostics', 'd', function()
    if not st.manifest then return end
    require('neowar.commands').diagnostics({})
  end, 'hub: diagnostics picker')
  map('project', 'p', function() open_menu(st, 'project') end, 'hub: project menu')
  map('map', 'm', function() open_menu(st, 'map') end, 'hub: map menu')
  map('objects', 'o', function() open_menu(st, 'objects') end, 'hub: objects menu')
  map('settings', 's', function()
    if st.manifest then open_settings_form(st) end
  end, 'hub: settings form')
  map('refresh', 'g', function() M.refresh(st, true) end, 'hub: refresh')
  map('help', '?', function() require('neowar.help').open() end, 'hub: help')
  map('close', 'q', function() ui.close_windows(buf) end, 'hub: close')
  vim.keymap.set('n', '<LeftMouse>', function()
    local p = vim.fn.getmousepos()
    if p and p.winid == vim.api.nvim_get_current_win() and p.line and p.line > 0 then
      ui.run(buf, p.line)
    end
  end, { buffer = buf, nowait = true, silent = true })
end

-- ------------------------------------------------------------ state/open

local function ensure_refresh_listener()
  if listener_id then return end
  listener_id = ui.on_refresh(function()
    for _, st in pairs(states) do
      if vim.api.nvim_buf_is_valid(st.buf) and vim.fn.bufwinid(st.buf) ~= -1 then
        M.render(st, false)
      end
    end
  end)
  events.on(events.SETTINGS_CHANGED, function(data)
    local p = data and data.path
    for _, st in pairs(states) do
      if st.manifest and vim.api.nvim_buf_is_valid(st.buf)
        and (not p or p == st.manifest or p == util.join(st.root, project.LOCAL)) then
        st.settings = nil
        st.settings_err = nil
        st.ujapi = nil
        st.workspace = nil
      end
    end
  end)
  events.on(events.FILE, function(data)
    local p = data and data.path
    if not p or p == '' then return end
    local ext = util.ext_of(p)
    for _, st in pairs(states) do
      if st.manifest and vim.api.nvim_buf_is_valid(st.buf) then
        if p == st.manifest or p == util.join(st.root, project.LOCAL) then
          st.settings = nil
          st.settings_err = nil
          st.ujapi = nil
        end
        if OBJECT_EXT[ext] and project.manifest_of(p) == st.manifest then
          st.objects = nil
          st.objects_loaded = false
          st.objects_err = nil
        end
      end
    end
  end)
end

--- The state of `manifest_path`'s hub (creating its buffer/state if
--- needed).
function M.ensure_state(manifest_path)
  local buf = ui.ensure_buf(uri_for(manifest_path), 'wc3hub')
  local st = states[buf]
  if not st then
    st = { buf = buf, manifest = manifest_path, root = manifest_path and util.dirname(manifest_path) or nil }
    states[buf] = st
    vim.api.nvim_create_autocmd('BufWipeout', {
      buffer = buf, once = true,
      callback = function() states[buf] = nil end,
    })
    bind_keys(st)
  else
    st.manifest = manifest_path
    st.root = manifest_path and util.dirname(manifest_path) or nil
  end
  ensure_refresh_listener()
  return st
end

--- `:Wc3Hub [project]`: open (or focus) the hub of the current project
--- (or of the workspace when none applies).
function M.open(arg)
  local manifest_path = resolve_manifest(arg)
  if arg and arg ~= '' and not manifest_path then
    util.notify('WC3: no wc3.bni project at ' .. tostring(arg), vim.log.levels.WARN)
  end
  local st = M.ensure_state(manifest_path)
  local win = ui.open_buf(st.buf, hub_kind(), {
    reuse = true, title = 'WC3 Hub',
  })
  if win then
    ui.set_buf_hints(st.buf, title_of(st), hub_hints(st))
  end
  M.refresh(st, false)
  return win, st.buf
end

--- Close the hub window of the current (or given) project.
function M.close(manifest_path)
  local buf = ui.find_buf(uri_for(manifest_path or resolve_manifest(nil)))
  if buf ~= -1 then ui.close_windows(buf) end
end

M._states = states
M._open_menu = open_menu
M._pick_and_switch = pick_and_switch

return M
