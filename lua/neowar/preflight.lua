-- Pre-test check (`:Wc3Preflight [--no-build] [--build=name]
-- [--errors] [project]`): runs the project's build, code_check,
-- obj_check (map object data), slk_lint (project .slk files) and
-- game_missing, then writes every issue to one quickfix list and shows
-- a per-step report.

local util = require('neowar.util')
local project = require('neowar.project')
local manifest = require('neowar.manifest')
local agent = require('neowar.agent')
local audit = require('neowar.audit')

local M = {}

local OBJ_EXTS = { 'w3a', 'w3b', 'w3d', 'w3h', 'w3q', 'w3t', 'w3u' }
local OBJ_SET = {}
for _, e in ipairs(OBJ_EXTS) do OBJ_SET[e] = true end

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function lower(s)
  return tostring(s or ''):lower()
end

local function abs_under(root, p)
  p = tostring(p or '')
  if p:sub(1, 1) ~= '/' and not p:match('^%a:') then
    p = util.join(root, p)
  end
  return vim.fs.normalize(p)
end

local function parse_args(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local opts = {}
  local positional = {}
  for _, t in ipairs(args or {}) do
    local v = t:match('^%-%-build=(.+)$')
    if v then
      opts.build = v
    elseif t == '--no-build' then
      opts.no_build = true
    elseif t == '--errors' then
      opts.errors = true
    else
      v = t:match('^%-%-project=(.+)$')
      if v then
        opts.project = v
      elseif t ~= '' then
        positional[#positional + 1] = t
      end
    end
  end
  if not opts.project and positional[1] then opts.project = positional[1] end
  return opts
end
M._parse_args = parse_args

--- Map root directories and archives (highest first), from the
--- project's `[map] root=` settings.
local function map_roots(manifest_path)
  local root = util.dirname(manifest_path)
  local text = project.settings_text(manifest_path)
  local roots = manifest.get(text, 'map', 'root')
  local dirs, archives = {}, {}
  for i = #roots, 1, -1 do
    local v = manifest.unvalue(roots[i])
    if v ~= '' then
      local p = abs_under(root, v)
      local st = vim.uv.fs_stat(p)
      if st and st.type == 'directory' then
        dirs[#dirs + 1] = p
      elseif st and st.type == 'file'
        and (util.has_ext(p, 'w3x') or util.has_ext(p, 'w3m')) then
        archives[#archives + 1] = p
      end
    end
  end
  return dirs, archives
end
M._map_roots = map_roots

--- Collect map object data files to check with obj_check: disk files
--- of directory roots, and named `war3map.w3*` members of archive roots.
local function collect_obj_targets(manifest_path, cb)
  local root = util.dirname(manifest_path)
  local dirs, archives = map_roots(manifest_path)
  local targets, seen = {}, {}
  for _, dir in ipairs(dirs) do
    for _, ext in ipairs(OBJ_EXTS) do
      if not seen[ext] then
        local p = util.join(dir, 'war3map.' .. ext)
        local st = vim.uv.fs_stat(p)
        if st and st.type == 'file' then
          targets[#targets + 1] = { path = p, name = 'war3map.' .. ext }
          seen[ext] = true
        end
      end
    end
  end
  local notes = {}
  local function next_archive(idx)
    if idx > #archives then return cb(targets, notes) end
    local arch = archives[idx]
    local masks = {}
    for _, ext in ipairs(OBJ_EXTS) do
      if not seen[ext] then masks[#masks + 1] = 'war3map.' .. ext end
    end
    if #masks == 0 then return next_archive(idx + 1) end
    agent.call_tool('mpq_list', { path = arch, masks = masks, limit = 500 },
      { cwd = root }, function(res, err)
        if err then
          notes[#notes + 1] = ('%s: %s'):format(util.basename(arch), tostring(err))
        elseif type(res) == 'table' and type(res.files) == 'table' then
          for _, f in ipairs(res.files) do
            local name = type(f) == 'table' and f.name or nil
            if type(name) == 'string' then
              local base = lower(util.basename(name:gsub('\\', '/')))
              local ext = base:match('^war3map%.(w3%a)$')
              if ext and OBJ_SET[ext] and not seen[ext] then
                targets[#targets + 1] = { path = name, archive = arch, name = name }
                seen[ext] = true
              end
            end
          end
        end
        next_archive(idx + 1)
      end)
  end
  next_archive(1)
end
M._collect_obj_targets = collect_obj_targets

local SKIP_DIRS = {
  build = true, node_modules = true, ujapi = true, target = true,
  ['.git'] = true, ['.wc3'] = true, ['.generated'] = true,
}

local function find_slk_files(root)
  local out = {}
  local stack = { root }
  while #stack > 0 and #out < 500 do
    local dir = table.remove(stack)
    local handle = vim.uv.fs_scandir(dir)
    if handle then
      while true do
        local name, kind = vim.uv.fs_scandir_next(handle)
        if not name then break end
        local full = util.join(dir, name)
        if kind == 'directory' then
          if not SKIP_DIRS[name] and name:sub(1, 1) ~= '.' then
            stack[#stack + 1] = full
          end
        elseif kind == 'file' or kind == 'link' then
          if lower(util.ext_of(name)) == 'slk' then out[#out + 1] = full end
        elseif kind == nil then
          local st = vim.uv.fs_stat(full)
          if st then
            if st.type == 'directory' then
              if not SKIP_DIRS[name] and name:sub(1, 1) ~= '.' then
                stack[#stack + 1] = full
              end
            elseif st.type == 'file' and lower(util.ext_of(name)) == 'slk' then
              out[#out + 1] = full
            end
          end
        end
      end
    end
  end
  table.sort(out)
  return out
end
M._find_slk_files = find_slk_files

local function run_series(tasks, done)
  local i = 0
  local function next()
    i = i + 1
    local fn = tasks[i]
    if not fn then return done() end
    fn(next)
  end
  next()
end

local function add_qf(st, item)
  item.type = item.type or 'E'
  item.lnum = item.lnum or 1
  item.col = item.col or 1
  item.text = tostring(item.text or '')
  local key = table.concat({
    tostring(item.filename or ''), tostring(item.lnum), tostring(item.col),
    item.type, item.text,
  }, '\0')
  if st.seen[key] then return false end
  st.seen[key] = true
  st.items[#st.items + 1] = item
  if item.type == 'E' then st.errors = st.errors + 1 else st.warnings = st.warnings + 1 end
  return true
end

local function first_line(s)
  s = trim(s)
  return (s:match('^[^\n]*') or '')
end

--- Run the preflight for an already chosen project.
function M._run(manifest_path, opts, done)
  opts = opts or {}
  local root = util.dirname(manifest_path)
  local st = { items = {}, seen = {}, errors = 0, warnings = 0, notes = {} }
  local report = { 'WC3 Preflight — ' .. root, '' }

  local tasks = {}

  -- 1. Build
  tasks[#tasks + 1] = function(next)
    if opts.no_build then
      report[#report + 1] = 'Build: skipped (--no-build)'
      return next()
    end
    project.save_files(root)
    local args = { 'build', '--project', root }
    if opts.build and opts.build ~= '' then args[#args + 1] = opts.build end
    project.run_wc3(args, { cwd = root }, function(r)
      local log = (r.out or '') .. (r.err or '')
      local items = {}
      local okp, parsed = pcall(function()
        return require('neowar.commands')._quickfix_from_log(log, root)
      end)
      if okp and type(parsed) == 'table' then items = parsed end
      local added = 0
      for _, it in ipairs(items) do
        if add_qf(st, it) then added = added + 1 end
      end
      if r.code == 0 then
        report[#report + 1] = added > 0
          and ('Build: OK (%d warning(s))'):format(added)
          or 'Build: OK'
      elseif r.code == 2 then
        if added == 0 then
          add_qf(st, {
            filename = manifest_path, lnum = 1, col = 1, type = 'E',
            text = first_line(r.err ~= '' and r.err or r.out) ~= ''
              and first_line(r.err ~= '' and r.err or r.out) or 'build reported script errors',
          })
        end
        report[#report + 1] = ('Build: script errors (%d issue(s))'):format(math.max(added, 1))
      else
        if added == 0 then
          add_qf(st, {
            filename = manifest_path, lnum = 1, col = 1, type = 'E',
            text = first_line(r.err ~= '' and r.err or r.out) ~= ''
              and first_line(r.err ~= '' and r.err or r.out)
              or ('build failed (exit code %s)'):format(tostring(r.code or '?')),
          })
        end
        report[#report + 1] = ('Build: failed (exit %s, %d issue(s))'):format(
          tostring(r.code or '?'), math.max(added, 1))
      end
      next()
    end)
  end

  -- 2. code_check
  tasks[#tasks + 1] = function(next)
    local args = { path = manifest_path, limit = 500 }
    if opts.errors then args.errors = true end
    agent.call_tool('code_check', args, { cwd = root }, function(res, err)
      if err then
        local msg = first_line(err)
        report[#report + 1] = 'Code: unavailable — ' .. msg
        st.notes[#st.notes + 1] = 'code_check: ' .. msg
        return next()
      end
      if type(res) ~= 'table' or type(res.problems) ~= 'table' then
        report[#report + 1] = 'Code: no problem list in the tool answer'
        return next()
      end
      local e, w, added_n = 0, 0, 0
      for _, p in ipairs(res.problems) do
        local file = tostring(p.file or '')
        local path = file ~= '' and abs_under(root, file) or manifest_path
        local lnum = tonumber(p.line) or 1
        local col = tonumber(p.col) or 1
        local level = lower(p.level)
        local typ = (level == 'error' or level == 'e') and 'E' or 'W'
        local rule = p.rule and p.rule ~= '' and ('[' .. tostring(p.rule) .. '] ') or ''
        if add_qf(st, {
          filename = path, lnum = lnum, col = col, type = typ,
          text = rule .. tostring(p.message or ''),
        }) then
          added_n = added_n + 1
          if typ == 'E' then e = e + 1 else w = w + 1 end
        end
      end
      local total = tonumber(res.total) or added_n
      local more = total > added_n and (' of %d total'):format(total) or ''
      report[#report + 1] = ('Code: %d error(s), %d warning(s)%s'):format(e, w, more)
      next()
    end)
  end

  -- 3. obj_check
  tasks[#tasks + 1] = function(next)
    collect_obj_targets(manifest_path, function(targets, notes)
      for _, note in ipairs(notes) do st.notes[#st.notes + 1] = 'mpq_list: ' .. note end
      if #targets == 0 then
        report[#report + 1] = 'Objects: no object data files found in the map roots'
        return next()
      end
      local e, w, failed = 0, 0, {}
      local idx = 0
      local function step()
        idx = idx + 1
        local t = targets[idx]
        if not t then
          local extra = #failed > 0 and ('; unavailable: ' .. table.concat(failed, ', ')) or ''
          report[#report + 1] = ('Objects: %d file(s), %d error(s), %d warning(s)%s'):format(
            #targets, e, w, extra)
          return next()
        end
        local targs = { path = t.path, project = manifest_path }
        if t.archive then targs.archive = t.archive end
        agent.call_tool('obj_check', targs, { cwd = root }, function(res, err)
          if err then
            failed[#failed + 1] = ('%s (%s)'):format(t.name or tostring(t.path), first_line(err))
            st.notes[#st.notes + 1] = ('obj_check %s: %s'):format(t.name or tostring(t.path), first_line(err))
            return step()
          end
          if type(res) == 'table' and type(res.problems) == 'table' then
            local file = t.archive or t.path
            for _, p in ipairs(res.problems) do
              local level = lower(p.level)
              local typ = (level == 'error' or level == 'e') and 'E' or 'W'
              local rule = p.rule and p.rule ~= '' and ('[' .. tostring(p.rule) .. '] ') or ''
              local key = p.key and p.key ~= '' and ('.' .. tostring(p.key)) or ''
              local obj = p.object and p.object ~= '' and tostring(p.object) or '?'
              local label = t.name or util.basename(tostring(t.path))
              local added = add_qf(st, {
                filename = file, lnum = 1, col = 1, type = typ,
                text = rule .. label .. ' ' .. obj .. key .. ': ' .. tostring(p.message or ''),
              })
              if added then
                if typ == 'E' then e = e + 1 else w = w + 1 end
              end
            end
          end
          step()
        end)
      end
      step()
    end)
  end

  -- 4. slk_lint
  tasks[#tasks + 1] = function(next)
    local files = find_slk_files(root)
    if #files == 0 then
      report[#report + 1] = 'SLK: no .slk files in the project'
      return next()
    end
    local e, w = 0, 0
    local idx = 0
    local function step()
      idx = idx + 1
      local file = files[idx]
      if not file then
        report[#report + 1] = ('SLK: %d file(s), %d error(s), %d warning(s)'):format(#files, e, w)
        return next()
      end
      agent.call_tool('slk_lint', { path = file }, { cwd = root }, function(res, err)
        if err then
          st.notes[#st.notes + 1] = ('slk_lint %s: %s'):format(util.basename(file), first_line(err))
          return step()
        end
        if type(res) == 'table' then
          for _, er in ipairs(res.errors or {}) do
            local item = {
              filename = file, lnum = tonumber(er.line) or 1,
              col = tonumber(er.column) or 1, type = 'E',
              text = '[slk] ' .. tostring(er.message or 'SLK parse error'),
            }
            if add_qf(st, item) then e = e + 1 end
          end
          for _, wr in ipairs(res.warnings or {}) do
            local rule = wr.rule and wr.rule ~= '' and ('[' .. tostring(wr.rule) .. '] ') or ''
            local item = {
              filename = file, lnum = tonumber(wr.line) or 1, col = 1, type = 'W',
              text = '[slk] ' .. rule .. tostring(wr.message or 'SLK warning'),
            }
            if add_qf(st, item) then w = w + 1 end
          end
        end
        step()
      end)
    end
    step()
  end

  -- 5. UjAPI / AngelScript checks
  tasks[#tasks + 1] = function(next)
    local ok_u, uj = pcall(require, 'neowar.ujapi')
    if not ok_u then
      report[#report + 1] = 'UjAPI/AngelScript: unavailable'
      return next()
    end
    local info = uj.inspect(manifest_path)
    local e, w = 0, 0
    local function add_uissue(typ, file, lnum, text)
      local added = add_qf(st, {
        filename = file or manifest_path, lnum = lnum or 1, col = 1,
        type = typ, text = text,
      })
      if added then
        if typ == 'E' then e = e + 1 else w = w + 1 end
      end
    end
    for _, warn in ipairs(info.warnings or {}) do
      add_uissue('W', manifest_path, 1, 'UjAPI/AngelScript: ' .. tostring(warn))
    end
    local as_used = false
    if info.project then
      as_used = info.project.script_as or #info.project.as_files > 0
        or info.project.ujapi or #info.project.as_natives > 0
      if #info.project.as_files > 0 or info.project.script_as then
        local model = require('neowar.asincludes').model(root, manifest_path)
        for _, rec in pairs(model.records or {}) do
          if rec.status == 'stray' then
            add_uissue('W', rec.abs, 1,
              'AngelScript: file is not included by any war3map.as entry')
          end
          for _, inc in ipairs(rec.includes or {}) do
            if inc.missing then
              add_uissue('E', rec.abs, inc.line,
                ('AngelScript: missing #include "%s"'):format(tostring(inc.name)))
            end
          end
        end
        if info.project.script_as and #info.project.entries == 0
          and #info.project.as_files == 0 then
          add_uissue('E', manifest_path, 1,
            'AngelScript: [build] script=as but no war3map.as entry was found')
        end
      end
    end
    local names = (info.project and info.project.as_natives) or {}
    if #names == 0 then names = { 'Scripts\\common.j', 'Scripts\\common.ai' } end
    local function finish_u()
      local parts = {}
      if info.found then parts[#parts + 1] = 'UjAPI ' .. info.found end
      if info.project then
        if info.project.script_as then parts[#parts + 1] = 'script=as' end
        if info.project.ujapi then parts[#parts + 1] = 'ujapi=1' end
        if #info.project.as_files > 0 then
          parts[#parts + 1] = ('%d .as file(s), %d entry(ies)'):format(
            #info.project.as_files, #info.project.entries)
        end
      end
      if not as_used and not info.found then parts[#parts + 1] = 'not used' end
      local line = 'UjAPI/AngelScript: ' .. (#parts > 0 and table.concat(parts, '; ') or 'not configured')
      if e + w > 0 then
        line = line .. ('; %d error(s), %d warning(s)'):format(e, w)
      end
      report[#report + 1] = line
      next()
    end
    if as_used then
      agent.call_tool('game_find', { project = manifest_path, names = names },
        { cwd = root }, function(res, ferr)
          if ferr then
            st.notes[#st.notes + 1] = 'game_find (AS natives): ' .. first_line(ferr)
          elseif type(res) == 'table' and type(res.files) == 'table' then
            for _, f in ipairs(res.files) do
              if type(f) == 'table' and f.path and f.found == false then
                add_uissue('W', manifest_path, 1,
                  ('AngelScript natives: %s not found'):format(tostring(f.path)))
              end
            end
          end
          finish_u()
        end)
    else
      finish_u()
    end
  end

  -- 6. game_missing
  tasks[#tasks + 1] = function(next)
    agent.call_tool('game_missing', { project = manifest_path }, { cwd = root }, function(res, err)
      if err then
        local msg = first_line(err)
        report[#report + 1] = 'Assets: unavailable — ' .. msg
        st.notes[#st.notes + 1] = 'game_missing: ' .. msg
        return next()
      end
      if type(res) ~= 'table' or type(res.missing) ~= 'table' then
        report[#report + 1] = 'Assets: no missing-asset list in the tool answer'
        return next()
      end
      local checked = tonumber(res.checked) or 0
      local missing = res.missing
      local qf = audit.qf_items(manifest_path, missing)
      local added = 0
      for _, it in ipairs(qf) do
        if add_qf(st, it) then added = added + 1 end
      end
      report[#report + 1] = ('Assets: %d checked, %d missing'):format(checked, added)
      next()
    end)
  end

  run_series(tasks, function()
    vim.fn.setqflist({}, ' ', { title = 'WC3 Preflight', items = st.items })
    report[#report + 1] = ''
    for _, note in ipairs(st.notes) do report[#report + 1] = 'note: ' .. note end
    if #st.notes > 0 then report[#report + 1] = '' end
    report[#report + 1] = ('Total: %d error(s), %d warning(s)%s'):format(
      st.errors, st.warnings, #st.items > 0 and '  (quickfix: :copen)' or '')
    if st.errors == 0 and st.warnings == 0 then
      report[#report + 1] = 'Preflight clean.'
    end
    util.float(report, { title = 'WC3 Preflight' })
    if #st.items == 0 then
      util.info('WC3: preflight clean — build, code, objects, SLK and assets have no problems.')
    else
      util.notify(('WC3: preflight: %d error(s), %d warning(s) — quickfix and report.'):format(
        st.errors, st.warnings), st.errors > 0 and vim.log.levels.ERROR or vim.log.levels.WARN)
    end
    if done then done(st, report) end
  end)
end

--- `:Wc3Preflight [--no-build] [--build=name] [--errors] [project]`.
function M.run(args)
  local opts = parse_args(args)
  project.pick_manifest(opts.project, 'Preflight check of which project?', function(manifest_path)
    if not manifest_path then return end
    M._run(manifest_path, opts)
  end)
end

return M
