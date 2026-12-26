-- Object browser (`:Wc3ObjectBrowser`) and rawcode resolver
-- (`:Wc3ObjectInfo`): list the custom/changed objects of a project's
-- map files (folder roots on disk, map roots inside the archive),
-- labelled with their in-game names, and open the picked object at
-- its section in the binary-as-text buffer.
--
-- Enumeration reuses the server's Objects conversion (each .w3?
-- file's text form names its objects as `[rawcode]` sections);
-- naming is the QUERY.OBJECT_NAMES answer (one rawcode per query:
-- `{rawcode: [name, kind]}`), which is also all `:Wc3ObjectInfo`
-- needs. The VS Code extension's Object Editor webview has no TUI
-- form; this is its picker-shaped counterpart.

local util = require('neowar.util')
local server = require('neowar.server')
local protocol = require('neowar.protocol')
local project = require('neowar.project')
local manifest = require('neowar.manifest')

local pick = require('neowar.pick')

local M = {}

local OBJECT_EXTS = {
  w3a = 'ability', w3b = 'buff', w3d = 'doodad', w3h = 'destructable',
  w3q = 'upgrade', w3t = 'item', w3u = 'unit', w3o = 'objects',
}

local function ensure_server()
  if server.is_running() then return true end
  local ok, reason = server.ensure()
  if not ok then
    util.error('neowar: ' .. (reason or 'cannot start wc3 server'))
    return false
  end
  return true
end

local function manifest_text(path)
  local buf = util.buf_for_file(path)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  end
  return util.read_file(path) or ''
end

local function fs_sync(op, path, to, flags, data)
  local args = server.wait_for(function(cb)
    server.fs(op, path, to, flags, data, function(ans, err) cb(ans, err) end)
  end, 60000)
  if not args then return nil, 'the language server did not answer' end
  return args[1], args[2]
end

--- Convert bytes of `name` to their text form, or nil + error.
local function to_text_sync(name, bytes)
  local args = server.wait_for(function(cb)
    server.objects(protocol.OBJECTS_OP.TO_TEXT, name, bytes, cb)
  end, 60000)
  if not args then return nil, 'the language server did not answer' end
  if args[1] then return nil, args[1] end
  return args[2]
end

--- Convert text of `name` to bytes, or nil + error.
local function to_bytes_sync(name, text)
  local args = server.wait_for(function(cb)
    server.objects(protocol.OBJECTS_OP.TO_BYTES, name, text, cb)
  end, 60000)
  if not args then return nil, 'the language server did not answer' end
  if args[1] then return nil, args[1] end
  return args[2]
end

local function as_string(v)
  return type(v) == 'string' and v ~= '' and v or nil
end

--- Resolve rawcodes through QUERY.OBJECT_NAMES (one query each,
--- fired together). `cb({rawcode = {name=, kind=}})`; codes the
--- server does not know are absent from the table.
function M.resolve(id, codes, cb)
  local results = {}
  if #codes == 0 then return cb(results) end
  -- Names come from the loaded project's game layers: a query sent
  -- just after opening a file can race that load and miss them.
  server.loaded(function()
    local remaining = #codes
    for _, code in ipairs(codes) do
      server.query(protocol.QUERY.OBJECT_NAMES, id, 0, 0, code, nil, function(answer)
        if answer and answer.text then
          local ok, decoded = pcall(vim.json.decode, answer.text)
          if ok and type(decoded) == 'table' and type(decoded[code]) == 'table' then
            local hit = decoded[code]
            results[code] = { name = as_string(hit[1]), kind = as_string(hit[2]) }
          end
        end
        remaining = remaining - 1
        if remaining == 0 then cb(results) end
      end)
    end
  end)
end

