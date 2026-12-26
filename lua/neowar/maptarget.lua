-- Finding a map's data file (`war3map.w3r`, `war3mapUnits.doo`, ...)
-- for a project's map root or a `.w3x`/`.w3m` archive, plus opening
-- that file in its binary-as-text buffer and jumping to a section.
--
-- Resolution prefers the project's map roots (highest first, as the
-- server layering reads them): a folder root's file on disk when it
-- exists, else a map archive root; then the current buffer's map
-- archive/file; then the current project. An explicit `--map=<path>`
-- or a path argument overrides all of that.

local util = require('neowar.util')
local manifest = require('neowar.manifest')
local project = require('neowar.project')

local M = {}

local function stat_file(path)
  local st = vim.uv.fs_stat(path)
  return st ~= nil and st.type == 'file'
end

local function stat_dir(path)
  local st = vim.uv.fs_stat(path)
  return st ~= nil and st.type == 'directory'
end

local function is_map_path(path)
  return util.has_ext(path, 'w3x') or util.has_ext(path, 'w3m')
end

local function abs(path)
  path = vim.fn.expand(path)
  if path:sub(1, 1) ~= '/' and not path:match('^%a:') then
    path = util.join(vim.uv.cwd(), path)
  end
  return vim.fs.normalize(path)
end
M.abs = abs

