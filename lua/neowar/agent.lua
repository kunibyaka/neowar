-- MCP tools with a TUI form of their own: `jass_state` (run the map's
-- script without the game) and `game_play` (play a `.scenario` in the
-- game out of sight, its pictures and state afterwards). The tools
-- themselves are the binary's (`wc3 tool <name>`, JSON arguments on
-- stdin); this is the shell around them.

local util = require('neowar.util')
local project = require('neowar.project')
local pick = require('neowar.pick')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function err_text(r)
  local e = trim(r and r.err)
  if e == '' then e = trim(r and r.out) end
  if e == '' then e = 'exit code ' .. tostring(r and r.code or '?') end
  return (e:gsub('^error: ', ''))
end

--- Call one MCP tool: `wc3 tool <name>` with `args` encoded as JSON.
--- `cb(result|nil, error|nil, raw)`.
function M.call_tool(name, args, opts, cb)
  opts = opts or {}
  local input = vim.json.encode(args or {})
  project.run_wc3({ 'tool', name }, {
    cwd = opts.cwd,
    input = input,
  }, function(r)
    if r.code ~= 0 then
      return cb(nil, err_text(r), r)
    end
    local ok, decoded = pcall(vim.json.decode, r.out or '')
    if not ok then
      return cb(nil, ('wc3 tool %s: the answer is not JSON'):format(name), r)
    end
    cb(decoded, nil, r)
  end)
end

