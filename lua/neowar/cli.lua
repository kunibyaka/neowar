-- The `wc3` CLI modes with a terminal form: `game`, `angelscript`,
-- `check-we`, `assets`, `asset-add`, `install` and `tool`. Each runs the
-- binary once and shows its answer (a float, a notification, or an error
-- in the same form as the extension's command).

local util = require('neowar.util')
local project = require('neowar.project')
local manifest = require('neowar.manifest')
local pick = require('neowar.pick')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function err_text(r)
  local e = trim(r.err)
  if e == '' then e = trim(r.out) end
  if e == '' then e = 'exit code ' .. tostring(r.code) end
  e = e:gsub('^error: ', '')
  return e
end

local function decode_json(text)
  local ok, v = pcall(vim.json.decode, text or '')
  if ok then return v end
  return nil
end

local function safe_abs(path)
  if not path or path == '' then return path end
  path = vim.fn.expand(path)
  if path:sub(1, 1) ~= '/' and not path:match('^%a:') then
    path = util.join(vim.uv.cwd(), path)
  end
  path = path:gsub('/+$', '')
  if path == '' then path = '/' end
  return path
end

local function project_game_folders(mpath)
  local out = {}
  if not mpath then return out end
  local text = util.read_file(mpath) or ''
  local root = util.dirname(mpath)
  for _, raw in ipairs(manifest.get(text, 'project', 'game')) do
    local g = manifest.unvalue(raw)
    if g ~= '' then
      if g:sub(1, 1) ~= '/' and not g:match('^%a:') then g = util.join(root, g) end
      out[#out + 1] = g
    end
  end
  return out
end

local function map_root(mpath)
  if not mpath then return nil end
  local text = util.read_file(mpath) or ''
  local roots = manifest.get(text, 'map', 'root')
  local root = roots[1] and manifest.unvalue(roots[1]) or nil
  if root and root ~= '' then
    if root:sub(1, 1) ~= '/' and not root:match('^%a:') then
      root = util.join(util.dirname(mpath), root)
    end
    if vim.uv.fs_stat(root) then return root end
  end
  return util.dirname(mpath)
end

local function current_manifest_dir()
  local mpath = project.manifest_of(nil)
  return mpath and util.dirname(mpath) or nil
end

--- `:Wc3GameCheck [folder...]`: `wc3 game` on the folders (default: the
--- project's `[project] game=` folders, or one asked for), shown as a
--- float: which game, its version, whether Test Map can run it.
function M.game_check(args)
  args = args or {}
  local folders = {}
  for _, a in ipairs(args) do
    if a ~= '' then folders[#folders + 1] = a end
  end
  local function check(list)
    project.run_wc3(vim.list_extend({ 'game' }, list), {}, function(r)
      if r.code ~= 0 then return util.error('WC3: ' .. err_text(r)) end
      local list_ok, checked = pcall(vim.json.decode, r.out or '')
      if not list_ok or type(checked) ~= 'table' then
        return util.error('WC3: wc3 game: the answer is not JSON')
      end
      local lines = {}
      for _, c in ipairs(checked) do
        if c.error and c.error ~= vim.NIL and c.error ~= '' then
          lines[#lines + 1] = '✗ ' .. tostring(c.folder)
          lines[#lines + 1] = '  ' .. tostring(c.error)
        else
          lines[#lines + 1] = '✓ ' .. tostring(c.folder)
          local ver = c.version
          if ver == nil or ver == vim.NIL or ver == '' then ver = 'version not known' end
          if c.kind == 'reforged' then ver = 'Reforged ' .. tostring(ver) end
          lines[#lines + 1] = '  ' .. tostring(ver)
          if c.runs and c.runs ~= vim.NIL and c.runs ~= '' then
            lines[#lines + 1] = '  Test Map: ' .. tostring(c.runs)
          else
            lines[#lines + 1] = '  Test Map: ok'
          end
        end
      end
      util.float(lines, { title = 'WC3: Game folders', enter = true })
    end)
  end
  if #folders > 0 then return check(folders) end
  local mpath = project.manifest_of(nil)
  folders = project_game_folders(mpath)
  if #folders > 0 then return check(folders) end
  vim.ui.input({ prompt = "Game folder to check: ", default = vim.uv.cwd() .. '/' }, function(folder)
    if not folder or trim(folder) == '' then return end
    check({ folder })
  end)
end

--- `:Wc3AngelScript [map-or-folder]`: `wc3 angelscript` — a map's own
--- AngelScript (`war3map.as`), or none. Defaults to the current map or
--- project's map root.
function M.angelscript(arg)
  local target = arg and trim(arg) ~= '' and safe_abs(arg) or nil
  if not target then
    local name = vim.api.nvim_buf_get_name(0)
    local _, path = util.id_and_path(name)
    if path ~= '' and (util.has_ext(path, 'w3x') or util.has_ext(path, 'w3m')) then
      target = safe_abs(path)
    end
  end
  if not target then
    local mpath = project.manifest_of(nil)
    target = map_root(mpath)
  end
  if not target then target = safe_abs(vim.uv.cwd()) end
  project.run_wc3({ 'angelscript', target }, { cwd = util.dirname(target) }, function(r)
    if r.code ~= 0 then return util.error('WC3: ' .. err_text(r)) end
    local ok, v = pcall(vim.json.decode, r.out or 'null')
    if not ok then return util.error('WC3: wc3 angelscript: the answer is not JSON') end
    if type(v) == 'string' and v ~= '' then
      util.info(("WC3: %s: the map's own AngelScript is %s"):format(target, v))
    else
      util.info(('WC3: %s: no map script of its own (JASS map, or the script is the build\'s)'):format(target))
    end
  end)
end

--- `:Wc3CheckWE [--shadows] [--json] [--game f] [--jobs n] [--keep f] [maps...]`:
--- `wc3 check-we` against World Editor's own save; its report in a float.
function M.check_we(args)
  args = args or {}
  local opts = {}
  local paths = {}
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == '--shadows' or a == '--json' then
      opts[#opts + 1] = a
    elseif a == '--game' or a == '--jobs' or a == '--keep' then
      local v = args[i + 1]
      if not v then return util.error('WC3: ' .. a .. ' needs a value.') end
      opts[#opts + 1] = a
      opts[#opts + 1] = v
      i = i + 1
    elseif a ~= '' then
      paths[#paths + 1] = a
    end
    i = i + 1
  end
  local mpath = project.manifest_of(nil)
  local cwd = mpath and util.dirname(mpath) or nil
  if #paths == 0 then
    local name = vim.api.nvim_buf_get_name(0)
    local _, cur = util.id_and_path(name)
    if cur ~= '' and (util.has_ext(cur, 'w3x') or util.has_ext(cur, 'w3m')) then
      paths[1] = cur
    elseif mpath then
      paths[1] = map_root(mpath)
    else
      paths[1] = vim.uv.cwd()
    end
  end
  local want_json = vim.tbl_contains(opts, '--json')
  local cli = vim.list_extend({ 'check-we' }, opts)
  for _, p in ipairs(paths) do cli[#cli + 1] = p end
  project.run_wc3(cli, { cwd = cwd }, function(r)
    if r.code ~= 0 and r.code ~= 2 then
      return util.error('WC3: ' .. err_text(r))
    end
    local lines
    if want_json then
      local decoded = decode_json(r.out)
      if decoded ~= nil then
        lines = util.pretty_json(decoded)
      end
    end
    if not lines then
      lines = vim.split(trim(r.out) ~= '' and ((r.out or ''):gsub('%s+$', '')) or '(no output)', '\n', { plain = true })
    end
    local title = r.code == 2 and 'WC3: Check World Editor (differences)' or 'WC3: Check World Editor'
    util.float(lines, { title = title, enter = true, filetype = want_json and 'json' or nil })
  end)
end

--- `:Wc3Assets [project]`: `wc3 assets` — download what the project's
--- `assets.bni` names.
function M.assets(arg)
  project.pick_manifest(arg, 'Download the assets of which project?', function(mpath)
    if not mpath then return end
    local root = util.dirname(mpath)
    project.run_wc3({ 'assets', '--project', mpath }, { cwd = root }, function(r)
      if r.code ~= 0 then return util.error('WC3: ' .. err_text(r)) end
      local v = decode_json(r.out)
      if type(v) ~= 'table' then
        return util.error('WC3: wc3 assets: the answer is not JSON')
      end
      local n = tonumber(v.downloaded) or 0
      util.info(('WC3: assets downloaded: %d (the others are here already).'):format(n))
    end)
  end)
end

--- `:Wc3AssetAdd [address] [--at <path in the map>] [--project <path>]`:
--- `wc3 asset-add` — a WarRaft asset into the project's map.
function M.asset_add(args)
  args = args or {}
  local address, at_path, proj_arg
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == '--at' then
      at_path = args[i + 1]
      i = i + 1
    elseif a == '--project' or a == '-p' then
      proj_arg = args[i + 1]
      i = i + 1
    elseif a ~= '' then
      if not address then address = a
      elseif not proj_arg then proj_arg = a end
    end
    i = i + 1
  end
  local function run_for(addr, mpath)
    if not mpath then return end
    local root = util.dirname(mpath)
    local cli = { 'asset-add', addr, '--project', mpath }
    if at_path and at_path ~= '' then
      cli[#cli + 1] = '--at'
      cli[#cli + 1] = at_path
    end
    project.run_wc3(cli, { cwd = root }, function(r)
      if r.code ~= 0 then return util.error('WC3: ' .. err_text(r)) end
      local got = decode_json(r.out)
      if type(got) ~= 'table' then
        return util.error('WC3: wc3 asset-add: the answer is not JSON')
      end
      local lines = {
        ('in %s (%d files downloaded)'):format(tostring(got.written or '?'), tonumber(got.downloaded) or 0),
      }
      for _, a in ipairs(got.assets or {}) do
        lines[#lines + 1] = ('%s %s: %s'):format(tostring(a.kind or ''), tostring(a.name or ''), tostring(a.reference or ''))
      end
      util.float(lines, { title = 'WC3: Asset added', enter = true })
    end)
  end
  local function with_project(addr)
    if proj_arg and proj_arg ~= '' then
      local mpath = project.manifest_of(proj_arg) or (util.has_ext(proj_arg, 'bni') and proj_arg or nil)
      if not mpath then return util.error('WC3: no project (wc3.bni) at ' .. proj_arg) end
      return run_for(addr, mpath)
    end
    project.pick_manifest(nil, 'Add the asset to the map of which project?', function(mpath)
      run_for(addr, mpath)
    end)
  end
  address = trim(address)
  if address == '' then
    return vim.ui.input({
      prompt = "Address of a model's or texture's post (e.g. https://warraft.org/post/…): ",
    }, function(addr)
      addr = trim(addr)
      if addr ~= '' then with_project(addr) end
    end)
  end
  with_project(address)
end

local function project_dir(p)
  local m = project.manifest_of(p)
  if m then return util.dirname(m) end
  if util.has_ext(p, 'bni') then return util.dirname(p) end
  return p
end

--- `:Wc3McpInstall [--user] [project...]`: `wc3 install` — copy `wc3` to
--- `~/.wc3/bin` and write each project's `.mcp.json` (`--user`: Claude
--- Code has the server everywhere).
function M.mcp_install(args)
  args = args or {}
  local user = false
  local projects = {}
  for _, a in ipairs(args) do
    if a == '--user' then user = true
    elseif a ~= '' then projects[#projects + 1] = project_dir(a) end
  end
  local function run()
    local cli = { 'install' }
    if user then cli[#cli + 1] = '--user' end
    for _, p in ipairs(projects) do cli[#cli + 1] = p end
    local cwd = projects[1]
    project.run_wc3(cli, { cwd = cwd }, function(r)
      if r.code ~= 0 then return util.error('WC3: ' .. err_text(r)) end
      local got = decode_json(r.out)
      if type(got) ~= 'table' then
        return util.error('WC3: wc3 install: the answer is not JSON')
      end
      local lines = {}
      if got.installed ~= nil and got.installed ~= vim.NIL then
        lines[#lines + 1] = 'installed: ' .. tostring(got.installed)
      else
        lines[#lines + 1] = 'installed: not copied (not the wc3 program)'
      end
      local names = {}
      for p in pairs(got.projects or {}) do names[#names + 1] = p end
      table.sort(names)
      for _, p in ipairs(names) do
        lines[#lines + 1] = ('project %s: %s'):format(tostring(p), tostring(got.projects[p]))
      end
      if got.user ~= nil and got.user ~= vim.NIL then
        local u = tostring(got.user)
        if u:sub(1, 8) == 'by hand:' then
          lines[#lines + 1] = "Claude Code isn't found here; run this command once in a terminal:"
          lines[#lines + 1] = '  ' .. trim(u:sub(9))
        elseif u == 'kept' then
          lines[#lines + 1] = 'Claude Code has the server wc3 already.'
        elseif u == 'made' then
          lines[#lines + 1] = 'Claude Code has the server wc3 in every folder now, from its next session.'
        else
          lines[#lines + 1] = 'user: ' .. u
        end
      end
      if got.next ~= nil and got.next ~= vim.NIL then
        lines[#lines + 1] = tostring(got.next)
      end
      util.float(lines, { title = 'WC3: MCP install', enter = true })
    end)
  end
  if #projects == 0 and not user then
    project.pick_manifest(nil, 'Write .mcp.json for which project?', function(mpath)
      if mpath then projects[1] = util.dirname(mpath) end
      run()
    end)
  else
    run()
  end
end

--- `:Wc3Tool [name] [json-args]`: one of the MCP server's tools via
--- `wc3 tool <name>`, its JSON arguments from stdin and answer in a float.
function M.tool(args)
  args = args or {}
  local name = args[1]
  local input = #args > 1 and table.concat(args, ' ', 2) or nil
  local function with_args(n, text)
    text = trim(text)
    if text == '' then text = '{}' end
    local ok, decoded = pcall(vim.json.decode, text)
    if not ok then
      return util.error("WC3: the arguments aren't JSON: " .. tostring(decoded))
    end
    project.run_wc3({ 'tool', n }, { input = text }, function(r)
      if r.code ~= 0 then return util.error('WC3: ' .. err_text(r)) end
      local out = decode_json(r.out)
      local lines
      if out ~= nil then
        lines = util.pretty_json(out)
      else
        lines = vim.split(trim(r.out) ~= '' and ((r.out or ''):gsub('%s+$', '')) or '(no output)', '\n', { plain = true })
      end
      util.float(lines, { title = 'WC3: tool ' .. n, enter = true, filetype = 'json' })
    end)
  end
  local function with_name(n)
    if input == nil then
      return vim.ui.input({
        prompt = ('JSON arguments for %s (empty: {}): '):format(n),
        default = '{}',
      }, function(v)
        if v == nil then return end
        with_args(n, v)
      end)
    end
    with_args(n, input)
  end
  name = trim(name)
  if name == '' then
    return vim.ui.input({ prompt = 'MCP tool (wc3 tool): ' }, function(v)
      v = trim(v)
      if v ~= '' then with_name(v) end
    end)
  end
  with_name(name)
end

return M
