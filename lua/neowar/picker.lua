-- Small pickers over vim.ui.select (works with dressing.nvim /
-- telescope-ui-select). No hard Telescope dependency.

local project = require('neowar.project')
local manifest = require('neowar.manifest')
local util = require('neowar.util')

local M = {}

function M.projects(opts, cb)
  opts = opts or {}
  local all = project.manifests(opts.root or vim.uv.cwd(), 200)
  if #all == 0 then
    util.notify('WC3: no wc3.bni projects found.', vim.log.levels.WARN)
    if cb then cb(nil) end
    return
  end
  vim.ui.select(all, { prompt = opts.prompt or 'WC3 projects' }, function(choice)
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
    vim.ui.select(labels, { prompt = 'WC3 build target' }, function(choice)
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
  vim.ui.select(all, { prompt = 'WC3 maps' }, function(choice)
    if choice then vim.cmd.edit(vim.fn.fnameescape(choice)) end
  end)
end

function M.pick()
  local items = {
    { label = 'Projects', fn = M.open_project },
    { label = 'Builds', fn = M.build },
    { label = 'Maps', fn = M.maps_picker },
    { label = 'Objects', fn = M.objects },
    { label = 'Map list (commands)', fn = M.maps },
  }
  table.insert(items, { label = 'Test map', fn = function() require('neowar.commands').test_map(nil) end })
  table.insert(items, { label = 'Test last map', fn = function() require('neowar.commands').test_map_last() end })
  vim.ui.select(vim.tbl_map(function(it) return it.label end, items), { prompt = 'WC3 pick' }, function(choice)
    if not choice then return end
    for _, it in ipairs(items) do
      if it.label == choice then return it.fn() end
    end
  end)
end

return M
