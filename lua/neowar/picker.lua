-- The plugin's top-level pickers (`:Wc3PickProject`, ...), over
-- `neowar.pick` (Telescope when installed, else `vim.ui.select`).

local project = require('neowar.project')
local manifest = require('neowar.manifest')
local util = require('neowar.util')

local pick = require('neowar.pick')

local M = {}

--- Preview lines of a `wc3.bni` (capped at `most` lines).
local function manifest_preview(path, most)
  local text = util.read_file(path) or ''
  local lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
  most = most or 300
  if #lines > most then
    lines = vim.list_slice(lines, 1, most)
    lines[#lines + 1] = ('… (%d more lines)'):format(#lines)
  end
  return lines
end
M.manifest_preview = manifest_preview

local function stat_preview(path)
  local lines = { path }
  local st = vim.uv.fs_stat(path)
  if st then
    lines[#lines + 1] = ('size: %d bytes, modified: %s'):format(st.size or 0,
      os.date('%Y-%m-%d %H:%M:%S', math.floor(st.mtime or 0)))
  end
  return lines
end

function M.projects(opts, cb)
  opts = opts or {}
  local all = project.manifests(opts.root or vim.uv.cwd(), 200)
  if #all == 0 then
    util.notify('WC3: no wc3.bni projects found.', vim.log.levels.WARN)
    if cb then cb(nil) end
    return
  end
  pick.select(all, {
    prompt = opts.prompt or 'WC3 projects',
    preview = function(path) return manifest_preview(path) end,
    preview_title = 'wc3.bni',
  }, function(choice)
    if cb then cb(choice) end
  end)
end

function M.open_project()
  M.projects({ prompt = 'Open WC3 project' }, function(choice)
    if choice then vim.cmd.edit(vim.fn.fnameescape(choice)) end
  end)
end

function M.builds(opts, cb)
  opts = opts or {}
  project.pick_manifest(opts.manifest, 'Build which project?', function(manifest_path)
    if not manifest_path then if cb then cb(nil) end return end
    local text = util.read_file(manifest_path) or ''
    local builds = manifest.builds_of(text)
    local labels = {}
    for _, b in ipairs(builds) do
      labels[#labels + 1] = (b.name and b.name ~= '') and b.name or '(default)'
    end
    if #labels == 0 then labels = { '(default)' } end
    pick.select(labels, { prompt = 'WC3 build target' }, function(choice)
      if not choice then if cb then cb(nil) end return end
      if choice == '(default)' then choice = '' end
      if cb then cb(choice, manifest_path) end
    end)
  end)
end

function M.build()
  M.builds({}, function(name, manifest_path)
    if not manifest_path then return end
    require('neowar.commands').build(manifest_path, name)
  end)
end

function M.maps()
  require('neowar.commands').maps()
end

function M.objects()
  require('neowar.commands').object_browser(nil)
end

function M.maps_picker()
  local all = vim.fs.find(function(name)
    return name:match('%.w3x$') or name:match('%.w3m$')
  end, { path = vim.uv.cwd(), type = 'file', limit = 200 })
  if #all == 0 then
    util.notify('WC3: no .w3x/.w3m maps found under cwd.', vim.log.levels.WARN)
    return
  end
  pick.select(all, {
    prompt = 'WC3 maps',
    preview = stat_preview,
    preview_title = 'Map',
  }, function(choice)
    if choice then vim.cmd.edit(vim.fn.fnameescape(choice)) end
  end)
end

local function collect_object_entries()
  local manifest_path = project.manifest_of(nil)
  if not manifest_path then return {} end
  local text = util.read_file(manifest_path) or ''
  local roots = manifest.get(text, 'map', 'root')
  local out = {}
  local seen = {}
  local function add_from_file(path)
    local data = util.read_file(path)
    if not data then return end
    local ext = util.ext_of(path)
    if not ext:match('^w3%w$') then return end
    for code in data:gmatch('%[([%w][%w][%w][%w])%]') do
      local key = code .. '\0' .. path
      if not seen[key] then
        seen[key] = true
        out[#out + 1] = { code = code, path = path, label = code .. '  ' .. vim.fn.fnamemodify(path, ':.') }
      end
    end
  end
  for _, root in ipairs(roots) do
    local abs = root
    if abs:sub(1, 1) ~= '/' then abs = util.join(util.dirname(manifest_path), abs) end
    local files = vim.fs.find(function(name) return name:match('^war3map%.w3%w$') or name:match('%.w3%w$') end, { path = abs, type = 'file', limit = 200 })
    for _, f in ipairs(files) do add_from_file(f) end
  end
  table.sort(out, function(a, b) return a.label < b.label end)
  return out
end

function M.object_codes()
  local entries = collect_object_entries()
  if #entries == 0 then
    util.notify('WC3: no object entries found in project map roots.', vim.log.levels.WARN)
    return
  end
  pick.select(entries, {
    prompt = 'WC3 objects',
    format_item = function(it) return it.label end,
    preview = function(it)
      local st = vim.uv.fs_stat(it.path)
      return {
        'rawcode:  ' .. it.code,
        'file:     ' .. it.path,
        st and ('size:     ' .. tostring(st.size) .. ' bytes') or '',
        '',
        'Enter: edit this object\'s fields',
      }
    end,
    preview_title = 'Object',
  }, function(choice)
    if not choice then return end
    require('neowar.objeditor').open({ path = choice.path }, choice.code)
  end)
end

function M.pick()
  local items = {
    { label = 'Projects', fn = M.open_project },
    { label = 'Builds', fn = M.build },
    { label = 'Maps', fn = M.maps_picker },
    { label = 'Objects (browser)', fn = M.objects },
    { label = 'Objects (rawcodes)', fn = M.object_codes },
    { label = 'Map list (commands)', fn = M.maps },
    { label = 'Screen transitions', fn = function() require('neowar.transitions').open({}) end },
    { label = 'MCP tool (wc3 mcp)', fn = function() require('neowar.cli').tool({}) end },
    { label = 'Game folders (wc3 game)', fn = function() require('neowar.cli').game_check({}) end },
  }
  table.insert(items, { label = 'Test map', fn = function() require('neowar.commands').test_map(nil) end })
  table.insert(items, { label = 'Test last map', fn = function() require('neowar.commands').test_map_last() end })
  pick.select(vim.tbl_map(function(it) return it.label end, items), { prompt = 'WC3 pick' }, function(choice)
    if not choice then return end
    for _, it in ipairs(items) do
      if it.label == choice then return it.fn() end
    end
  end)
end

return M