--- Call one MCP tool through `wc3 mcp` and return its full MCP content
--- array (`{type="text", text=...}`, `{type="image", data=<base64>, ...}`):
--- the CLI `wc3 tool` drops images; pictures need this.
--- `cb({content={...}}|nil, error|nil)`.
function M.call_tool_content(name, args, opts, cb)
  opts = opts or {}
  local lines = {
    vim.json.encode({
      jsonrpc = '2.0', id = 1, method = 'initialize',
      params = {
        protocolVersion = '2025-06-18', capabilities = {},
        clientInfo = { name = 'neowar', version = '1' },
      },
    }),
    vim.json.encode({ jsonrpc = '2.0', method = 'notifications/initialized' }),
    vim.json.encode({
      jsonrpc = '2.0', id = 2, method = 'tools/call',
      params = { name = name, arguments = args or {} },
    }),
  }
  local payload = table.concat(lines, '\n') .. '\n'
  project.run_wc3({ 'mcp' }, { cwd = opts.cwd, input = payload }, function(r)
    if r.code ~= 0 then
      return cb(nil, err_text(r))
    end
    local resp = nil
    for line in tostring(r.out or ''):gmatch('[^\n]+') do
      local ok, msg = pcall(vim.json.decode, line)
      if ok and type(msg) == 'table' and msg.id == 2 then
        resp = msg
        break
      end
    end
    if not resp then
      return cb(nil, ('wc3 mcp: no answer for %s'):format(name))
    end
    if resp.error then
      return cb(nil, tostring(resp.error.message or resp.error))
    end
    local result = type(resp.result) == 'table' and resp.result or {}
    local content = type(result.content) == 'table' and result.content or {}
    if result.isError then
      local parts = {}
      for _, c in ipairs(content) do
        if type(c) == 'table' and type(c.text) == 'string' then parts[#parts + 1] = c.text end
      end
      local text = table.concat(parts, '\n')
      return cb(nil, text ~= '' and text or ('wc3 mcp: %s failed'):format(name))
    end
    cb({ content = content }, nil, r)
  end)
end

local function open_split_file(path)
  vim.cmd('split ' .. vim.fn.fnameescape(path))
end

local function open_external(path)
  local cfg = require('neowar.config').get()
  local cmd = cfg.image_command
  if cmd and #cmd > 0 then
    local argv = vim.deepcopy(cmd)
    argv[#argv + 1] = path
    vim.system(argv, {}, function() end)
    return
  end
  if vim.ui.open then
    vim.ui.open('file://' .. path)
  else
    util.info('WC3: ' .. path)
  end
end
M.open_external = open_external

--- Parse `jass_state` arguments: `[seconds] [key=value ...]`.
--- Keys: `seconds=`, `players=`, `chat=`, `spells=`. Values may be
--- short forms (`players=0,1:computer`; `chat=1.5@0:hello;2@1:bye`;
--- `spells=1@Hpal:A000:2[:target]`) or inline JSON arrays starting `[`.
--- Returns `opts, positionals, error`.
function M._parse_jass_args(arg)
  local tokens
  if arg == nil then
    tokens = {}
  elseif type(arg) == 'string' then
    tokens = vim.split(trim(arg), '%s+')
  elseif type(arg) == 'table' then
    tokens = vim.deepcopy(arg)
  else
    tokens = { tostring(arg) }
  end
  if #tokens == 1 and tokens[1] == '' then tokens = {} end
  local opts = { seconds = 0 }
  local pos = {}
  local seconds_set = false
  local function parse_json_list(v, what)
    local ok, decoded = pcall(vim.json.decode, v)
    if not ok or type(decoded) ~= 'table' then return nil, what .. ': bad JSON' end
    return decoded
  end
  local function parse_players(v)
    if v:sub(1, 1) == '[' then return parse_json_list(v, 'players') end
    local out = {}
    for part in (v .. ','):gmatch('([^,]*),') do
      part = trim(part)
      if part ~= '' then
        local bits = vim.split(part, ':', { plain = true })
        local id = tonumber(trim(bits[1] or ''))
        if not id then return nil, 'players: no number in ' .. part end
        local seat = { id = id }
        local rest = {}
        for k = 2, #bits do
          local b = trim(bits[k])
          if b ~= '' then rest[#rest + 1] = b end
        end
        if rest[1] and rest[1]:lower() == 'computer' then
          seat.computer = true
          if rest[2] then seat.name = rest[2] end
        elseif rest[1] then
          seat.name = rest[1]
        end
        out[#out + 1] = seat
      end
    end
    return out
  end
  local function parse_chat(v)
    if v:sub(1, 1) == '[' then return parse_json_list(v, 'chat') end
    local out = {}
    for part in (v .. ';'):gmatch('([^;]*);') do
      part = trim(part)
      if part ~= '' then
        local at, player, text = part:match('^([%d%.]+)@(%d+):(.*)$')
        if not at then return nil, 'chat: expected at@player:text (got ' .. part .. ')' end
        out[#out + 1] = { at = tonumber(at), player = tonumber(player), text = text }
      end
    end
    return out
  end
  local function parse_spells(v)
    if v:sub(1, 1) == '[' then return parse_json_list(v, 'spells') end
    local out = {}
    for part in (v .. ';'):gmatch('([^;]*);') do
      part = trim(part)
      if part ~= '' then
        local at, unit, rest = part:match('^([%d%.]+)@([^:]+):(.*)$')
        if not at then
          return nil, 'spells: expected at@unit:ability[:level[:target]] (got ' .. part .. ')'
        end
        local bits = vim.split(rest, ':', { plain = true })
        local ability = trim(bits[1] or '')
        if ability == '' then return nil, 'spells: no ability in ' .. part end
        local sp = { at = tonumber(at), unit = trim(unit), ability = ability }
        if bits[2] and trim(bits[2]) ~= '' then sp.level = tonumber(trim(bits[2])) end
        if bits[3] and trim(bits[3]) ~= '' then sp.target = trim(bits[3]) end
        out[#out + 1] = sp
      end
    end
    return out
  end
  for _, t in ipairs(tokens) do
    local key, val = t:match('^([%w_]+)=(.*)$')
    if key == 'seconds' then
      local n = tonumber(val)
      if not n or n < 0 or n ~= n then return nil, nil, 'seconds must be a non-negative number' end
      opts.seconds = n
      seconds_set = true
    elseif key == 'players' then
      local v, err = parse_players(val)
      if not v then return nil, nil, err end
      opts.players = v
    elseif key == 'chat' then
      local v, err = parse_chat(val)
      if not v then return nil, nil, err end
      opts.chat = v
    elseif key == 'spells' then
      local v, err = parse_spells(val)
      if not v then return nil, nil, err end
      opts.spells = v
    elseif key then
      return nil, nil, 'unknown option ' .. key .. '='
    elseif tonumber(t) and not seconds_set then
      local n = tonumber(t)
      if n < 0 or n ~= n then return nil, nil, 'seconds must be a non-negative number' end
      opts.seconds = n
      seconds_set = true
    else
      pos[#pos + 1] = t
    end
  end
  return opts, pos, nil
end

local function build_state_args(root, built, opts)
  local args = {
    path = built.script,
    archive = built.out,
    project = root,
    seconds = opts.seconds or 0,
    limit = 1000,
  }
  if opts.players ~= nil then args.players = opts.players end
  if opts.chat ~= nil then args.chat = opts.chat end
  if opts.spells ~= nil then args.spells = opts.spells end
  return args
end

local function show_state(root, state, sector)
  local uri = 'wc3state://' .. root .. (sector and ('#' .. sector) or '')
  local buf = util.scratch(uri, table.concat(util.pretty_json(state), '\n'), 'json', false)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].modified = false
  local win = vim.fn.bufwinid(buf)
  if win == -1 then
    vim.cmd('split')
    vim.api.nvim_win_set_buf(0, buf)
  else
    vim.api.nvim_set_current_win(win)
  end
  return uri, buf
end

local function save_state_artifact(root, name, data)
  local path = util.join(root, '.wc3', name)
  local text = table.concat(util.pretty_json(data), '\n') .. '\n'
  local ok = util.write_file(path, text)
  return ok and path or nil
end

local function save_prev_build(root, built)
  local ext = util.ext_of(built.out or '')
  if ext ~= 'w3x' and ext ~= 'w3m' then return nil end
  local data = util.read_file(built.out)
  if not data then return nil end
  local dest = util.join(root, '.wc3', 'jass-prev.' .. ext)
  if not util.write_file(dest, data) then return nil end
  util.write_file(util.join(root, '.wc3', 'jass-prev.json'),
    vim.json.encode({ archive = dest, script = built.script }) .. '\n')
  return { archive = dest, script = built.script }
end

local function load_prev_build(root)
  local meta_path = util.join(root, '.wc3', 'jass-prev.json')
  local text = util.read_file(meta_path)
  if not text then return nil end
  local ok, meta = pcall(vim.json.decode, text)
  if not ok or type(meta) ~= 'table' or type(meta.archive) ~= 'string' then return nil end
  if not vim.uv.fs_stat(meta.archive) then return nil end
  return { archive = meta.archive, script = meta.script or 'war3map.j' }
end

local function build_project(manifest_path, root, cb)
  M.call_tool('project_build', { path = manifest_path }, { cwd = root }, function(built, err)
    if err then return cb(nil, err) end
    if type(built) ~= 'table' then return cb(nil, 'the build gave no answer.') end
    if type(built.errors) == 'table' and #built.errors > 0 then
      return cb(nil, 'build failed: ' .. tostring(built.errors[1]))
    end
    local out = built.out
    if type(out) ~= 'string' or out == '' then return cb(nil, 'the build gave no map.') end
    local script = built.script
    if type(script) ~= 'string' or script == '' then script = 'war3map.j' end
    cb({ out = out, script = script })
  end)
end

local function diff_summary(res)
  if type(res) ~= 'table' then return 'unknown' end
  if res.same == true then return 'identical' end
  local parts = {}
  local function add(label, v)
    local n = 0
    if type(v) == 'table' then n = tonumber(v.total) or #v else n = tonumber(v) or 0 end
    if n > 0 then parts[#parts + 1] = ('%s=%d'):format(label, n) end
  end
  add('only_here', res.only_here)
  add('only_there', res.only_there)
  add('globals', res.globals)
  add('calls', res.other_calls)
  add('world', res.world)
  return 'different' .. (#parts > 0 and (' (' .. table.concat(parts, ', ') .. ')') or '')
end

local function pick_state_manifest(prompt, cb)
  local here = project.manifest_of(nil) or M._last_state_manifest or util.manifest_of(vim.uv.cwd())
  project.pick_manifest(here, prompt, function(manifest_path)
    if manifest_path then M._last_state_manifest = manifest_path end
    cb(manifest_path)
  end)
end

--- `:Wc3JassState [seconds] [players=…] [chat=…] [spells=…]`: build
--- the project's map and run its `config`/`main` (and `seconds` of game
--- time) on wc3-run's VM, no game; the state as JSON in a split buffer.
--- Saves `.wc3/jass-state.json` and a copy of the built map for a
--- later `:Wc3JassStateDiff`.
function M.jass_state(arg)
  local opts, pos, perr = M._parse_jass_args(arg)
  if perr then return util.error('WC3: Jass State: ' .. perr) end
  if #pos > 0 then
    return util.error('WC3: Jass State: unexpected argument ' .. tostring(pos[1]) .. '.')
  end
  pick_state_manifest("The script of which project's map?", function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    project.save_files(root)
    build_project(manifest_path, root, function(built, berr)
      if berr then
        if berr:sub(1, 13) == 'build failed:' or berr == 'the build gave no answer.'
          or berr == 'the build gave no map.' then
          return util.error('WC3: Jass State: ' .. berr)
        end
        return util.error('WC3: Jass State: ' .. tostring(berr))
      end
      M.call_tool('jass_state', build_state_args(root, built, opts), { cwd = root },
        function(state, state_err)
          if state_err then return util.error('WC3: Jass State: ' .. state_err) end
          if type(state) ~= 'table' then
            return util.error('WC3: Jass State: the tool gave no state.')
          end
          local artifact = save_state_artifact(root, 'jass-state.json', state)
          save_prev_build(root, built)
          local uri = show_state(root, state)
          local problem_count = type(state.problems) == 'table' and #state.problems or 0
          util.info(('WC3: Jass State (seconds=%s): %d problem(s); state in %s%s')
            :format(tostring(opts.seconds or 0), problem_count, uri,
              artifact and (' (saved ' .. artifact .. ')') or ''))
        end)
    end)
  end)
end

--- `:Wc3JassStateDiff [previous-map-or-script-or-state.json] [options]`:
--- build the current map and compare it (on the VM) with the last
--- saved build (`.wc3/jass-prev.w3x`), or an explicit previous map /
--- script / recorded game state (`.json`). Saves the current build as
--- the next previous and `.wc3/jass-state-diff.json`.
function M.jass_state_diff(arg)
  local opts, pos, perr = M._parse_jass_args(arg)
  if perr then return util.error('WC3: Jass State Diff: ' .. perr) end
  if #pos > 1 then
    return util.error('WC3: Jass State Diff: expected one previous map/script/state path.')
  end
  pick_state_manifest("The script of which project's map?", function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    project.save_files(root)
    build_project(manifest_path, root, function(built, berr)
      if berr then return util.error('WC3: Jass State Diff: ' .. tostring(berr)) end
      local args = build_state_args(root, built, opts)
      local prev_path = pos[1]
      if prev_path then
        prev_path = vim.fn.expand(prev_path)
        if prev_path:sub(1, 1) ~= '/' and not prev_path:match('^%a:') then
          local try_root = util.join(root, prev_path)
          if vim.uv.fs_stat(try_root) then prev_path = try_root
          else prev_path = util.join(vim.uv.cwd(), prev_path) end
        end
        prev_path = vim.fs.normalize(prev_path)
        if not vim.uv.fs_stat(prev_path) then
          return util.error('WC3: Jass State Diff: no such previous file ' .. prev_path)
        end
        local ext = util.ext_of(prev_path)
        if ext == 'json' then
          args.with_recorded = prev_path
        elseif ext == 'w3x' or ext == 'w3m' then
          args.with = built.script
          args.with_archive = prev_path
        elseif ext == 'j' or ext == 'jvm' or ext == 'jass' then
          args.with = prev_path
        else
          return util.error('WC3: Jass State Diff: unsupported previous file ' .. prev_path)
        end
      else
        local prev = load_prev_build(root)
        if not prev then
          return util.error('WC3: Jass State Diff: no previous build saved; run :Wc3JassState first or pass a map/script/state.json.')
        end
        args.with = prev.script
        args.with_archive = prev.archive
      end
      M.call_tool('jass_state', args, { cwd = root }, function(res, err)
        if err then return util.error('WC3: Jass State Diff: ' .. err) end
        if type(res) ~= 'table' then
          return util.error('WC3: Jass State Diff: the tool gave no comparison.')
        end
        local artifact = save_state_artifact(root, 'jass-state-diff.json', res)
        save_prev_build(root, built)
        local uri = show_state(root, res, 'diff')
        util.info(('WC3: Jass State diff: %s; result in %s%s')
          :format(diff_summary(res), uri, artifact and (' (saved ' .. artifact .. ')') or ''))
      end)
    end)
  end)
end

--- `:Wc3JassStateCompare [state.json] [options]`: build the current map
--- and compare the VM's state with a game-recorded state (default
--- `.wc3/play/state.json`) through `with_recorded`.
function M.jass_state_compare(arg)
  local opts, pos, perr = M._parse_jass_args(arg)
  if perr then return util.error('WC3: Jass State Compare: ' .. perr) end
  if #pos > 1 then
    return util.error('WC3: Jass State Compare: expected one recorded state file.')
  end
  pick_state_manifest("The script of which project's map?", function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    project.save_files(root)
    local state_path = pos[1]
    if state_path then
      state_path = vim.fn.expand(state_path)
      if state_path:sub(1, 1) ~= '/' and not state_path:match('^%a:') then
        local try_root = util.join(root, state_path)
        if vim.uv.fs_stat(try_root) then state_path = try_root
        else state_path = util.join(vim.uv.cwd(), state_path) end
      end
      state_path = vim.fs.normalize(state_path)
    else
      local def = util.join(root, '.wc3', 'play', 'state.json')
      if vim.uv.fs_stat(def) then state_path = def end
    end
    if not state_path or not vim.uv.fs_stat(state_path) then
      return util.error('WC3: Jass State Compare: no recorded state file'
        .. (state_path and (' ' .. state_path) or ' (run :Wc3GamePlay with a state step)') .. '.')
    end
    build_project(manifest_path, root, function(built, berr)
      if berr then return util.error('WC3: Jass State Compare: ' .. tostring(berr)) end
      local args = build_state_args(root, built, opts)
      args.with_recorded = state_path
      M.call_tool('jass_state', args, { cwd = root }, function(res, err)
        if err then return util.error('WC3: Jass State Compare: ' .. err) end
        if type(res) ~= 'table' then
          return util.error('WC3: Jass State Compare: the tool gave no comparison.')
        end
        local artifact = save_state_artifact(root, 'jass-state-compare.json', res)
        local uri = show_state(root, res, 'compare')
        util.info(('WC3: Jass State compare: %s; result in %s%s')
          :format(diff_summary(res), uri, artifact and (' (saved ' .. artifact .. ')') or ''))
      end)
    end)
  end)
end

local function scenario_text(path)
  local buf = util.buf_for_file(path)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  end
  return util.read_file(path) or ''
end

local function write_result_page(scenario, result, into)
  local lines = {
    '# ' .. util.basename(scenario),
    '',
  }
  for _, s in ipairs(result.shots or {}) do
    local name = util.basename(tostring(s.file or ''))
    lines[#lines + 1] = '**' .. tostring(s.step or '') .. '**'
    lines[#lines + 1] = ''
    lines[#lines + 1] = ('![%s](%s)'):format(tostring(s.step or ''), name)
    lines[#lines + 1] = ''
  end
  if type(result.not_done) == 'table' and #result.not_done > 0 then
    lines[#lines + 1] = 'Not done: ' .. table.concat(result.not_done, '; ')
    lines[#lines + 1] = ''
  end
  local state = result.state
  if type(state) == 'string' and state ~= '' and not state:find('^not written') then
    local name = util.basename(state)
    lines[#lines + 1] = ("The script's state: [%s](%s)"):format(name, name)
    lines[#lines + 1] = ''
  end
  if type(result.problems) == 'table' and #result.problems > 0 then
    lines[#lines + 1] = "Problems the game's log has:"
    lines[#lines + 1] = ''
    lines[#lines + 1] = '```'
    for _, p in ipairs(result.problems) do lines[#lines + 1] = tostring(p) end
    lines[#lines + 1] = '```'
    lines[#lines + 1] = ''
  end
  if type(result.log) == 'string' and result.log ~= '' then
    lines[#lines + 1] = ("[The game's log](%s)"):format(util.basename(result.log))
  end
  lines[#lines + 1] = ''
  local path = util.join(into, 'result.md')
  util.write_file(path, table.concat(lines, '\n'))
  return path
end

local function archive_play_result(play_dir, result, result_md)
  local stamp = os.date('%Y%m%d-%H%M%S')
  local dest = util.join(play_dir, stamp)
  local n = 2
  while vim.uv.fs_stat(dest) do
    dest = util.join(play_dir, stamp .. '-' .. tostring(n))
    n = n + 1
  end
  vim.fn.mkdir(dest, 'p')
  local copied, seen = {}, {}
  local function copy(src)
    if type(src) ~= 'string' or src == '' then return end
    local name = util.basename(src)
    if name == '' or seen[name] then return end
    seen[name] = true
    local data = util.read_file(src)
    if data then
      util.write_file(util.join(dest, name), data)
      copied[#copied + 1] = name
    end
  end
  copy(result_md)
  for _, s in ipairs(result.shots or {}) do copy(s.file) end
  if type(result.state) == 'string' and result.state ~= ''
    and not result.state:find('^not written') then
    copy(result.state)
  end
  if type(result.log) == 'string' then copy(result.log) end
  return dest, copied
end

local function handle_scenario_error(path, err)
  local errors = {}
  for line in (tostring(err or '') .. '\n'):gmatch('([^\n]*)\n') do
    local lnum, msg = line:match('^%s*line%s+(%d+)%s*:%s*(.-)%s*$')
    if lnum then
      errors[#errors + 1] = { lnum = tonumber(lnum), text = msg }
    end
  end
  if #errors == 0 then return false end
  local name = vim.api.nvim_buf_get_name(0)
  if name ~= path then
    pcall(vim.cmd, 'edit ' .. vim.fn.fnameescape(path))
  end
  local buf = vim.api.nvim_get_current_buf()
  local qf = {}
  for _, e in ipairs(errors) do
    qf[#qf + 1] = {
      bufnr = buf, filename = path, lnum = e.lnum, col = 1,
      text = e.text, type = 'E',
    }
  end
  vim.fn.setqflist({}, 'r', { title = 'WC3: scenario steps', items = qf })
  local n = vim.api.nvim_buf_line_count(buf)
  pcall(vim.api.nvim_win_set_cursor, 0, { math.min(errors[1].lnum, n), 0 })
  pcall(vim.cmd, 'normal! zz')
  util.notify(('WC3: game_play: %d scenario step error(s): %s; see quickfix (:copen)')
    :format(#errors, errors[1].text), vim.log.levels.ERROR)
  return true
end

local function show_result(scenario, result, into)
  local result_md = write_result_page(scenario, result, into)
  local history, copied = archive_play_result(into, result, result_md)
  M._last_play_history = history
  local items = {}
  items[#items + 1] = {
    label = 'Summary (result.md)',
    kind = 'file',
    path = result_md,
    preview = vim.split(util.read_file(result_md) or '', '\n', { plain = true }),
  }
  for _, s in ipairs(result.shots or {}) do
    local file = tostring(s.file or '')
    items[#items + 1] = {
      label = ('shot: %s (%s, %sx%s)'):format(tostring(s.step or ''), util.basename(file),
        tostring(s.width or '?'), tostring(s.height or '?')),
      kind = 'image',
      path = file,
      preview = {
        'step: ' .. tostring(s.step or ''),
        'file: ' .. file,
        ('size: %s x %s'):format(tostring(s.width or '?'), tostring(s.height or '?')),
        '',
        'Enter: open the picture in the image viewer',
      },
    }
  end
  if type(result.state) == 'string' and result.state ~= ''
    and not result.state:find('^not written') then
    items[#items + 1] = {
      label = 'state: ' .. util.basename(result.state),
      kind = 'state',
      path = result.state,
      preview = { 'The state the map\'s script left:', result.state },
    }
  end
  if type(result.log) == 'string' and result.log ~= '' then
    items[#items + 1] = {
      label = 'game log: ' .. util.basename(result.log),
      kind = 'log',
      path = result.log,
      preview = { "The game's log:", result.log },
    }
  end
  local problems = type(result.problems) == 'table' and #result.problems or 0
  util.info(('WC3: game_play: %d shot(s), %d problem(s); result in %s; history in %s')
    :format(#(result.shots or {}), problems, result_md, history))
  _ = copied
  pick.select(items, {
    prompt = 'WC3: game_play result — ' .. util.basename(scenario),
    format_item = function(it) return it.label end,
    preview = function(it) return it.preview end,
    preview_title = 'game_play',
  }, function(it)
    if not it then return end
    if it.kind == 'image' then
      open_external(it.path)
    elseif it.kind == 'log' then
      require('neowar.logs').open_path(it.path, 'all')
    elseif it.kind == 'file' or it.kind == 'state' then
      open_split_file(it.path)
    end
  end)
end

local function last_scenario_file()
  return util.join(vim.fn.stdpath('state'), 'neowar', 'last-scenario.txt')
end

local function record_last_scenario(path)
  util.write_file(last_scenario_file(), path .. '\n')
end

function M.last_scenario()
  local p = util.read_file(last_scenario_file())
  if not p then return nil end
  p = trim(p)
  return p ~= '' and p or nil
end

local SCENARIO_TEMPLATE = table.concat({
  '// A scenario: the map built and played out of sight, its pictures shown after.',
  '// A step a line, its time from the map\'s first picture: 3s shot start',
  '// click x y, rclick, dclick, drag x0 y0 x1 y1, wheel x y n,',
  '// key F10, chord Ctrl 1, type text, state',
  '',
  '3s shot start',
  '4s click 0.5 0.45',
  '5s shot clicked',
  '',
}, '\n')

--- `:Wc3NewScenario [file]`: create (or open) a `.scenario` template.
function M.new_scenario(arg)
  local path
  if arg ~= nil and trim(tostring(arg)) ~= '' then
    path = trim(tostring(arg))
  else
    local m = project.manifest_of(nil) or util.manifest_of(vim.uv.cwd())
    local root = m and util.dirname(m) or vim.uv.cwd()
    local default = util.join(root, 'test.scenario')
    return vim.ui.input({
      prompt = 'New scenario file: ', default = default, completion = 'file',
    }, function(v)
      if v ~= nil and trim(v) ~= '' then M.new_scenario(trim(v)) end
    end)
  end
  path = vim.fn.expand(path)
  if path:sub(1, 1) ~= '/' and not path:match('^%a:') then
    path = util.join(vim.uv.cwd(), path)
  end
  path = vim.fs.normalize(path)
  if not vim.uv.fs_stat(path) then
    local ok, err = util.write_file(path, SCENARIO_TEMPLATE)
    if not ok then return util.error('WC3: new scenario: ' .. tostring(err)) end
    util.info('WC3: new scenario ' .. path)
  else
    util.info('WC3: scenario exists: ' .. path)
  end
  vim.cmd.edit(vim.fn.fnameescape(path))
  return path
end

--- `:Wc3GamePlayLast`: play the scenario last started by `:Wc3GamePlay`.
function M.game_play_last()
  local p = M.last_scenario()
  if not p then
    return util.notify('WC3: no last scenario yet: play one with :Wc3GamePlay first.', vim.log.levels.WARN)
  end
  if not vim.uv.fs_stat(p) then
    return util.error('WC3: game_play: last scenario not found: ' .. p)
  end
  return M.game_play(p)
end

--- `:Wc3GamePlay [scenario]`: save the project's files, build its map
--- and run `wc3 tool game_play` with the scenario's steps; write
--- `.wc3/play/result.md` and offer the result's shots, state and log.
function M.game_play(arg)
  local scenario
  if arg ~= nil and trim(tostring(arg)) ~= '' then
    scenario = vim.fn.expand(trim(tostring(arg)))
  else
    local name = vim.api.nvim_buf_get_name(0)
    local _, path = util.id_and_path(name)
    if path ~= '' and (util.ext_of(path) == 'scenario' or vim.bo.filetype == 'wc3-scenario') then
      scenario = path
    end
  end
  local function go(path)
    if not path or path == '' then return end
    if path:sub(1, 1) ~= '/' and not path:match('^%a:') then
      path = util.join(vim.uv.cwd(), path)
    end
    if not vim.uv.fs_stat(path) then
      return util.error('WC3: game_play: no scenario file ' .. path)
    end
    path = vim.fs.normalize(path)
    record_last_scenario(path)
    local manifest_path = project.manifest_of(path)
    if not manifest_path then
      return util.error('WC3: game_play: the scenario is in no project (wc3.bni).')
    end
    local root = util.dirname(manifest_path)
    local steps = scenario_text(path)
    if trim(steps) == '' then
      return util.error('WC3: game_play: the scenario is empty.')
    end
    project.save_files(root)
    local into = util.join(root, '.wc3', 'play')
    vim.fn.mkdir(into, 'p')
    M.call_tool('game_play', {
      path = manifest_path,
      steps = steps,
      into = into,
    }, { cwd = root }, function(result, err)
      if err then
        if handle_scenario_error(path, err) then return end
        return util.error('WC3: game_play: ' .. err)
      end
      if type(result) ~= 'table' then
        return util.error('WC3: game_play: the tool gave no result.')
      end
      show_result(path, result, into)
    end)
  end
  if scenario then return go(scenario) end
  local root = project.manifest_of(nil)
  local base = root and util.dirname(root) or vim.uv.cwd()
  local found = vim.fs.find(function(name) return name:match('%.scenario$') end,
    { path = base, type = 'file', limit = 50 })
  if #found == 0 then
    return util.notify('WC3: open a .scenario file first (or pass one: :Wc3GamePlay <file>).', vim.log.levels.WARN)
  end
  if #found == 1 then return go(found[1]) end
  pick.select(found, {
    prompt = 'WC3: play which scenario?',
    preview = function(p)
      local lines = { p, '' }
      vim.list_extend(lines, vim.split(util.read_file(p) or '', '\n', { plain = true }))
      return lines
    end,
    preview_title = 'Scenario',
  }, function(chosen)
    if chosen then go(chosen) end
  end)
end

M._show_result = show_result
M._open_external = open_external

return M
