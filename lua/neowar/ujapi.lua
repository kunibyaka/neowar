-- UjAPI status and installation (`:Wc3Ujapi`, `:Wc3UjapiInstall`):
-- which UjAPI folder is in force, whether UjAPI.dll, UjAPI.mpq and
-- Modules/AngelScript.dll are there, and how the current project is
-- configured for UjAPI/AngelScript.

local util = require('neowar.util')

local M = {}

M.REQUIRED = {
  'UjAPI.dll',
  'UjAPI.mpq',
  'Modules/AngelScript.dll',
}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function is_file(path)
  local st = vim.uv.fs_stat(path)
  return st ~= nil and st.type == 'file'
end

local function abs_path(path)
  path = vim.fn.expand(path)
  if path:sub(1, 1) ~= '/' and not path:match('^%a:') then
    path = util.join(vim.uv.cwd(), path)
  end
  return vim.fs.normalize(path)
end

--- Candidate UjAPI folders in priority order: config `ujapi`,
--- `$WC3_UJAPI`, `<plugin>/ujapi`, `~/.wc3/ujapi`.
function M.candidates()
  local out, seen = {}, {}
  local function add(path, source)
    if type(path) ~= 'string' or path == '' then return end
    local p = abs_path(path)
    if seen[p] then return end
    seen[p] = true
    out[#out + 1] = { path = p, source = source }
  end
  local ok, cfg = pcall(function() return require('neowar.config').get() end)
  if ok and cfg and cfg.ujapi then add(cfg.ujapi, 'config.ujapi') end
  add(vim.env.WC3_UJAPI, '$WC3_UJAPI')
  local sok, server = pcall(require, 'neowar.server')
  if sok and server.plugin_root then
    local root = server.plugin_root()
    if root then add(util.join(root, 'ujapi'), '<plugin>/ujapi') end
  end
  if vim.env.HOME and vim.env.HOME ~= '' then
    add(util.join(vim.env.HOME, '.wc3', 'ujapi'), '~/.wc3/ujapi')
  end
  return out
end

--- Files in `folder`: `{name, path, present}` for each required file.
function M.files_in(folder)
  local out = {}
  for _, name in ipairs(M.REQUIRED) do
    local path = util.join(folder, name)
    out[#out + 1] = { name = name, path = path, present = is_file(path) }
  end
  return out
end

--- First candidate folder with `UjAPI.dll`. Returns folder, source or nil.
function M.find_folder()
  for _, c in ipairs(M.candidates()) do
    if is_file(util.join(c.path, 'UjAPI.dll')) then
      return c.path, c.source
    end
  end
  return nil
end

--- `{ WC3_UJAPI = folder }` for the first candidate with UjAPI.dll,
--- or nil.
function M.env()
  local folder = M.find_folder()
  return folder and { WC3_UJAPI = folder } or nil
end

local function resolve_relative(root, p)
  if p:sub(1, 1) ~= '/' and not p:match('^%a:') then p = util.join(root, p) end
  return vim.fs.normalize(p)
end

local function build_scripts(text, manifest)
  local out = {}
  for _, sec in ipairs(manifest.parse(text)) do
    if sec.name == 'build' then
      local name, script = '', 'j'
      for _, item in ipairs(sec.items or {}) do
        local k = trim(item.key)
        if k == 'name' then
          name = manifest.unvalue(trim(item.raw))
        elseif k == 'script' then
          script = manifest.unvalue(trim(item.raw))
        end
      end
      out[#out + 1] = { name = name, script = script ~= '' and script or 'j' }
    end
  end
  if #out == 0 then out[1] = { name = '', script = 'j' } end
  return out
end

local SKIP_DIRS = {
  build = true, node_modules = true, ujapi = true, target = true,
  ['.git'] = true, ['.wc3'] = true, ['.generated'] = true,
  ['.backup'] = true,
}

local function scan_as_files(root)
  local files, entries = {}, {}
  local stack = { root }
  while #stack > 0 and #files < 500 do
    local dir = table.remove(stack)
    local handle = vim.uv.fs_scandir(dir)
    if handle then
      while true do
        local name, kind = vim.uv.fs_scandir_next(handle)
        if not name then break end
        local full = util.join(dir, name)
        if kind == nil then
          local st = vim.uv.fs_stat(full)
          if st then kind = st.type end
        end
        if kind == 'directory' then
          if not SKIP_DIRS[name] and name:sub(1, 1) ~= '.' then
            stack[#stack + 1] = full
          end
        elseif kind == 'file' then
          if util.ext_of(name):lower() == 'as' then
            local rel = full:sub(#root + 2)
            files[#files + 1] = rel
            if name:lower() == 'war3map.as' then entries[#entries + 1] = rel end
          end
        end
      end
    end
  end
  table.sort(files)
  table.sort(entries)
  return files, entries
end
M.scan_as_files = scan_as_files

--- Inspect the UjAPI environment and optionally a project manifest.
function M.inspect(manifest_path)
  local out = { candidates = M.candidates(), files = {}, warnings = {} }
  local found, source = M.find_folder()
  out.found = found
  out.source = source
  if found then out.files = M.files_in(found) end
  local function warn(msg) out.warnings[#out.warnings + 1] = msg end

  if manifest_path then
    local project = require('neowar.project')
    local manifest = require('neowar.manifest')
    local root = util.dirname(manifest_path)
    local text = project.settings_text(manifest_path)
    local builds = build_scripts(text, manifest)
    local ujraw = manifest.get(text, 'test', 'ujapi')[1]
    local ujapi = ujraw ~= nil and manifest.unvalue(ujraw) == '1'
    local as_natives = {}
    for _, raw in ipairs(manifest.get(text, 'as', 'natives')) do
      local v = manifest.unvalue(raw)
      if v ~= '' then as_natives[#as_natives + 1] = v end
    end
    local games = {}
    local function add_game(g)
      if g ~= '' then games[#games + 1] = resolve_relative(root, g) end
    end
    for _, raw in ipairs(manifest.get(text, 'project', 'game')) do add_game(manifest.unvalue(raw)) end
    for _, raw in ipairs(manifest.get(text, 'test', 'game')) do add_game(manifest.unvalue(raw)) end
    local game_info = {}
    for _, g in ipairs(games) do
      game_info[#game_info + 1] = {
        path = g,
        exists = vim.uv.fs_stat(g) ~= nil,
        has_mpq = is_file(util.join(g, 'UjAPI.mpq')),
        has_dll = is_file(util.join(g, 'UjAPI.dll')),
      }
    end
    local as_files, entries = scan_as_files(root)
    local script_as = false
    for _, b in ipairs(builds) do if b.script == 'as' then script_as = true end end
    local has_as = #as_files > 0 or #entries > 0
    out.project = {
      manifest = manifest_path,
      root = root,
      builds = builds,
      script_as = script_as,
      ujapi = ujapi,
      as_natives = as_natives,
      games = game_info,
      as_files = as_files,
      entries = entries,
    }

    if not found then
      if ujapi or has_as or script_as then
        warn('no UjAPI folder with UjAPI.dll found ($WC3_UJAPI, <plugin>/ujapi, ~/.wc3/ujapi, config.ujapi)')
      end
    else
      local files = {}
      for _, f in ipairs(out.files) do files[f.name] = f.present end
      if not files['UjAPI.mpq'] then
        warn('UjAPI folder ' .. found .. ' has no UjAPI.mpq (its natives are missing)')
      end
      if not files['Modules/AngelScript.dll'] and (script_as or has_as) then
        warn('UjAPI folder ' .. found .. ' has no Modules/AngelScript.dll (AngelScript maps need it)')
      end
    end
    if script_as and not ujapi then
      warn("'[build] script=as' is set, but '[test] ujapi' is not 1 (Test Map needs UjAPI for AngelScript)")
    end
    if has_as and not script_as then
      -- A map's own war3map.as in a root runs with script=j; only project
      -- sources with .as need script=as. Mention only when there are as
      -- files outside a root or an entry in sources.
      local source_as = false
      for _, rel in ipairs(as_files) do
        if rel:match('^[Ss]rc/') or rel:find('/src/', 1, true) then source_as = true break end
      end
      if source_as then
        warn("AngelScript files in the project's sources, but no '[build] script=as' (a build needs it to include them)")
      end
    end
    if has_as and #entries == 0 then
      warn('AngelScript files exist, but no war3map.as entry file was found')
    end
    if has_as and not ujapi and not script_as then
      warn("AngelScript files exist, but '[test] ujapi' is not 1 (Test Map needs UjAPI)")
    end
  end
  return out
end

--- Short lines for `:Wc3ProjectInfo` / `:Wc3Status`.
function M.summary_lines(info)
  local lines = {}
  if info.found then
    local missing = {}
    for _, f in ipairs(info.files or {}) do
      if not f.present then missing[#missing + 1] = f.name end
    end
    lines[#lines + 1] = ('ujapi:   %s (%s)%s'):format(info.found, tostring(info.source),
      #missing > 0 and ('  missing: ' .. table.concat(missing, ', ')) or '')
  else
    lines[#lines + 1] = 'ujapi:   (not found)'
  end
  if info.project then
    local p = info.project
    local bs = {}
    for _, b in ipairs(p.builds) do
      bs[#bs + 1] = ('%s=%s'):format(b.name ~= '' and b.name or '(default)', b.script)
    end
    lines[#lines + 1] = 'scripts: ' .. table.concat(bs, ', ')
    lines[#lines + 1] = 'test ujapi: ' .. (p.ujapi and '1' or '0')
      .. '; AngelScript files: ' .. tostring(#p.as_files)
      .. (#p.entries > 0 and ('; war3map.as: ' .. table.concat(p.entries, ', ')) or '')
  end
  for _, w in ipairs(info.warnings or {}) do
    lines[#lines + 1] = 'warning: ' .. w
  end
  return lines
end

--- Human-readable report lines for `info` (from `inspect`).
function M.report_lines(info)
  local lines = { 'WC3 UjAPI', '' }
  if info.found then
    lines[#lines + 1] = 'UjAPI folder: ' .. info.found .. '  (' .. tostring(info.source) .. ')'
    for _, f in ipairs(info.files) do
      lines[#lines + 1] = ('  %-24s %s'):format(f.name, f.present and 'ok' or 'MISSING')
    end
  else
    lines[#lines + 1] = 'UjAPI folder: (none with UjAPI.dll)'
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'Candidates:'
  for _, c in ipairs(info.candidates) do
    local marks = {}
    for _, name in ipairs(M.REQUIRED) do
      if is_file(util.join(c.path, name)) then marks[#marks + 1] = name end
    end
    lines[#lines + 1] = ('  %-14s %s%s'):format(tostring(c.source), c.path,
      #marks > 0 and ('  [' .. table.concat(marks, ', ') .. ']') or '')
  end
  if info.project then
    local p = info.project
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'Project: ' .. p.root
    local bs = {}
    for _, b in ipairs(p.builds) do
      bs[#bs + 1] = ('%s=%s'):format(b.name ~= '' and b.name or '(default)', b.script)
    end
    lines[#lines + 1] = '  build scripts: ' .. table.concat(bs, ', ')
    lines[#lines + 1] = '  [test] ujapi:  ' .. (p.ujapi and '1' or '0')
    lines[#lines + 1] = '  [as] natives:  ' .. (#p.as_natives > 0 and table.concat(p.as_natives, ', ') or '(default)')
    if #p.games > 0 then
      for _, g in ipairs(p.games) do
        lines[#lines + 1] = ('  game:          %s%s%s'):format(g.path,
          g.exists and '' or ' (missing)',
          g.has_mpq and ' [UjAPI.mpq]' or (g.has_dll and ' [UjAPI.dll]' or ''))
      end
    else
      lines[#lines + 1] = '  game:          (none)'
    end
    if #p.entries > 0 then
      lines[#lines + 1] = '  war3map.as:    ' .. table.concat(p.entries, ', ')
    else
      lines[#lines + 1] = '  war3map.as:    (none found)'
    end
    lines[#lines + 1] = ('  .as files:     %d'):format(#p.as_files)
    if #p.as_files > 0 then
      local shown = vim.list_slice(p.as_files, 1, math.min(#p.as_files, 20))
      for _, f in ipairs(shown) do lines[#lines + 1] = '    ' .. f end
      if #p.as_files > 20 then
        lines[#lines + 1] = ('    … (%d more)'):format(#p.as_files - 20)
      end
    end
  end
  if #info.warnings > 0 then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'Warnings:'
    for _, w in ipairs(info.warnings) do lines[#lines + 1] = '  - ' .. w end
  else
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'No UjAPI/AngelScript warnings.'
  end
  return lines
end

--- Copy the required UjAPI files from `source` (or the first found
--- candidate with UjAPI.dll) into `~/.wc3/ujapi`. Returns result table:
--- `{dest, source, copied={names}, kept={names}, missing={names}}`.
function M.install(source)
  local home = vim.env.HOME
  if not home or home == '' then return nil, 'no home folder ($HOME)' end
  local dest = util.join(home, '.wc3', 'ujapi')
  if not source or source == '' then
    local found = M.find_folder()
    if not found then
      return nil, 'no UjAPI folder with UjAPI.dll found to copy from'
    end
    source = found
  else
    source = abs_path(source)
  end
  if not vim.uv.fs_stat(source) then
    return nil, 'source folder not found: ' .. source
  end
  if vim.fs.normalize(source) == vim.fs.normalize(dest) then
    return nil, 'source is already ' .. dest
  end
  local copied, kept, missing = {}, {}, {}
  for _, name in ipairs(M.REQUIRED) do
    local from = util.join(source, name)
    local bytes = util.read_file(from)
    if not bytes then
      missing[#missing + 1] = name
    else
      local to = util.join(dest, name)
      local was = util.read_file(to)
      if was == bytes then
        kept[#kept + 1] = name
      else
        local ok, err = util.write_file(to, bytes)
        if not ok then return nil, tostring(err) end
        copied[#copied + 1] = name
      end
    end
  end
  if #copied == 0 and #kept == 0 then
    return nil, 'no UjAPI files in ' .. source
  end
  return { dest = dest, source = source, copied = copied, kept = kept, missing = missing }
end

--- `:Wc3Ujapi [project]`.
function M.status_command(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local arg = nil
  for _, t in ipairs(args or {}) do
    local v = t:match('^%-%-project=(.+)$')
    if v then arg = v elseif t ~= '' and not arg then arg = t end
  end
  local project = require('neowar.project')
  local manifest_path = nil
  if arg and arg ~= '' then
    manifest_path = project.manifest_of(arg)
    if not manifest_path then
      local st = vim.uv.fs_stat(arg)
      if st and st.type == 'directory' then manifest_path = project.manifest_of(arg) end
    end
    if not manifest_path then
      return util.error('WC3: UjAPI: no project (wc3.bni) at ' .. tostring(arg))
    end
  else
    manifest_path = project.manifest_of(nil) or util.manifest_of(vim.uv.cwd())
  end
  local info = M.inspect(manifest_path)
  local lines = M.report_lines(info)
  util.float(lines, { title = 'WC3: UjAPI', enter = true, filetype = 'text' })
  return info
end

--- `:Wc3UjapiInstall [folder]`: copy UjAPI.dll, UjAPI.mpq and
--- Modules/AngelScript.dll to `~/.wc3/ujapi`.
function M.install_command(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local source = nil
  for _, t in ipairs(args or {}) do
    if t ~= '' and t:sub(1, 2) ~= '--' then source = t break end
  end
  local res, err = M.install(source)
  if not res then return util.error('WC3: UjAPI install: ' .. tostring(err)) end
  util.info(('WC3: UjAPI installed to %s from %s (copied: %s%s%s)'):format(
    res.dest, res.source,
    #res.copied > 0 and table.concat(res.copied, ', ') or 'none',
    #res.kept > 0 and ('; up to date: ' .. table.concat(res.kept, ', ')) or '',
    #res.missing > 0 and ('; missing: ' .. table.concat(res.missing, ', ')) or ''))
  return res
end

return M
