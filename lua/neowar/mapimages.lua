-- Map images and derived map files:
--   :Wc3MapImage [terrain|pathing] [--map=..] [--scale=N]
--       [--show=regions,units,bounds|flag] [--region=x,y,w,h]
--       [--out=file.png] [--no-open]
--       renders `w3e_image` / `wpm_image` through `wc3 mcp` (the CLI drops
--       pictures), writes the PNG under `.wc3/images/` and opens it.
--   :Wc3MapDerive [--what=pathing,minimap,icons,shadows]
--       [--into=root] [--project=..] [project]
--       regenerates World Editor's derived files (`map_derive`).

local util = require('neowar.util')
local project = require('neowar.project')
local manifest = require('neowar.manifest')
local maptarget = require('neowar.maptarget')
local agent = require('neowar.agent')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function split_commas(s)
  local out = {}
  for p in (tostring(s or '') .. ','):gmatch('([^,]*),') do
    p = trim(p)
    if p ~= '' then out[#out + 1] = p end
  end
  return out
end

local function content_text(content)
  local parts = {}
  for _, c in ipairs(content or {}) do
    if type(c) == 'table' and c.type == 'text' and type(c.text) == 'string' then
      parts[#parts + 1] = c.text
    end
  end
  return table.concat(parts, '\n')
end
M._content_text = content_text

local function content_image(content)
  for _, c in ipairs(content or {}) do
    if type(c) == 'table' and c.type == 'image' and type(c.data) == 'string' then
      return c
    end
  end
  return nil
end
M._content_image = content_image

local function parse_map_image_args(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local rest, map_opt = maptarget.take_map_arg(args or {})
  local opts = { kind = 'terrain' }
  for _, t in ipairs(rest) do
    local v
    if t == 'terrain' or t == 'pathing' then
      opts.kind = t
    else
      v = t:match('^%-%-scale=(%d+)$')
      if v then opts.scale = math.max(1, tonumber(v))
      else
        v = t:match('^%-%-show=(.+)$')
        if v then opts.show = v
        else
          v = t:match('^%-%-region=(.+)$')
          if v then opts.region = split_commas(v)
          else
            v = t:match('^%-%-out=(.+)$')
            if v then opts.out = v
            else
              v = t:match('^%-%-map=(.+)$')
              if v then map_opt = v
              elseif t == '--no-open' then opts.no_open = true
              elseif t ~= '' then opts.kind = t end
            end
          end
        end
      end
    end
  end
  return opts, map_opt
end
M._parse_args = parse_map_image_args

local function open_with_viewer(path)
  return agent.open_external(path)
end

--- `:Wc3MapImage [terrain|pathing] ...`.
function M.map_image(args)
  local opts, map_opt = parse_map_image_args(args)
  if opts.kind ~= 'terrain' and opts.kind ~= 'pathing' then
    return util.notify('WC3: map image kind is terrain or pathing (got ' .. tostring(opts.kind) .. ').', vim.log.levels.WARN)
  end
  local is_terrain = opts.kind == 'terrain'
  local member = is_terrain and 'war3map.w3e' or 'war3map.wpm'
  local target = maptarget.resolve(member, map_opt)
  if not target then
    return util.notify(('WC3: no map found for %s (open a map/project or pass --map=<map.w3x>).'):format(member),
      vim.log.levels.WARN)
  end
  local targs = maptarget.tool_args(target, is_terrain, {})
  if opts.scale then targs.scale = opts.scale end
  local shown = opts.show and split_commas(opts.show) or {}
  if is_terrain then
    if #shown > 0 then
      local valid = {}
      for _, s in ipairs(shown) do
        if s == 'regions' or s == 'units' or s == 'bounds' then valid[#valid + 1] = s end
      end
      if #valid > 0 then targs.show = valid end
    end
  else
    if #shown > 0 and shown[1]:lower() ~= 'pathing' then
      local n = tonumber(shown[1])
      targs.show = n or shown[1]
    end
    if opts.region then
      if #opts.region ~= 4 then
        return util.error('WC3: map image: --region needs x,y,width,height')
      end
      local nums = {}
      for i = 1, 4 do
        nums[i] = tonumber(opts.region[i])
        if not nums[i] then return util.error('WC3: map image: --region values must be numbers') end
      end
      targs.x, targs.y, targs.width, targs.height = nums[1], nums[2], nums[3], nums[4]
    end
  end
  local tool = is_terrain and 'w3e_image' or 'wpm_image'
  local cwd = maptarget.cwd(target)
  agent.call_tool_content(tool, targs, { cwd = cwd }, function(res, err)
    if err then return util.error(('WC3: %s image: %s'):format(opts.kind, tostring(err))) end
    local content = res and res.content or {}
    local img = content_image(content)
    local text = content_text(content)
    if not img then
      return util.error(('WC3: %s image: the tool gave no picture%s'):format(opts.kind,
        text ~= '' and (' — ' .. text) or ''))
    end
    local ok, bytes = pcall(vim.base64.decode, img.data)
    if not ok or type(bytes) ~= 'string' then
      return util.error('WC3: map image: bad base64 picture data')
    end
    local out
    if opts.out and opts.out ~= '' then
      out = maptarget.abs(opts.out)
    else
      local base = target.project and util.dirname(target.project)
        or (target.path and util.dirname(target.path))
        or (target.archive and util.dirname(target.archive))
        or vim.uv.cwd()
      out = util.join(base, '.wc3', 'images', opts.kind .. '.png')
    end
    local written, werr = util.write_file(out, bytes)
    if not written then
      return util.error('WC3: map image: ' .. tostring(werr))
    end
    local first = trim((text:match('^[^\n]*') or ''))
    util.info(('WC3: %s image written to %s%s'):format(opts.kind, out,
      first ~= '' and (' — ' .. first) or ''))
    if not opts.no_open then open_with_viewer(out) end
  end)
end

-- ------------------------------------------------------------ map derive

local function parse_map_derive_args(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local rest = {}
  local opts = {}
  for _, t in ipairs(args or {}) do
    local v = t:match('^%-%-what=(.+)$')
    if v then
      opts.what = split_commas(v)
    else
      v = t:match('^%-%-into=(.+)$')
      if v then opts.into = v
      else
        v = t:match('^%-%-project=(.+)$')
        if v then opts.project = v
        else
          rest[#rest + 1] = t
        end
      end
    end
  end
  if not opts.project and rest[1] and rest[1] ~= '' then opts.project = rest[1] end
  return opts
end
M._parse_derive_args = parse_map_derive_args

local function auto_into(manifest_path)
  local root = util.dirname(manifest_path)
  local text = project.settings_text(manifest_path)
  local roots = manifest.get(text, 'map', 'root')
  for i = #roots, 1, -1 do
    local raw = manifest.unvalue(roots[i])
    if raw ~= '' then
      local p = raw
      if p:sub(1, 1) ~= '/' and not p:match('^%a:') then p = util.join(root, p) end
      p = vim.fs.normalize(p)
      local st = vim.uv.fs_stat(p)
      if st and st.type == 'directory' then
        return raw
      end
    end
  end
  return nil
end
M._auto_into = auto_into

--- `:Wc3MapDerive [--what=..] [--into=root] [--project=..] [project]`.
function M.map_derive(args)
  local opts = parse_map_derive_args(args)
  project.pick_manifest(opts.project, 'Derive the map files of which project?', function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    local targs = { project = root }
    if opts.what and #opts.what > 0 then targs.what = opts.what end
    local into = opts.into
    if (not into or into == '') then into = auto_into(manifest_path) end
    if into and into ~= '' then targs.into = into end
    agent.call_tool('map_derive', targs, { cwd = root }, function(res, err)
      if err then return util.error('WC3: map derive: ' .. tostring(err)) end
      local written = {}
      if type(res) == 'table' then
        local w = res.written
        if type(w) == 'table' then
          for _, p in ipairs(w) do
            if type(p) == 'string' then written[#written + 1] = p end
          end
        elseif type(w) == 'string' and w ~= '' then
          written[1] = w
        end
      end
      if #written == 0 then
        return util.info('WC3: map derive: nothing to write.')
      end
      local names = {}
      local prefix = root:gsub('/$', '') .. '/'
      for _, p in ipairs(written) do
        local shown = p
        if shown:sub(1, #prefix) == prefix then shown = shown:sub(#prefix + 1) end
        names[#names + 1] = shown
      end
      util.info(('WC3: derived %d file(s): %s'):format(#names, table.concat(names, ', ')))
    end)
  end)
end

return M
