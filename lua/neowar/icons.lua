-- Icon tools:
--   :Wc3IconSets [project] — the icon sets available to a project
--   (`wc3 tool icon_sets`: sets, parameters, variants, issues; Enter
--   copies the set name).
--   :Wc3IconPreview [file] [--set=name] [--params=k=v,...] [--out=dir]
--   — renders an image as icon variants through `wc3 mcp`
--   (`icon_preview`), writes the PNGs under `.wc3/icons/<name>/` and
--   opens a picked variant in the image viewer.

local util = require('neowar.util')
local project = require('neowar.project')
local pick = require('neowar.pick')
local agent = require('neowar.agent')

local M = {}

local IMAGE_EXTS = {
  blp = true, dds = true, tga = true, png = true, jpg = true, jpeg = true,
}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function abs(path)
  path = vim.fn.expand(path)
  if path:sub(1, 1) ~= '/' and not path:match('^%a:') then
    path = util.join(vim.uv.cwd(), path)
  end
  return vim.fs.normalize(path)
end

local function split_commas(s)
  local out = {}
  for p in (tostring(s or '') .. ','):gmatch('([^,]*),') do
    p = trim(p)
    if p ~= '' then out[#out + 1] = p end
  end
  return out
end

local function list_text(v)
  if type(v) ~= 'table' then return tostring(v or '') end
  local out = {}
  for _, x in ipairs(v) do out[#out + 1] = tostring(x) end
  return table.concat(out, ', ')
end

-- ------------------------------------------------------------ icon sets

local function set_label(it, default)
  local parts = { tostring(it.name or '?') }
  if it.title and it.title ~= '' then parts[#parts + 1] = it.title end
  if it.own then parts[#parts + 1] = '[project]' end
  if default and it.name == default then parts[#parts + 1] = '[default]' end
  if type(it.issues) == 'table' and #it.issues > 0 then
    parts[#parts + 1] = ('[%d issue(s)]'):format(#it.issues)
  end
  return table.concat(parts, '  ')
end

local function set_preview(it, res)
  local lines = {
    tostring(it.name or '?') .. (it.title and it.title ~= '' and ('  —  ' .. it.title) or ''),
    '',
    'name:    ' .. tostring(it.name or '?'),
    'title:   ' .. tostring(it.title or ''),
    'own:     ' .. tostring(it.own),
    'default: ' .. tostring(res and res.default == it.name or false),
    'source:  ' .. tostring(res and res.source or ''),
    'quality: ' .. tostring(res and res.quality or ''),
    '',
  }
  local params = type(it.params) == 'table' and it.params or {}
  if #params == 0 then
    lines[#lines + 1] = 'parameters: (none)'
  else
    lines[#lines + 1] = 'parameters:'
    for _, p in ipairs(params) do
      lines[#lines + 1] = ('  %s: default=%s%s'):format(
        tostring(p.name or '?'), tostring(p.default or ''),
        type(p.values) == 'table' and #p.values > 0 and (' values: ' .. list_text(p.values)) or '')
    end
  end
  local variants = type(it.variants) == 'table' and it.variants or {}
  lines[#lines + 1] = ''
  lines[#lines + 1] = ('variants (%d):'):format(#variants)
  for _, v in ipairs(variants) do
    lines[#lines + 1] = ('  %-12s %s'):format(tostring(v.name or '?'), tostring(v.path or ''))
  end
  local issues = type(it.issues) == 'table' and it.issues or {}
  if #issues > 0 then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'issues:'
    for _, issue in ipairs(issues) do
      lines[#lines + 1] = '  ' .. tostring(issue)
    end
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'Enter: copy the set name'
  return lines
end

--- `:Wc3IconSets [project]`.
function M.icon_sets(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local arg = nil
  for _, t in ipairs(args or {}) do
    local v = t:match('^%-%-project=(.+)$')
    if v then arg = v elseif t ~= '' and not arg then arg = t end
  end
  project.pick_manifest(arg, 'Icon sets of which project?', function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    agent.call_tool('icon_sets', { project = root }, { cwd = root }, function(res, err)
      if err then return util.error('WC3: icon sets: ' .. tostring(err)) end
      if type(res) ~= 'table' or type(res.sets) ~= 'table' then
        return util.error('WC3: icon sets: the tool gave no set list.')
      end
      local sets = res.sets
      if #sets == 0 then
        return util.info('WC3: the project has no icon sets.')
      end
      pick.select(sets, {
        prompt = ('WC3 icon sets — %d (default %s)'):format(#sets, tostring(res.default or '?')),
        format_item = function(it) return set_label(it, res.default) end,
        preview = function(it) return set_preview(it, res) end,
        preview_title = 'Icon set',
      }, function(it)
        if not it then return end
        vim.fn.setreg('"', it.name)
        util.info('WC3: copied icon set name ' .. tostring(it.name))
      end)
    end)
  end)
end

-- ------------------------------------------------------------ icon preview

local function parse_preview_args(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local opts = {}
  for _, t in ipairs(args or {}) do
    local v = t:match('^%-%-from=(.+)$')
    if v then
      opts.from = v
    else
      v = t:match('^%-%-set=(.+)$')
      if v then
        opts.set = v
      else
        v = t:match('^%-%-out=(.+)$')
        if v then
          opts.out = v
        else
          v = t:match('^%-%-params=(.+)$')
          if v then
            opts.params = {}
            for _, kv in ipairs(split_commas(v)) do
              local k, val = kv:match('^([^=]+)=(.*)$')
              if k then opts.params[trim(k)] = trim(val) end
            end
          elseif t ~= '' and not opts.from then
            opts.from = t
          end
        end
      end
    end
  end
  return opts
end
M._parse_args = parse_preview_args

local function parse_content(content)
  local header = nil
  local entries = {}
  local current = nil
  for _, c in ipairs(content or {}) do
    if type(c) == 'table' then
      if c.type == 'text' and type(c.text) == 'string' then
        if header == nil then
          header = trim(c.text)
        else
          local name, rest = c.text:match('^([^:]+):%s*(.*)$')
          if name then
            current = { name = trim(name), detail = trim(rest) }
            entries[#entries + 1] = current
          elseif current then
            current.detail = current.detail ~= '' and (current.detail .. '\n' .. trim(c.text)) or trim(c.text)
          end
        end
      elseif c.type == 'image' and type(c.data) == 'string' then
        if current then
          current.image = c.data
        else
          current = { name = 'image', detail = '', image = c.data }
          entries[#entries + 1] = current
        end
      end
    end
  end
  return header or '', entries
end
M._parse_content = parse_content

local function safe_name(s)
  s = tostring(s or 'variant'):gsub('[^%w_%-%.]', '_')
  if s == '' then s = 'variant' end
  return s
end

local function base_dir_for(src, opts)
  if opts.out and opts.out ~= '' then return abs(opts.out) end
  local mf = util.manifest_of(src)
  local root = mf and util.dirname(mf) or util.dirname(src)
  local ext = util.ext_of(src)
  local base = util.basename(src)
  local stem = ext ~= '' and base:sub(1, #base - #ext - 1) or base
  return util.join(root, '.wc3', 'icons', stem)
end

--- `:Wc3IconPreview [file] [--set=name] [--params=k=v,...] [--out=dir]`.
function M.icon_preview(args)
  local opts = parse_preview_args(args)
  local src
  if opts.from and opts.from ~= '' then
    src = abs(opts.from)
  else
    local name = vim.api.nvim_buf_get_name(0)
    local _, path = util.id_and_path(name)
    if path ~= '' and IMAGE_EXTS[util.ext_of(path)] then src = path end
  end
  if not src then
    return util.notify('WC3: open an image or pass a file: :Wc3IconPreview <image>.',
      vim.log.levels.WARN)
  end
  local st = vim.uv.fs_stat(src)
  if not st or st.type ~= 'file' then
    return util.error('WC3: icon preview: cannot read ' .. src)
  end
  local targs = { path = src }
  if opts.set and opts.set ~= '' then targs.set = opts.set end
  if opts.params and next(opts.params) ~= nil then targs.params = opts.params end
  agent.call_tool_content('icon_preview', targs, { cwd = util.dirname(src) }, function(res, err)
    if err then return util.error('WC3: icon preview: ' .. tostring(err)) end
    local header, entries = parse_content(res and res.content or {})
    if #entries == 0 then
      return util.error('WC3: icon preview: the tool gave no variants' .. (header ~= '' and (' — ' .. header) or ''))
    end
    local dir = base_dir_for(src, opts)
    vim.fn.mkdir(dir, 'p')
    local written = 0
    for _, e in ipairs(entries) do
      if e.image then
        local ok, bytes = pcall(vim.base64.decode, e.image)
        if ok and type(bytes) == 'string' then
          local path = util.join(dir, safe_name(e.name) .. '.png')
          if util.write_file(path, bytes) then
            e.file = path
            written = written + 1
          end
        end
      end
    end
    if written > 0 then
      util.info(('WC3: icon preview: wrote %d image(s) to %s'):format(written, dir))
    end
    pick.select(entries, {
      prompt = ('WC3 icon preview — %s%s'):format(util.basename(src),
        opts.set and opts.set ~= '' and (' (set ' .. opts.set .. ')') or ''),
      format_item = function(it)
        local s = ('%-12s %s'):format(tostring(it.name or '?'), tostring(it.detail or ''))
        if it.file then s = s .. '  [preview: ' .. it.file .. ']' end
        return s
      end,
      preview = function(it)
        local lines = {
          header,
          '',
          'variant: ' .. tostring(it.name or '?'),
          'target:  ' .. tostring(it.detail or ''),
        }
        if it.file then
          lines[#lines + 1] = 'written: ' .. it.file
          lines[#lines + 1] = ''
          lines[#lines + 1] = 'Enter: open the preview image in the image viewer'
        else
          if not it.image then
            lines[#lines + 1] = ''
            lines[#lines + 1] = '(this variant could not be made)'
          end
        end
        return lines
      end,
      preview_title = 'Icon preview',
    }, function(it)
      if not it then return end
      if it.file then
        agent.open_external(it.file)
      else
        util.notify('WC3: no preview image for variant ' .. tostring(it.name or '?'), vim.log.levels.WARN)
      end
    end)
  end)
end

return M
