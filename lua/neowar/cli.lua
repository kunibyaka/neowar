-- The `wc3` CLI modes with a terminal form: `game`, `angelscript`,
-- `check-we`, `assets`, `asset-add`, `install` and `tool`. Each runs the
-- binary once and shows its answer (a float, a notification, or an error
-- in the same form as the extension's command).

local util = require('neowar.util')
local project = require('neowar.project')
local manifest = require('neowar.manifest')
local pick = require('neowar.pick')
local server = require('neowar.server')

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

--- Drop JSON nulls (`vim.NIL`) recursively.
local function clean_tool(v)
  if type(v) ~= 'table' then return v end
  local out = {}
  for k, item in pairs(v) do
    if item ~= vim.NIL then out[k] = clean_tool(item) end
  end
  return out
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
  local game = require('neowar.game')
  local folders = {}
  for _, a in ipairs(args) do
    if a ~= '' then folders[#folders + 1] = a end
  end
  local function check(list)
    game.check(list, function(checked, err)
      if not checked then return util.error('WC3: ' .. tostring(err)) end
      local lines = {}
      for _, c in ipairs(checked) do
        vim.list_extend(lines, game.format_result(c))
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

--- The MCP server's tools (`wc3 mcp` `tools/list`, cached for the
--- session): `cb(tools|nil, error)`, each `{name, description, inputSchema}`.
function M.list_tools(cb, force)
  if M._tools and not force then return cb(M._tools) end
  local input = vim.json.encode({
    jsonrpc = '2.0', id = 1, method = 'initialize', params = {},
  }) .. '\n' .. vim.json.encode({
    jsonrpc = '2.0', id = 2, method = 'tools/list', params = vim.empty_dict(),
  }) .. '\n'
  project.run_wc3({ 'mcp' }, { input = input }, function(r)
    if r.code ~= 0 then
      return cb(nil, err_text(r))
    end
    local tools = nil
    for line in (r.out or ''):gmatch('[^\n]+') do
      local ok, msg = pcall(vim.json.decode, line)
      if ok and type(msg) == 'table' and msg.id == 2 and type(msg.result) == 'table' then
        tools = msg.result.tools
      end
    end
    if type(tools) ~= 'table' then
      return cb(nil, 'wc3 mcp: tools/list gave no tools')
    end
    for i, t in ipairs(tools) do tools[i] = clean_tool(t) end
    M._tools = tools
    cb(tools)
  end)
end

local function short_desc(t)
  local d = t.description or ''
  local first = d:match('^([^\n]*)') or ''
  if #first > 110 then first = first:sub(1, 110) .. '…' end
  return first
end

--- The preview lines for one MCP tool: its description and the
--- properties of its `inputSchema` (type, required, default, description).
function M.tool_preview(t)
  local lines = { t.name }
  if t.description and t.description ~= '' then
    lines[#lines + 1] = ''
    lines[#lines + 1] = t.description
  end
  local schema = t.inputSchema
  local props = type(schema) == 'table' and type(schema.properties) == 'table'
    and schema.properties or {}
  local required = {}
  if type(schema) == 'table' and type(schema.required) == 'table' then
    for _, r in ipairs(schema.required) do required[r] = true end
  end
  local names = {}
  for k in pairs(props) do names[#names + 1] = k end
  table.sort(names, function(a, b)
    if (required[a] and true or false) ~= (required[b] and true or false) then
      return required[a] and true or false
    end
    return tostring(a) < tostring(b)
  end)
  if #names == 0 then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'Takes no arguments.'
    return lines
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = ('Arguments (%d):'):format(#names)
  for _, k in ipairs(names) do
    local p = props[k]
    local ty = type(p) == 'table' and p.type or nil
    if type(ty) == 'table' then ty = table.concat(ty, '|') end
    local bits = { tostring(ty or 'any') }
    if p and p.description then
      local d = tostring(p.description):match('^([^\n]*)') or ''
      if #d > 90 then d = d:sub(1, 90) .. '…' end
      bits[#bits + 1] = d
    end
    if p and p.default ~= nil and p.default ~= vim.NIL then
      bits[#bits + 1] = 'default ' .. vim.json.encode(p.default)
    end
    lines[#lines + 1] = ('  %s%s — %s'):format(
      required[k] and '* ' or '  ', tostring(k), table.concat(bits, '; '))
  end
  if next(required) ~= nil then
    lines[#lines + 1] = ''
    lines[#lines + 1] = '* required'
  end
  return lines
end

local function tool_arg_names(t)
  local schema = t.inputSchema
  local props = type(schema) == 'table' and type(schema.properties) == 'table'
    and schema.properties or {}
  local required, others = {}, {}
  local req = {}
  if type(schema) == 'table' and type(schema.required) == 'table' then
    for _, r in ipairs(schema.required) do req[r] = true end
  end
  local names = {}
  for k in pairs(props) do names[#names + 1] = k end
  table.sort(names)
  for _, k in ipairs(names) do
    if req[k] then required[#required + 1] = k .. '*' else others[#others + 1] = k end
  end
  local all = vim.list_extend(required, others)
  if #all == 0 then return nil end
  return table.concat(all, ', ')
end

--- `:Wc3Tool [name] [json-args]`: one of the MCP server's tools via
--- `wc3 tool <name>`, its JSON arguments from stdin and answer in a float.
--- Without a name, pick one of the server's tools (Telescope when
--- installed, with its description and arguments as a preview).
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
  local function with_name(n, tool)
    if input == nil then
      local names = tool and tool_arg_names(tool)
      local prompt = names
        and ('JSON arguments for %s (%s): '):format(n, names)
        or ('JSON arguments for %s (empty: {}): '):format(n)
      return vim.ui.input({
        prompt = prompt,
        default = '{}',
      }, function(v)
        if v == nil then return end
        with_args(n, v)
      end)
    end
    with_args(n, input)
  end
  name = trim(name)
  if name ~= '' then return with_name(name, nil) end
  M.list_tools(function(tools, err)
    if not tools then
      -- No tool list: ask for a name as before.
      return vim.ui.input({ prompt = 'MCP tool (wc3 tool): ' }, function(v)
        v = trim(v)
        if v ~= '' then with_name(v, nil) end
      end)
    end
    pick.select(tools, {
      prompt = 'WC3 MCP tools (wc3 tool)',
      format_item = function(t)
        return t.name .. (t.description and (' — ' .. short_desc(t)) or '')
      end,
      preview = function(t) return M.tool_preview(t) end,
      preview_title = 'MCP tool',
    }, function(t)
      if t then with_name(t.name, t) end
    end)
  end)
end

local function mcp_request()
  return vim.json.encode({
    jsonrpc = '2.0', id = 1, method = 'initialize', params = {},
  }) .. '\n' .. vim.json.encode({
    jsonrpc = '2.0', id = 2, method = 'tools/list', params = vim.empty_dict(),
  }) .. '\n'
end

local function parse_tools(out)
  local tools = nil
  for line in (out or ''):gmatch('[^\n]+') do
    local ok, msg = pcall(vim.json.decode, line)
    if ok and type(msg) == 'table' and msg.id == 2 and type(msg.result) == 'table' then
      tools = msg.result.tools
    end
  end
  if type(tools) ~= 'table' then return nil end
  for i, t in ipairs(tools) do tools[i] = clean_tool(t) end
  return tools
end

--- Tools loaded synchronously for `:Wc3Tool` completion (cached).
function M.complete_tool(arglead, cmdline, cursorpos)
  local before = (cmdline or ''):sub(1, (cursorpos or #cmdline) - 1)
  local _, spaces = before:gsub('%s+', ' ')
  if spaces >= 2 then return {} end
  local tools = M._tools
  if not tools then
    local r = project.run_wc3_sync({ 'mcp' }, { input = mcp_request(), timeout = 3000 })
    if r and r.code == 0 then
      tools = parse_tools(r.out)
      if tools then M._tools = tools end
    end
  end
  if not tools then return {} end
  local out = {}
  local lead = (arglead or ''):lower()
  for _, t in ipairs(tools) do
    local n = t.name or ''
    if lead == '' or n:lower():sub(1, #lead) == lead then out[#out + 1] = n end
  end
  table.sort(out)
  return out
end

-- ------------------------------------------------------------ wc3 run

--- The game folder a project's `[project] game=` names (first there),
--- or nil.
local function project_game_folder()
  local mpath = project.manifest_of(nil)
  if not mpath then return nil end
  local root = util.dirname(mpath)
  local text = util.read_file(mpath) or ''
  for _, raw in ipairs(manifest.get(text, 'project', 'game')) do
    local g = manifest.unvalue(raw)
    if g ~= '' then
      if g:sub(1, 1) ~= '/' and not g:match('^%a:') then g = util.join(root, g) end
      local st = vim.uv.fs_stat(g)
      if st and st.type == 'directory' then return g end
    end
  end
  return nil
end

--- What `:Wc3Run [folder] [args...]` runs: `{folder, args}` for a folder
--- argument or the project's `game=`; nil + `extra` (game arguments)
--- when a folder has to be picked.
function M.run_plan(args, project_game)
  args = args or {}
  local extra = {}
  if #args > 0 and args[1] ~= '' then
    local cand = vim.fn.expand(args[1])
    local st = vim.uv.fs_stat(cand)
    if st and st.type == 'directory' then
      for i = 2, #args do extra[#extra + 1] = args[i] end
      return { folder = cand, args = extra }
    end
  end
  if project_game then
    extra = {}
    for _, a in ipairs(args) do
      if a ~= '' then extra[#extra + 1] = a end
    end
    return { folder = project_game, args = extra }
  end
  for _, a in ipairs(args) do
    if a ~= '' then extra[#extra + 1] = a end
  end
  return nil, extra
end

--- `:Wc3Run [folder] [args...]`: Warcraft III 1.26a by wc3-run in a
--- floating terminal (the project's game folder unless given).
function M.run(args)
  args = args or {}
  local plan, extra = M.run_plan(args, project_game_folder())
  local function launch(folder, game_args)
    if not folder then return end
    local bin, why = server.find_cli()
    if not bin then return util.error('WC3: ' .. tostring(why or 'no wc3 CLI binary')) end
    local cmd = { bin, 'run', folder }
    for _, a in ipairs(game_args or {}) do cmd[#cmd + 1] = a end
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = 'terminal'
    local win = vim.api.nvim_open_win(buf, true, {
      relative = 'editor', width = math.floor(vim.o.columns * 0.9),
      height = math.floor(vim.o.lines * 0.8),
      row = math.floor(vim.o.lines * 0.1), col = math.floor(vim.o.columns * 0.05),
      border = 'rounded', title = 'Warcraft III (wc3 run)', title_pos = 'left',
    })
    local job = vim.fn.termopen(cmd, { cwd = util.dirname(folder) or vim.uv.cwd() })
    M._run_job = { job = job, buf = buf }
    vim.api.nvim_create_autocmd('TermClose', {
      buffer = buf,
      callback = function()
        if M._run_job and M._run_job.job == job then M._run_job = nil end
        if vim.api.nvim_win_is_valid(win) then
          pcall(vim.api.nvim_win_close, win, true)
        end
      end,
    })
  end
  if plan then return launch(plan.folder, plan.args) end
  require('neowar.game').pick({ prompt = 'Warcraft III to run (wc3 run)' }, function(f)
    if f then launch(f, extra) end
  end)
end

return M
