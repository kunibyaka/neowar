-- Missing asset audit (`:Wc3MissingAssets`, alias `:Wc3AssetAudit`):
-- `wc3 tool game_missing` finds paths a map names (object data
-- models/icons/textures, sound files, script literals) that neither
-- the map's imports/roots nor the game's files have. Results go to the
-- quickfix list and a picker (Enter copies the missing path).

local util = require('neowar.util')
local project = require('neowar.project')
local manifest = require('neowar.manifest')
local pick = require('neowar.pick')
local agent = require('neowar.agent')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function map_dirs(manifest_path)
  local root = util.dirname(manifest_path)
  local text = project.settings_text(manifest_path)
  local roots = manifest.get(text, 'map', 'root')
  local out = {}
  for i = #roots, 1, -1 do
    local v = manifest.unvalue(roots[i])
    if v ~= '' then
      local p = v
      if p:sub(1, 1) ~= '/' and not p:match('^%a:') then p = util.join(root, p) end
      p = vim.fs.normalize(p)
      local st = vim.uv.fs_stat(p)
      if st and st.type == 'directory' then out[#out + 1] = p end
    end
  end
  return out
end
M._map_dirs = map_dirs

--- Best-effort filename/line for a missing asset's `at` description:
--- `war3map.w3u h000 Cool`, `war3map.w3s gg_snd_Rain` or
--- `war3map.j:12`. Returns path (if found) and line number.
local function locate_at(manifest_path, at)
  at = trim(at)
  if at == '' then return nil, 1 end
  local first, line = at:match('^([^:%s]+):(%d+)')
  if not first then first = at:match('^([^%s]+)') end
  line = tonumber(line) or 1
  if not first or first:sub(1, 7) ~= 'war3map' then return nil, 1 end
  local root = util.dirname(manifest_path)
  for _, dir in ipairs(map_dirs(manifest_path)) do
    local p = util.join(dir, first)
    local st = vim.uv.fs_stat(p)
    if st and st.type == 'file' then return p, line end
  end
  local p = util.join(root, first)
  local st = vim.uv.fs_stat(p)
  if st and st.type == 'file' then return p, line end
  return nil, line
end
M._locate_at = locate_at

local function item_text(m)
  return ('missing %s: %s — named at %s'):format(
    tostring(m.kind or 'asset'), tostring(m.path or '?'), tostring(m.at or '?'))
end

--- Quickfix items for `missing` of `manifest_path`.
function M.qf_items(manifest_path, missing)
  local items = {}
  for _, m in ipairs(missing or {}) do
    local file, line = locate_at(manifest_path, m.at)
    local item = { text = item_text(m), type = 'W' }
    if file then
      item.filename = file
      item.lnum = line
      item.col = 1
    end
    items[#items + 1] = item
  end
  return items
end

local function entry_label(m)
  return ('%-8s %s  ←  %s'):format(tostring(m.kind or '?'), tostring(m.path or '?'),
    tostring(m.at or '?'))
end

local function entry_preview(m)
  return {
    tostring(m.path or '?'),
    '',
    'kind:      ' .. tostring(m.kind or '?'),
    'named at:  ' .. tostring(m.at or '?'),
    '',
    'Not in the map\'s files/imports, its roots, or the game\'s files.',
    '',
    'Enter: copy the missing path',
  }
end

--- `:Wc3MissingAssets [project]`.
function M.missing_assets(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local arg = nil
  for _, t in ipairs(args or {}) do
    local v = t:match('^%-%-project=(.+)$')
    if v then
      arg = v
    elseif t ~= '' and not arg then
      arg = t
    end
  end
  project.pick_manifest(arg, 'Audit missing assets of which project?', function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    agent.call_tool('game_missing', { project = manifest_path }, { cwd = root }, function(res, err)
      if err then return util.error('WC3: missing assets: ' .. tostring(err)) end
      if type(res) ~= 'table' or type(res.missing) ~= 'table' then
        return util.error('WC3: missing assets: the tool gave no missing-asset list.')
      end
      local checked = tonumber(res.checked) or 0
      local missing = res.missing
      local items = M.qf_items(manifest_path, missing)
      vim.fn.setqflist({}, ' ', { title = 'WC3 Missing Assets', items = items })
      if #missing == 0 then
        return util.info(('WC3: checked %d named asset reference(s); none missing.'):format(checked))
      end
      util.notify(('WC3: %d missing asset(s) of %d checked; quickfix (:copen) and picker.'):format(
        #missing, checked), vim.log.levels.WARN)
      pick.select(missing, {
        prompt = ('WC3 missing assets — %d of %d checked'):format(#missing, checked),
        format_item = entry_label,
        preview = entry_preview,
        preview_title = 'Missing asset',
      }, function(m)
        if not m then return end
        vim.fn.setreg('"', m.path)
        util.info('WC3: copied missing path ' .. tostring(m.path))
      end)
    end)
  end)
end

return M