--- Parse a converted object file's text: one entry per `[rawcode]`
--- section (exactly four chars inside the brackets -- the file's
--- own `[w3u]`-style header is three and never matches), with the
--- section's line and its `_parent=` base when the lines right
--- below name one.
local function parse_objects(text, source)
  local out = {}
  local lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
  for i, line in ipairs(lines) do
    local code = line:match('^%[([^%[%]]+)%]$')
    if code and #code == 4 then
      local entry = { code = code, line = i, source = source }
      for j = i + 1, math.min(#lines, i + 3) do
        local parent = lines[j]:match('^_parent=(%S+)')
        if parent then entry.parent = parent break end
        if lines[j]:match('^%[') then break end
      end
      out[#out + 1] = entry
    end
  end
  return out
end

local function add_from_text(entries, name, bytes, source)
  local text = to_text_sync(name, bytes)
  if not text then return end
  local ext = util.ext_of(name)
  for _, e in ipairs(parse_objects(text, source)) do
    e.kind = OBJECT_EXTS[ext]
    entries[#entries + 1] = e
  end
end

--- The object files under a folder root, sorted.
local function folder_object_files(dir)
  local files = {}
  for _, file in ipairs(vim.fn.globpath(dir, '**/*.w3*', false, true)) do
    if OBJECT_EXTS[util.ext_of(file)] then files[#files + 1] = file end
  end
  table.sort(files)
  return files
end

--- Every object of every object file under a folder root.
local function collect_from_folder(dir, entries)
  for _, file in ipairs(folder_object_files(dir)) do
    local bytes = util.read_file(file)
    if bytes then
      local before = #entries
      add_from_text(entries, file, bytes, util.basename(file))
      for i = before + 1, #entries do entries[i].file = file end
    end
  end
end

--- The object files inside a map archive (inner paths), sorted.
local function map_object_inners(map_path)
  local out = {}
  local function walk(dir_path)
    local ans = fs_sync(protocol.FS_OP.READ_DIR, dir_path, '', 0, '')
    if not ans or ans.error then return end
    for _, e in ipairs(ans.entries or {}) do
      local full = dir_path .. '/' .. e.name
      if e.kind == 2 then walk(full)
      elseif OBJECT_EXTS[util.ext_of(e.name)] then out[#out + 1] = full end
    end
  end
  walk(map_path)
  table.sort(out)
  return out
end

--- Every object of every object file inside a map archive.
local function collect_from_map(map_path, entries)
  for _, full in ipairs(map_object_inners(map_path)) do
    local rd = fs_sync(protocol.FS_OP.READ, full, '', 0, '')
    if rd and not rd.error and rd.data then
      local before = #entries
      local inner_name = full:sub(#map_path + 2)
      add_from_text(entries, full, rd.data, util.basename(map_path) .. '/' .. inner_name)
      for i = before + 1, #entries do entries[i].inner = full end
    end
  end
end

--- Open an entry's file at its section line.
local function open_entry(e)
  if e.inner then
    vim.cmd.edit('wc3map://' .. e.inner)
  else
    vim.cmd.edit('wc3obj://' .. e.file)
  end
  pcall(vim.api.nvim_win_set_cursor, 0, { e.line, 0 })
end

--- Resolve `entries` into picker items (later roots replace earlier
--- ones, as the map layering does; sorted by rawcode).
local function build_items(entries, resolve_id, cb)
  local by_code, codes = {}, {}
  for _, e in ipairs(entries) do
    if not by_code[e.code] then codes[#codes + 1] = e.code end
    by_code[e.code] = e
  end
  table.sort(codes)
  local ordered = {}
  for _, code in ipairs(codes) do ordered[#ordered + 1] = by_code[code] end
  if #codes == 0 then return cb({}) end
  M.resolve(resolve_id, codes, function(resolved)
    local items = {}
    for i, e in ipairs(ordered) do
      local r = resolved[e.code]
      local label = ('%s  %s (%s)'):format(e.code,
        (r and r.name) or e.parent or '(unnamed)',
        (r and r.kind) or e.kind or '?')
      if e.parent and (not r or not r.name) then
        label = label .. '  <' .. e.parent .. '>'
      end
      local custom = e.parent ~= nil
      items[i] = {
        label = label .. '  — ' .. e.source,
        code = e.code,
        entry = e,
        resolved = r,
        custom = custom,
        changed = not custom,
        state = custom and 2 or 1,
      }
    end
    cb(items)
  end)
end

local function item_preview(it)
  local e, r = it.entry, it.resolved
  local lines = {
    'rawcode: ' .. tostring(e.code),
    'name:    ' .. tostring((r and r.name) or '(unnamed)'),
    'kind:    ' .. tostring((r and r.kind) or e.kind or '?'),
    'state:   ' .. (it.custom and "custom (the map's own)" or "changed (the game's object changed)"),
    'file:    ' .. tostring(e.inner or e.file or '?'),
    'line:    ' .. tostring(e.line or '?'),
  }
  if e.parent then lines[#lines + 1] = 'base:    ' .. tostring(e.parent) end
  if e.inner then lines[#lines + 1] = 'in map:  ' .. tostring(e.inner) end
  return lines
end

--- The objects-of-`items` picker with the Custom/Changed switches.
--- `on_pick(item)` gets the chosen item.
function M.pick_items(items, opts, on_pick)
  opts = opts or {}
  pick.select(items, {
    prompt = opts.prompt or 'WC3 Objects — open:',
    format_item = function(it) return it.label end,
    only = {
      {
        id = 'custom', label = 'Custom only',
        more = "The map's own objects (based on a standard one)",
        test = function(it) return it.custom == true end,
      },
      {
        id = 'changed', label = 'Changed only',
        more = "The game's objects the map changes",
        test = function(it) return it.changed == true end,
      },
    },
    preview = item_preview,
    preview_title = opts.preview_title or 'Object',
  }, function(picked)
    if picked and picked.entry and on_pick then on_pick(picked) end
  end)
end

--- Every object of a project's map roots with names resolved:
--- `cb(items, err)`. Starts the language server when needed.
function M.collect(manifest_path, cb)
  if not ensure_server() then return cb({}, 'cannot start wc3 server') end
  local ok, entries = pcall(M.entries_for_project, manifest_path)
  if not ok then return cb({}, tostring(entries)) end
  build_items(entries, manifest_path, cb)
end

local function show(id, entries)
  if #entries == 0 then
    return util.notify("WC3: no objects in this project's map files.")
  end
  build_items(entries, id, function(items)
    M.pick_items(items, nil, function(picked)
      open_entry(picked.entry)
    end)
  end)
end

--- A project's `[map] root=`s as absolute paths (the template's
--- `root` folder when none are named).
local function manifest_roots(manifest_path)
  local root_dir = util.dirname(manifest_path)
  local roots = {}
  for _, raw in ipairs(manifest.get(manifest_text(manifest_path), 'map', 'root')) do
    local v = manifest.unvalue(raw)
    if v ~= '' then
      roots[#roots + 1] = (v:sub(1, 1) == '/' or v:match('^%a:')) and v or util.join(root_dir, v)
    end
  end
  if #roots == 0 then roots = { util.join(root_dir, 'root') } end
  return roots
end

--- Every object entry of a project's map roots, in root order.
function M.entries_for_project(manifest_path)
  local entries = {}
  for _, p in ipairs(manifest_roots(manifest_path)) do
    local st = vim.uv.fs_stat(p)
    if st and st.type == 'directory' then
      collect_from_folder(p, entries)
    elseif st and st.type == 'file' then
      collect_from_map(p, entries)
    end
  end
  return entries
end

local function entries_for_project(manifest_path)
  return M.entries_for_project(manifest_path)
end

--- `:Wc3ObjectBrowser [project-or-map|rawcode]`: pick an object and
--- open its file -- or jump straight to a named rawcode of the
--- current buffer's project.
function M.open(arg)
  if not ensure_server() then return end
  if arg and arg:match('^%w%w%w%w$') and not vim.uv.fs_stat(arg) then
    return project.pick_manifest(nil, 'Objects of which project?', function(manifest_path)
      if not manifest_path then return end
      local found = nil
      for _, e in ipairs(entries_for_project(manifest_path)) do
        if e.code == arg then found = e end -- last root wins, as layers do
      end
      if not found then
        return util.notify('WC3: no object ' .. arg
          .. " in this project (standards: :Wc3ObjectStandards)", vim.log.levels.WARN)
      end
      open_entry(found)
    end)
  end
  if arg and arg ~= '' and (util.has_ext(arg, 'w3x') or util.has_ext(arg, 'w3m')) then
    local entries = {}
    collect_from_map(arg, entries)
    -- Names resolve against the enclosing project when the map sits
    -- in one; the map path itself otherwise.
    return show(util.manifest_of(arg) or arg, entries)
  end
  project.pick_manifest(arg, 'Objects of which project?', function(manifest_path)
    if not manifest_path then return end
    show(manifest_path, entries_for_project(manifest_path))
  end)
end

--- `:Wc3ObjectInfo [rawcode ...]`: name + kind per rawcode (the word
--- at the cursor when none are given).
function M.info(rawcodes)
  if not ensure_server() then return end
  local codes = {}
  for _, c in ipairs(rawcodes or {}) do
    if c ~= '' then codes[#codes + 1] = c end
  end
  if #codes == 0 then
    local word = vim.fn.expand('<cword>')
    if word ~= '' then codes = { word } end
  end
  if #codes == 0 then
    return util.notify('WC3: name a rawcode, e.g. :Wc3ObjectInfo hfoo', vim.log.levels.WARN)
  end
  -- Plain path id when there is one: project resolution (the game
  -- layers names come from) keys off the file's place, and a
  -- wc3obj:// buffer's URI id can miss its project.
  local doc_id, path = util.id_and_path(vim.api.nvim_buf_get_name(0))
  local id = path ~= '' and path or doc_id
  if id == '' then
    local found = util.manifest_of(vim.uv.cwd())
    id = found or ''
  end
  M.resolve(id, codes, function(resolved)
    local lines = {}
    for _, code in ipairs(codes) do
      local r = resolved[code]
      if r and r.name then
        lines[#lines + 1] = ('%s: %s (%s)'):format(code, r.name, r.kind or '?')
      elseif r then
        lines[#lines + 1] = ('%s: (%s)'):format(code, r.kind or 'unknown')
      else
        lines[#lines + 1] = ('%s: (unknown)'):format(code)
      end
    end
    util.float(lines, { title = 'WC3: Object', enter = true })
  end)
end

--- Add a custom object `[code]` with `_parent=base` to an object
--- file (target `{file=path}` on disk or `{inner=map/inner}` in a
--- map; a missing file starts as an empty one of its kind). The base
--- must resolve (a known object); the rawcode must be new to the
--- file. `cb(entry|nil, error|nil)`; entry has the section's line.
function M.create(target, code, base, resolve_id, cb)
  local function trim(s) return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', '')) end
  code, base = trim(code), trim(base)
  if #code ~= 4 then
    return cb(nil, ('%s is not a rawcode (4 characters)'):format(code))
  end
  if not ensure_server() then return cb(nil, 'cannot start wc3 server') end
  local name = target.inner or target.file
  -- A base names the standard object a custom one extends (checked
  -- known); no base makes a changed copy of the standard `code`
  -- itself (a section of changed fields only).
  local finish
  local function proceed()
    if base == '' then return finish() end
    M.resolve(resolve_id, { base }, function(resolved)
      if not resolved[base] then
        return cb(nil, ('%s is not a known object to base on'):format(base))
      end
      finish()
    end)
  end
  finish = function()
    local text = nil
    if target.inner then
      local rd = fs_sync(protocol.FS_OP.READ, target.inner, '', 0, '')
      if rd and not rd.error and rd.data then
        text = to_text_sync(name, rd.data)
        if not text then return cb(nil, 'cannot read ' .. util.basename(name)) end
      elseif rd and rd.error == 1 then
        text = '' -- not in the map yet: a new file
      else
        return cb(nil, 'cannot read ' .. util.basename(name))
      end
    else
      local bytes = util.read_file(target.file)
      if bytes then
        text = to_text_sync(name, bytes)
        if not text then return cb(nil, 'cannot read ' .. util.basename(name)) end
      else
        text = '' -- a new file
      end
    end
    for _, e in ipairs(parse_objects(text, '')) do
      if e.code == code then
        return cb(nil, code .. ' is already in ' .. util.basename(name))
      end
    end
    local section = '[' .. code .. ']\n'
      .. (base ~= '' and ('_parent=' .. base .. '\n') or '')
    local new_text
    if text == '' then
      new_text = '[' .. util.ext_of(name) .. ']\nversion=2\n\n' .. section
    else
      local t = text
      if t:sub(-1) ~= '\n' then t = t .. '\n' end
      new_text = t .. '\n' .. section
    end
    local out, cerr = to_bytes_sync(name, new_text)
    if not out then return cb(nil, cerr) end
    if target.inner then
      local flags = protocol.FS_FLAG.CREATE + protocol.FS_FLAG.OVERWRITE
      local ans = fs_sync(protocol.FS_OP.WRITE, target.inner, '', flags, out)
      if not ans or ans.error then return cb(nil, 'cannot write ' .. util.basename(name)) end
    else
      local ok, werr = util.write_file(target.file, out)
      if not ok then return cb(nil, werr) end
    end
    -- The server may reorder sections when converting: take the
    -- line from a round-trip of what was written, as the buffer
    -- will show it.
    local line = nil
    local final_text = to_text_sync(name, out) or new_text
    for _, e in ipairs(parse_objects(final_text, '')) do
      if e.code == code then line = e.line end
    end
    cb({ code = code, parent = base ~= '' and base or nil, line = line,
      file = target.file, inner = target.inner })
  end
  proceed()
end

--- `:Wc3ObjectNew [project-or-map]`: add a custom object (rawcode +
--- base asked) to an object file of the project/map -- the current
--- buffer's own file when it is one -- and open it there.
function M.new(arg)
  if not ensure_server() then return end
  local function ask_code_base(target, resolve_id)
    vim.ui.input({ prompt = 'New object rawcode (4 characters): ' }, function(code)
      if not code or code == '' then return end
      vim.ui.input({ prompt = 'Base object (e.g. hfoo): ' }, function(base)
        if not base or base == '' then return end
        M.create(target, code, base, resolve_id, function(entry, err)
          if err then return util.error('WC3: ' .. err) end
          open_entry(entry)
          util.info(('WC3: object %s added (from %s)'):format(entry.code, entry.parent))
        end)
      end)
    end)
  end
  local function pick_target(targets, resolve_id)
    if #targets == 0 then
      return util.notify('WC3: no object file to add to (no .w3u/.w3a/... in this map).',
        vim.log.levels.WARN)
    end
    if #targets == 1 then return ask_code_base(targets[1], resolve_id) end
    local items, by_label = {}, {}
    for _, t in ipairs(targets) do
      local label = t.inner or t.file
      items[#items + 1] = label
      by_label[label] = t
    end
    pick.select(items, { prompt = 'Add the object to:' }, function(picked)
      if picked and by_label[picked] then ask_code_base(by_label[picked], resolve_id) end
    end)
  end
  -- The current buffer's own object file, when open as one.
  local buf = vim.api.nvim_get_current_buf()
  local bname = vim.api.nvim_buf_get_name(buf)
  local _, bpath = util.id_and_path(bname)
  if bpath ~= '' and OBJECT_EXTS[util.ext_of(bpath)] then
    local target = bname:sub(1, 9) == 'wc3map://' and { inner = bpath } or { file = bpath }
    return ask_code_base(target, util.manifest_of(bpath) or bpath)
  end
  if arg and arg ~= '' and (util.has_ext(arg, 'w3x') or util.has_ext(arg, 'w3m')) then
    local targets = {}
    for _, inner in ipairs(map_object_inners(arg)) do
      targets[#targets + 1] = { inner = inner }
    end
    if #targets == 0 then targets = { { inner = arg .. '/war3map.w3u' } } end
    return pick_target(targets, util.manifest_of(arg) or arg)
  end
  project.pick_manifest(arg, 'Add an object to which project?', function(manifest_path)
    if not manifest_path then return end
    local targets = {}
    for _, p in ipairs(manifest_roots(manifest_path)) do
      local st = vim.uv.fs_stat(p)
      if st and st.type == 'directory' then
        for _, f in ipairs(folder_object_files(p)) do
          targets[#targets + 1] = { file = f }
        end
        if #targets == 0 then
          targets[#targets + 1] = { file = util.join(p, 'war3map.w3u') }
        end
      elseif st and st.type == 'file' then
        for _, inner in ipairs(map_object_inners(p)) do
          targets[#targets + 1] = { inner = inner }
        end
      end
    end
    pick_target(targets, manifest_path)
  end)
end

-- ------------------------------------------------------------ standard objects

--- The game's standard objects by kind: the SLK whose first column
--- is the kind's ids, and the object file a changed copy lands in.
--- (Buffs have no SLK of their own in these layers; omitted.)
local STANDARD_KINDS = {
  unit = { slk = 'Units\\UnitBalance.slk', ext = 'w3u' },
  ability = { slk = 'Units\\AbilityData.slk', ext = 'w3a' },
  item = { slk = 'Units\\ItemData.slk', ext = 'w3t' },
  upgrade = { slk = 'Units\\UpgradeData.slk', ext = 'w3q' },
  doodad = { slk = 'Doodads\\Doodads.slk', ext = 'w3d' },
  destructable = { slk = 'Units\\DestructableData.slk', ext = 'w3h' },
}

local STANDARD_ORDER = { 'unit', 'ability', 'item', 'upgrade', 'doodad', 'destructable' }

M._standard_kinds = STANDARD_KINDS

--- The ids (first column, rows below the header row) of an SLK text.
local function slk_ids(text)
  local ids, seen = {}, {}
  -- Game SLKs are CRLF; without this the K"..." field never matches.
  for line in (text:gsub('\r\n', '\n') .. '\n'):gmatch('([^\n]*)\n') do
    if line:sub(1, 2) == 'C;' then
      local x, y, v = nil, nil, nil
      for field in line:gmatch('[^;]+') do
        local xn = field:match('^X(%d+)$')
        local yn = field:match('^Y(%d+)$')
        local kv = field:match('^K"(.*)"$')
        if xn then x = tonumber(xn)
        elseif yn then y = tonumber(yn)
        elseif kv then v = kv end
      end
      if x == 1 and y and y >= 2 and v and v ~= '' and not seen[v] then
        seen[v] = true
        ids[#ids + 1] = v
      end
    end
  end
  return ids
end

M._slk_ids = slk_ids

local function open_existing_section(target, code)
  local name = target.inner or target.file
  local text = nil
  if target.inner then
    local rd = fs_sync(protocol.FS_OP.READ, target.inner, '', 0, '')
    if rd and not rd.error and rd.data then text = to_text_sync(name, rd.data) end
  else
    local bytes = util.read_file(target.file)
    if bytes then text = to_text_sync(name, bytes) end
  end
  if not text then return end
  for _, e in ipairs(parse_objects(text, '')) do
    if e.code == code then
      open_entry({ file = target.file, inner = target.inner, line = e.line })
      return
    end
  end
end

--- Make a changed copy of a standard object: a section of `code` in
--- the topmost root's object file of its kind (created when absent),
--- opened there. An existing copy is opened instead.
function M._create_changed_copy(manifest_path, kind, code)
  local info = STANDARD_KINDS[kind]
  local target = nil
  for _, p in ipairs(manifest_roots(manifest_path)) do
    local st = vim.uv.fs_stat(p)
    if st and st.type == 'directory' then
      target = { file = util.join(p, 'war3map.' .. info.ext) }
    elseif st and st.type == 'file' then
      target = { inner = p .. '/war3map.' .. info.ext }
    end
  end
  target = target or { file = util.join(util.dirname(manifest_path), 'root',
    'war3map.' .. info.ext) }
  M.create(target, code, '', manifest_path, function(entry, err)
    if err then
      if err:find('already', 1, true) then return open_existing_section(target, code) end
      return util.error('WC3: ' .. err)
    end
    open_entry(entry)
    util.info(('WC3: changed copy of %s in %s'):format(code,
      util.basename(target.inner or target.file)))
  end)
end

--- `:Wc3ObjectStandards [kind]`: the game's standard objects of a
--- kind (ids from its SLK through the storage backend, names via
--- OBJECT_NAMES). Pick one for its info, or a changed copy in the
--- project's object file.
function M.standards(kind_arg)
  if not ensure_server() then return end
  local function present(manifest_path, kind)
    local info = STANDARD_KINDS[kind]
    require('neowar.modelbackend').read(manifest_path, '', info.slk, false,
      function(bytes, err)
        if not bytes then
          return util.error('WC3: ' .. tostring(err or ('cannot read ' .. info.slk)))
        end
        local ids = slk_ids(bytes)
        if #ids == 0 then
          return util.notify("WC3: no " .. kind .. " objects in the game's files.")
        end
        -- The map's own objects of this kind: changed copies of the
        -- game's (state 1) and custom ones (state 2, based on a standard
        -- one). Later roots replace earlier ones, as layers do.
        local by_code = {}
        local std_ids = {}
        for _, id in ipairs(ids) do std_ids[id] = true end
        for _, e in ipairs(entries_for_project(manifest_path)) do
          if not e.kind or e.kind == kind then
            local custom = e.parent ~= nil
            if std_ids[e.code] then
              by_code[e.code] = { entry = e, state = 1, changed = true }
            elseif custom then
              by_code[e.code] = { entry = e, state = 2, custom = true }
            else
              by_code[e.code] = { entry = e, state = 1, changed = true }
            end
          end
        end
        local codes, seen = {}, {}
        for _, code in ipairs(ids) do
          if not seen[code] then
            seen[code] = true
            codes[#codes + 1] = code
          end
        end
        local custom_codes = {}
        for code, mi in pairs(by_code) do
          if mi.state == 2 and not seen[code] then
            custom_codes[#custom_codes + 1] = code
          end
        end
        table.sort(custom_codes)
        for _, code in ipairs(custom_codes) do
          seen[code] = true
          codes[#codes + 1] = code
        end
        M.resolve(manifest_path, codes, function(resolved)
          local items = {}
          for _, code in ipairs(codes) do
            local r = resolved[code]
            local mi = by_code[code]
            local state = mi and mi.state or 0
            local label = ('%s  %s (%s)'):format(code,
              (r and r.name) or (mi and mi.entry.parent) or '(unnamed)',
              (r and r.kind) or kind)
            if state == 2 then
              label = label .. '  — custom'
            elseif state == 1 then
              label = label .. '  — changed'
            end
            items[#items + 1] = {
              label = label,
              code = code,
              resolved = r,
              state = state,
              custom = state == 2,
              changed = state == 1,
              entry = mi and mi.entry,
            }
          end
          pick.select(items, {
            prompt = 'WC3 ' .. kind .. ' objects (standard) — open:',
            format_item = function(it) return it.label end,
            only = {
              {
                id = 'custom', label = 'Custom only',
                more = "The map's own objects; Changed only on too: either",
                test = function(it) return it.custom == true end,
              },
              {
                id = 'changed', label = 'Changed only',
                more = "The game's objects the map changes; Custom only on too: either",
                test = function(it) return it.changed == true end,
              },
            },
            preview = function(it)
              local r = it.resolved
              local source = it.state == 0 and ("the game's " .. tostring(info.slk))
                or it.state == 1 and "the project's changed copy of the game's object"
                or "the map's own (custom) object"
              local lines = {
                'rawcode: ' .. tostring(it.code),
                'name:    ' .. tostring((r and r.name) or '(unnamed)'),
                'kind:    ' .. tostring((r and r.kind) or kind),
                'state:   ' .. (it.state == 0 and 'standard'
                  or it.state == 1 and 'changed' or 'custom'),
                'source:  ' .. source,
              }
              if it.entry then
                lines[#lines + 1] = 'file:    '
                  .. tostring(it.entry.inner or it.entry.file or '?')
                if it.entry.parent then
                  lines[#lines + 1] = 'base:    ' .. tostring(it.entry.parent)
                end
              end
              lines[#lines + 1] = ''
              lines[#lines + 1] = it.state == 0
                and 'Enter: info / create a changed copy in the project'
                or 'Enter: open / info'
              return lines
            end,
            preview_title = 'Object',
          }, function(picked)
            if not picked then return end
            local code, r = picked.code, picked.resolved
            if not code then return end
            local function show_info()
              local state = picked.state == 0 and 'standard object'
                or picked.state == 1 and "changed copy of the game's object"
                or "the map's own (custom) object"
              local lines = {
                ('%s: %s (%s)'):format(code,
                  (r and r.name) or '(unnamed)', (r and r.kind) or kind),
                state .. (picked.state == 0
                  and ' — edit it by creating a changed copy' or ''),
              }
              if picked.entry then
                lines[#lines + 1] = 'file: '
                  .. tostring(picked.entry.inner or picked.entry.file or '?')
                lines[#lines + 1] = 'line: ' .. tostring(picked.entry.line or '?')
                if picked.entry.parent then
                  lines[#lines + 1] = 'base: ' .. tostring(picked.entry.parent)
                end
              end
              util.float(lines, { title = 'WC3: Object', enter = true })
            end
            if picked.state ~= 0 and picked.entry then
              pick.select({ 'Open', 'Info', 'Cancel' },
                { prompt = code .. ' —' }, function(action)
                  if action == 'Open' then
                    open_entry(picked.entry)
                  elseif action == 'Info' then
                    show_info()
                  end
                end)
            else
              pick.select({ 'Info', 'Create changed copy', 'Cancel' },
                { prompt = code .. ' —' }, function(action)
                  if action == 'Create changed copy' then
                    M._create_changed_copy(manifest_path, kind, code)
                  elseif action == 'Info' then
                    show_info()
                  end
                end)
            end
          end)
        end)
      end)
  end
  local function with_kind(kind)
    project.pick_manifest(nil, 'Standard objects of which project?', function(manifest_path)
      if manifest_path then present(manifest_path, kind) end
    end)
  end
  local kind = kind_arg and kind_arg:lower() or nil
  if kind and STANDARD_KINDS[kind] then return with_kind(kind) end
  if kind then
    return util.notify('WC3: unknown kind ' .. kind
      .. ' (unit, ability, item, upgrade, doodad, destructable)', vim.log.levels.WARN)
  end
  pick.select(STANDARD_ORDER,
    { prompt = 'Standard objects of which kind:' }, function(picked)
      if picked then with_kind(picked) end
    end)
end

--- The project's entry for rawcode `code` (last root wins), or nil.
--- Starts the server when needed.
function M.find_project_entry(manifest_path, code)
  if not ensure_server() then return nil end
  local found = nil
  for _, e in ipairs(entries_for_project(manifest_path)) do
    if e.code == code then found = e end
  end
  return found
end

function M.open_entry(e)
  return open_entry(e)
end

--- `:Wc3ObjectStandards` kind completion.
function M.complete_kind(arglead)
  arglead = arglead or ''
  local out = {}
  for _, k in ipairs(STANDARD_ORDER) do
    if k:sub(1, #arglead) == arglead then out[#out + 1] = k end
  end
  return out
end

--- Rawcode completion for `:Wc3ObjectBrowser`/`:Wc3ObjectInfo`: the
--- current project's object rawcodes (re-enumerated per completion;
--- conversions are fast). A path-like arglead completes files.
function M.complete_rawcode(arglead)
  arglead = arglead or ''
  if arglead:find('/') or arglead:find('\\') then
    return vim.fn.getcompletion(arglead, 'file')
  end
  local _, path = util.id_and_path(vim.api.nvim_buf_get_name(0))
  local manifest_path = path ~= '' and util.manifest_of(path) or nil
  if not manifest_path then return {} end
  if not server.is_running() then
    local ok = server.ensure()
    if not ok then return {} end
  end
  local out, seen = {}, {}
  for _, e in ipairs(entries_for_project(manifest_path)) do
    if e.code:sub(1, #arglead) == arglead and not seen[e.code] then
      seen[e.code] = true
      out[#out + 1] = e.code
    end
  end
  table.sort(out)
  return out
end

return M
