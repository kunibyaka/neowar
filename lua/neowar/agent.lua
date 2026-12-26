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

--- `:Wc3JassState [seconds]`: build the project's map and run its
--- `config`/`main` (and `seconds` of game time) on wc3-run's VM, no
--- game; the state as JSON in a split buffer.
function M.jass_state(arg)
  local seconds = 0
  if arg ~= nil and trim(tostring(arg)) ~= '' then
    local n = tonumber(trim(tostring(arg)))
    if not n or n < 0 or n ~= n then
      return util.error('WC3: Jass State: seconds must be a non-negative number.')
    end
    seconds = n
  end
  project.pick_manifest(nil, "The script of which project's map?", function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    project.save_files(root)
    M.call_tool('project_build', { path = manifest_path }, { cwd = root }, function(built, err)
      if err then return util.error('WC3: Jass State: ' .. err) end
      if type(built) ~= 'table' then
        return util.error('WC3: Jass State: the build gave no answer.')
      end
      if type(built.errors) == 'table' and #built.errors > 0 then
        return util.error('WC3: Jass State: build failed: ' .. tostring(built.errors[1]))
      end
      local out = built.out
      if type(out) ~= 'string' or out == '' then
        return util.error('WC3: Jass State: the build gave no map.')
      end
      local script = built.script
      if type(script) ~= 'string' or script == '' then script = 'war3map.j' end
      M.call_tool('jass_state', {
        path = script,
        archive = out,
        project = root,
        seconds = seconds,
        limit = 1000,
      }, { cwd = root }, function(state, state_err)
        if state_err then return util.error('WC3: Jass State: ' .. state_err) end
        if type(state) ~= 'table' then
          return util.error('WC3: Jass State: the tool gave no state.')
        end
        local uri = 'wc3state://' .. root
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
        local problem_count = type(state.problems) == 'table' and #state.problems or 0
        util.info(('WC3: Jass State (seconds=%s): %d problem(s); state in %s')
          :format(tostring(seconds), problem_count, uri))
      end)
    end)
  end)
end

local function scenario_text(path)
  local buf = vim.fn.bufnr(path)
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

local function show_result(scenario, result, into)
  local result_md = write_result_page(scenario, result, into)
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
  util.info(('WC3: game_play: %d shot(s), %d problem(s); result in %s')
    :format(#(result.shots or {}), problems, result_md))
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
      if err then return util.error('WC3: game_play: ' .. err) end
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
