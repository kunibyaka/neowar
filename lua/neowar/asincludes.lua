-- AngelScript `#include` graph (`:Wc3AsIncludes [file|project]`):
-- resolves each include like a build does (beside the including file,
-- then the project's code source folders and map roots), marks missing
-- includes, and shows `.as` files that no entry `war3map.as` reaches.

local util = require('neowar.util')
local manifest = require('neowar.manifest')
local pick = require('neowar.pick')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function norm_abs(path)
  path = vim.fs.normalize(path)
  return path
end

local function root_relative(root, p)
  if p:sub(1, 1) ~= '/' and not p:match('^%a:') then p = util.join(root, p) end
  return norm_abs(p)
end

local function rel_to_root(root, abs)
  local r = norm_abs(root)
  local p = norm_abs(abs)
  if p == r then return util.basename(p) end
  if p:sub(1, #r + 1) == r .. '/' then return p:sub(#r + 2) end
  return p
end

--- Parse `#include "..."` / `#include <...>` lines in `text`.
function M.scan_includes(text)
  local out = {}
  local line = 0
  for raw in ((text or '') .. '\n'):gmatch('([^\n]*)\n') do
    line = line + 1
    local s = raw:gsub('\r$', '')
    local t = s:match('^%s*#include%s*(.-)%s*$')
    if t then
      local name = t:match('^"([^"]*)"') or t:match('^<([^>]*)>')
      if name then out[#out + 1] = { line = line, name = name } end
    end
  end
  return out
end

--- Folders where an include may be found after the file's own folder:
--- `[code] sources=` plain folders/mask bases and `[map] root=` folders.
function M.base_dirs(manifest_path)
  local out, seen = {}, {}
  local function add(p)
    p = norm_abs(p)
    if seen[p] then return end
    local st = vim.uv.fs_stat(p)
    if st and st.type == 'directory' then
      seen[p] = true
      out[#out + 1] = p
    end
  end
  if manifest_path then
    local project = require('neowar.project')
    local root = util.dirname(manifest_path)
    local text = project.settings_text(manifest_path)
    for _, raw in ipairs(manifest.get(text, 'code', 'sources')) do
      local value = manifest.unvalue(raw)
      for part in (value .. ','):gmatch('([^,]*),') do
        part = trim(part)
        if part ~= '' then
          local prefix = part:match('^([^%*%?]*)') or ''
          prefix = prefix:gsub('[/\\]+$', '')
          if prefix ~= '' then add(root_relative(root, prefix)) end
        end
      end
    end
    for _, raw in ipairs(manifest.get(text, 'map', 'root')) do
      local v = manifest.unvalue(raw)
      if v ~= '' then add(root_relative(root, v)) end
    end
    if #out == 0 then add(root) end
  end
  return out
end

--- Resolve `include` from `from_abs`: beside the file first, then the
--- project's source/map-root folders. Returns an existing file path or nil.
function M.resolve_include(include, from_abs, bases)
  local name = tostring(include or ''):gsub('\\\\', '/'):gsub('\\', '/')
  name = name:gsub('^/+', '')
  local candidates = { norm_abs(util.join(util.dirname(from_abs), name)) }
  for _, base in ipairs(bases or {}) do
    candidates[#candidates + 1] = norm_abs(util.join(base, name))
  end
  for _, p in ipairs(candidates) do
    local st = vim.uv.fs_stat(p)
    if st and st.type == 'file' then return p end
  end
  return nil
end

--- Build the include graph for `root`.
function M.model(root, manifest_path)
  root = norm_abs(root)
  local as_files = require('neowar.ujapi').scan_as_files(root)
  local bases = M.base_dirs(manifest_path)
  if #bases == 0 then bases = { root } end
  local records = {}
  for _, rel in ipairs(as_files) do
    records[rel] = { rel = rel, abs = norm_abs(util.join(root, rel)) }
  end
  for _, rel in ipairs(as_files) do
    local rec = records[rel]
    local text = util.read_file(rec.abs) or ''
    rec.includes = {}
    for _, inc in ipairs(M.scan_includes(text)) do
      local target_abs = M.resolve_include(inc.name, rec.abs, bases)
      local target_rel = nil
      if target_abs then
        target_rel = rel_to_root(root, target_abs)
        -- Prefer the scanned relative path when the resolved path is in project.
        if not records[target_rel] then
          for r2, rec2 in pairs(records) do
            if norm_abs(rec2.abs) == norm_abs(target_abs) then target_rel = r2 break end
          end
        end
      end
      rec.includes[#rec.includes + 1] = {
        line = inc.line, name = inc.name,
        target = target_rel, abs = target_abs, missing = target_abs == nil,
      }
    end
  end
  local reachable = {}
  local function visit(rel)
    if reachable[rel] then return end
    reachable[rel] = true
    local rec = records[rel]
    if not rec then return end
    for _, inc in ipairs(rec.includes) do
      if inc.target and records[inc.target] then visit(inc.target) end
    end
  end
  for _, rel in ipairs(as_files) do
    if util.basename(rel):lower() == 'war3map.as' then visit(rel) end
  end
  for _, rel in ipairs(as_files) do
    local rec = records[rel]
    rec.is_entry = util.basename(rel):lower() == 'war3map.as'
    rec.reachable = reachable[rel] == true
    rec.status = rec.is_entry and 'entry' or (rec.reachable and 'included' or 'stray')
  end
  return { root = root, manifest = manifest_path, files = as_files, records = records, bases = bases }
end
M._model = M.model

local function count_missing(rec)
  local n = 0
  for _, inc in ipairs(rec.includes or {}) do if inc.missing then n = n + 1 end end
  return n
end

local function file_label(rec)
  local n = #(rec.includes or {})
  local miss = count_missing(rec)
  return ('[%s] %s  (%d include%s%s)'):format(rec.status, rec.rel, n, n == 1 and '' or 's',
    miss > 0 and (', ' .. miss .. ' MISSING') or '')
end

local function open_file(path, line)
  vim.cmd.edit(vim.fn.fnameescape(path))
  if line and line > 1 then
    pcall(vim.api.nvim_win_set_cursor, 0, { line, 0 })
    pcall(vim.cmd, 'normal! zz')
  end
end

local function show_focus(model, rec)
  local incs = rec.includes or {}
  if #incs == 0 then
    return util.info(('WC3: %s has no #include lines.'):format(rec.rel))
  end
  pick.select(incs, {
    prompt = ('WC3 #includes of %s — %d'):format(rec.rel, #incs),
    format_item = function(inc)
      local target = inc.missing and 'MISSING' or tostring(inc.target or inc.abs)
      return ('line %-4d #include "%s"  ->  %s'):format(inc.line, inc.name, target)
    end,
    preview = function(inc)
      local lines = {
        'from:    ' .. rec.abs,
        ('line:    %d'):format(inc.line),
        'include: ' .. inc.name,
        '',
        inc.missing and 'MISSING: not found beside the file or in the sources/map roots'
          or ('resolved: ' .. tostring(inc.target or '')),
      }
      if inc.abs then lines[#lines + 1] = 'path:    ' .. inc.abs end
      lines[#lines + 1] = ''
      lines[#lines + 1] = inc.missing and 'Enter: (no file to open)'
        or 'Enter: open the included file'
      return lines
    end,
    preview_title = 'Include',
  }, function(inc)
    if not inc then return end
    if inc.missing or not inc.abs then
      return util.notify(('WC3: missing include %q in %s'):format(inc.name, rec.rel),
        vim.log.levels.WARN)
    end
    open_file(inc.abs, 1)
  end)
end

local function show_project(model)
  local items = {}
  for _, rel in ipairs(model.files) do
    local rec = model.records[rel]
    if rec then items[#items + 1] = rec end
  end
  if #items == 0 then
    return util.info('WC3: no .as files in ' .. model.root)
  end
  local missing_total = 0
  for _, rec in ipairs(items) do missing_total = missing_total + count_missing(rec) end
  pick.select(items, {
    prompt = ('WC3 AngelScript files — %d%s'):format(#items,
      missing_total > 0 and (', ' .. missing_total .. ' missing include(s)') or ''),
    format_item = file_label,
    preview = function(rec)
      local lines = {
        rec.abs,
        '',
        'status: ' .. rec.status .. (rec.is_entry and ' (war3map.as entry)' or
          (rec.reachable and ' (included by an entry)' or ' (not included by any entry)')),
        ('includes: %d%s'):format(#(rec.includes or {}),
          count_missing(rec) > 0 and (', ' .. count_missing(rec) .. ' missing') or ''),
      }
      if #(rec.includes or {}) > 0 then
        lines[#lines + 1] = ''
        for _, inc in ipairs(rec.includes) do
          lines[#lines + 1] = ('  line %d: #include "%s" -> %s'):format(inc.line, inc.name,
            inc.missing and 'MISSING' or tostring(inc.target or inc.abs))
        end
      end
      lines[#lines + 1] = ''
      lines[#lines + 1] = 'Enter: open this file'
      return lines
    end,
    preview_title = 'AngelScript file',
  }, function(rec)
    if rec then open_file(rec.abs, 1) end
  end)
end

--- `:Wc3AsIncludes [file|project] [--project]`.
function M.open(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local explicit, force_project = nil, false
  for _, t in ipairs(args or {}) do
    if t == '--project' then force_project = true
    elseif t ~= '' and not explicit then explicit = t end
  end
  local project = require('neowar.project')
  local cur_name = vim.api.nvim_buf_get_name(0)
  local _, cur_path = util.id_and_path(cur_name)
  local focus_abs, root, manifest_path = nil, nil, nil
  local function set_from_path(p)
    local st = vim.uv.fs_stat(p)
    if st and st.type == 'file' and util.ext_of(p):lower() == 'as' and not force_project then
      focus_abs = norm_abs(p)
      manifest_path = util.manifest_of(focus_abs)
      root = manifest_path and util.dirname(manifest_path) or util.dirname(focus_abs)
    else
      manifest_path = util.manifest_of(p)
      if manifest_path then
        root = util.dirname(manifest_path)
      elseif st and st.type == 'directory' then
        root = norm_abs(p)
      end
    end
  end
  if explicit then
    set_from_path(vim.fn.expand(explicit))
  else
    if cur_path ~= '' and cur_path ~= nil and util.ext_of(cur_path):lower() == 'as' and not force_project then
      set_from_path(cur_path)
    else
      manifest_path = project.manifest_of(nil) or util.manifest_of(vim.uv.cwd())
      if manifest_path then root = util.dirname(manifest_path)
      elseif cur_path ~= '' and cur_path ~= nil then root = util.dirname(cur_path) end
    end
  end
  if not root then
    return util.notify('WC3: no project or .as file found for :Wc3AsIncludes.', vim.log.levels.WARN)
  end
  local model = M.model(root, manifest_path)
  if focus_abs then
    local rec = nil
    for _, r in pairs(model.records) do
      if norm_abs(r.abs) == norm_abs(focus_abs) then rec = r break end
    end
    if not rec then
      -- A file outside the scanned root: inspect its includes directly.
      rec = { rel = util.basename(focus_abs), abs = norm_abs(focus_abs), includes = {} }
      local text = util.read_file(focus_abs) or ''
      local bases = #(model.bases or {}) > 0 and model.bases or { root }
      for _, inc in ipairs(M.scan_includes(text)) do
        local target_abs = M.resolve_include(inc.name, rec.abs, bases)
        rec.includes[#rec.includes + 1] = {
          line = inc.line, name = inc.name,
          target = target_abs and rel_to_root(root, target_abs) or nil,
          abs = target_abs, missing = target_abs == nil,
        }
      end
    end
    return show_focus(model, rec)
  end
  return show_project(model)
end

M._show_focus = show_focus
M._show_project = show_project

return M