--- Parse `--map=<path>` out of an argument list. Returns rest, map.
function M.take_map_arg(args)
  local rest, map = {}, nil
  for _, t in ipairs(args or {}) do
    local m = type(t) == 'string' and t:match('^%-%-map=(.+)$') or nil
    if m then map = m else rest[#rest + 1] = t end
  end
  return rest, map
end

local function resolve_project(manifest_path, member)
  local root = util.dirname(manifest_path)
  local text = project.settings_text(manifest_path)
  local roots = manifest.get(text, 'map', 'root')
  local missing = nil
  for i = #roots, 1, -1 do
    local v = manifest.unvalue(roots[i])
    if v ~= '' then
      local p = v
      if p:sub(1, 1) ~= '/' and not p:match('^%a:') then
        p = util.join(root, p)
      end
      p = vim.fs.normalize(p)
      if is_map_path(p) then
        if stat_file(p) then
          return { archive = p, member = member, project = manifest_path }
        end
      else
        local f = util.join(p, member)
        if stat_file(f) then
          return { path = f, member = member, project = manifest_path }
        end
        if stat_dir(p) and not missing then
          missing = { path = f, member = member, project = manifest_path, missing = true }
        end
      end
    end
  end
  return missing
end
M._resolve_project = resolve_project

local function project_of(path)
  local mf = util.manifest_of(path)
  return mf
end

local function same_dir_member(path, member)
  local dir = util.dirname(path)
  local sib = util.join(dir, member)
  if not stat_file(sib) then return nil end
  if stat_file(util.join(dir, 'war3map.w3i')) or util.basename(path):sub(1, 7) == 'war3map' then
    return sib
  end
  return nil
end

--- Resolve `member` (`war3map.w3r`, ...) from an explicit path, the
--- current buffer, or the current project. Returns a target table
--- `{archive=}`, `{path=}`, `member=`, `project=` (manifest) or nil.
function M.resolve(member, explicit)
  if explicit and explicit ~= '' then
    local p = abs(explicit)
    if is_map_path(p) then
      return { archive = p, member = member, project = project_of(p) }
    end
    if stat_dir(p) then
      if stat_file(util.join(p, 'wc3.bni')) then
        return resolve_project(util.join(p, 'wc3.bni'), member)
      end
      if stat_file(util.join(p, member)) then
        return { path = util.join(p, member), member = member, project = project_of(p) }
      end
      local mf = project_of(p)
      if mf then return resolve_project(mf, member) end
      return nil
    end
    if stat_file(p) then
      if util.basename(p) == 'wc3.bni' then return resolve_project(p, member) end
      if util.basename(p) == member then
        return { path = p, member = member, project = project_of(p) }
      end
      local sib = same_dir_member(p, member)
      if sib then return { path = sib, member = member, project = project_of(sib) } end
      local mf = project_of(p)
      if mf then return resolve_project(mf, member) end
    end
    if not stat_file(p) and not stat_dir(p) then
      -- Maybe a project folder that doesn't exist? Fall through.
      local mf = project_of(p)
      if mf then return resolve_project(mf, member) end
    end
    return nil
  end

  local name = vim.api.nvim_buf_get_name(0)
  local _, path = util.id_and_path(name)
  if path ~= '' then
    if is_map_path(path) and stat_file(path) then
      return { archive = path, member = member, project = project_of(path) }
    end
    if name:sub(1, 9) == 'wc3map://' or util.in_map(path) then
      local map = util.map_of(path)
      if map and stat_file(map) then
        return { archive = map, member = member, project = project_of(map) }
      end
    end
    if stat_file(path) then
      if util.basename(path) == member then
        return { path = path, member = member, project = project_of(path) }
      end
      local sib = same_dir_member(path, member)
      if sib then return { path = sib, member = member, project = project_of(sib) } end
    end
    local mf = project_of(path)
    if mf then return resolve_project(mf, member) end
  end

  -- Current working directory's project/map root.
  local cwd = vim.uv.cwd()
  local mf = util.manifest_of(cwd)
  if mf then
    local got = resolve_project(mf, member)
    if got then return got end
  end
  if stat_file(util.join(cwd, member)) and stat_file(util.join(cwd, 'war3map.w3i')) then
    return { path = util.join(cwd, member), member = member }
  end
  return nil
end

--- Tool arguments for the target: `path` or `archive`, optionally the
--- project manifest (for names/game files), plus `extra`.
function M.tool_args(target, with_project, extra)
  local out = {}
  if target.archive then out.archive = target.archive else out.path = target.path end
  if with_project and target.project then out.project = target.project end
  for k, v in pairs(extra or {}) do out[k] = v end
  return out
end

function M.cwd(target)
  if target.project then return util.dirname(target.project) end
  if target.archive then return util.dirname(target.archive) end
  if target.path then return util.dirname(target.path) end
  return vim.uv.cwd()
end

--- URI for opening the target's binary-as-text buffer.
function M.uri(target)
  if target.archive then
    return 'wc3map://' .. target.archive .. '/' .. target.member
  end
  return target.path
end

local function header_name(line)
  return line:match('^%s*%[([^%]]+)%]%s*$')
end

--- Line of the `ordinal`-th section with header name `header` (1-based),
--- or nil.
function M.find_section(lines, header, ordinal)
  ordinal = ordinal or 1
  local n = 0
  for i, line in ipairs(lines or {}) do
    if header_name(line) == header then
      n = n + 1
      if n == ordinal then return i end
    end
  end
  return nil
end

--- Line of a section exactly named `name` (trimmed), or nil.
function M.find_section_named(lines, name)
  local want = (name or ''):match('^%s*(.-)%s*$')
  for i, line in ipairs(lines or {}) do
    local got = header_name(line)
    if got and got:match('^%s*(.-)%s*$') == want then return i end
  end
  return nil
end

--- Open the target's text buffer and move to `locate(lines)` (a line
--- number or a function returning one). Returns buf, line.
function M.open_at(target, locate, label)
  local uri = M.uri(target)
  vim.cmd.edit(vim.fn.fnameescape(uri))
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local line = type(locate) == 'function' and locate(lines) or tonumber(locate)
  if line then
    line = math.max(1, math.min(line, #lines))
    pcall(vim.api.nvim_win_set_cursor, 0, { line, 0 })
    pcall(vim.cmd, 'normal! zz')
  else
    util.notify(('WC3: %s not found in %s'):format(label or 'entry', uri),
      vim.log.levels.WARN)
  end
  return buf, line
end

return M
