-- The `:Wc3*` commands. Each mirrors the VS Code command of the same
-- name in `extension.js` (and friends), adapted to buffers/floats/
-- terminals. Visual editors that have no terminal form (World
-- Editor, model viewer, UI editor, console) have no TUI form and are
-- deliberately not offered; the text forms below cover their files.

local util = require('neowar.util')
local server = require('neowar.server')
local protocol = require('neowar.protocol')
local project = require('neowar.project')
local manifest = require('neowar.manifest')
local events = require('neowar.events')

local pick = require('neowar.pick')

local M = {}

local Q = protocol.QUERY

local function cfg()
  return require('neowar.config').get()
end

local function current_path()
  local name = vim.api.nvim_buf_get_name(0)
  local _, path = util.id_and_path(name)
  return path ~= '' and path or nil, name
end

local function current_id()
  local name = vim.api.nvim_buf_get_name(0)
  return (util.id_and_path(name))
end

local function manifest_text(path)
  local buf = util.buf_for_file(path)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  end
  return util.read_file(path) or ''
end

-- ------------------------------------------------------------ log buffer

local function log_buffer(title)
  local name = 'wc3log://' .. title:gsub('[^%w]+', '-')
  local buf = vim.fn.bufnr(name)
  if buf == -1 then
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, name)
  end
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, {})
  M._log_buf = buf
  return buf
end

local function log_append(buf, text)
  if text == nil or text == '' then return end
  vim.schedule(function()
    if not vim.api.nvim_buf_is_valid(buf) then return end
    local lines = vim.split(text, '\n', { plain = true })
    if lines[#lines] == '' then lines[#lines] = nil end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, -1, -1, false, lines)
    vim.bo[buf].modified = false
  end)
end

local function show_log(buf)
  local win = vim.fn.bufwinid(buf)
  if win ~= -1 then
    vim.api.nvim_set_current_win(win)
    return
  end
  vim.cmd('split')
  vim.api.nvim_win_set_buf(0, buf)
  vim.cmd('wincmd J')
  vim.cmd('resize 12')
end

--- The CLI job :Wc3StopBuild can stop ({handle, stopped}), or nil.
--- Only one streaming job runs at a time (the build/Test Map guard).
local running_job = nil

--- Parse build output into quickfix items. Best-effort: recognizes
--- `path:line:col: ...` / `path:line: ...` and plain `error: ...`.
local function quickfix_from_log(log, root)
  local items = {}
  for _, line in ipairs(vim.split(log or '', '\n', { plain = true })) do
    if line ~= '' then
      local file, lnum, col, text = line:match('^(.-):(%d+):(%d+):%s*(.*)$')
      if not file then
        file, lnum, text = line:match('^(.-):(%d+):%s*(.*)$')
        col = '1'
      end
      if file and lnum and text and text ~= '' and file ~= 'error' and file ~= 'warning' then
        local path = file
        if path:sub(1, 1) ~= '/' and root and root ~= '' then
          path = util.join(root, path)
        end
        items[#items + 1] = {
          filename = path,
          lnum = tonumber(lnum),
          col = tonumber(col) or 1,
          text = text,
          type = line:match('warning') and 'W' or 'E',
        }
      elseif line:match('^error:') or line:match('^warning:') then
        items[#items + 1] = {
          filename = root and util.join(root, 'wc3.bni') or '',
          lnum = 1,
          col = 1,
          text = line,
          type = line:match('^warning:') and 'W' or 'E',
        }
      end
    end
  end
  return items
end
M._quickfix_from_log = quickfix_from_log

local function set_build_quickfix(log, root, title)
  local items = quickfix_from_log(log, root)
  vim.fn.setqflist({}, ' ', {
    title = title or 'WC3 Build',
    items = items,
  })
  return #items
end

--- Run the CLI streaming into a log buffer. `cb(result)` at the end.
local function run_streaming(args, opts, cb)
  opts = opts or {}
  local bin = opts.bin or server.find_cli()
  if not bin then
    local buf = log_buffer(opts.title or 'wc3')
    log_append(buf, 'no wc3 CLI binary (see :Wc3BuildServer)\n')
    return cb and cb({ code = -1, out = '', err = 'no cli' })
  end
  local buf = opts.log_buf or log_buffer(opts.title or 'wc3')
  if opts.show ~= false then show_log(buf) end
  log_append(buf, '> ' .. bin .. ' ' .. table.concat(args, ' ') .. '\n')
  local out_chunks, err_chunks = {}, {}
  local job = { stopped = false }
  job.handle = vim.system(vim.list_extend({ bin }, args), {
    cwd = opts.cwd,
    stdin = opts.input,
    text = true,
    stdout = function(_, data)
      if data then
        out_chunks[#out_chunks + 1] = data
        log_append(buf, data)
      end
    end,
    stderr = function(_, data)
      if data then
        err_chunks[#err_chunks + 1] = data
        log_append(buf, data)
      end
    end,
  }, function(result)
    vim.schedule(function()
      if running_job == job then running_job = nil end
      if cb then
        cb({
          code = result.code,
          out = table.concat(out_chunks),
          err = table.concat(err_chunks),
          stopped = job.stopped,
        })
      end
    end)
  end)
  running_job = job
  return buf
end

-- ------------------------------------------------------------ build/test

local building = false
M._last_build = {} -- manifest path -> build name
M._last_build_result = {} -- manifest path -> {code, stopped, quickfix, errors, at}
M._building = false

function M.complete_build(arglead)
  local manifest_path = project.manifest_of(nil)
  if not manifest_path then return {} end
  local text = manifest_text(manifest_path)
  local out = {}
  for _, b in ipairs(manifest.builds_of(text)) do
    local name = b.name or ''
    if name ~= '' and vim.startswith(name, arglead or '') then
      out[#out + 1] = name
    end
  end
  return out
end

function M.build(arg, name)
  project.pick_manifest(arg, 'Build the map of which project?', function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    local text = manifest_text(manifest_path)
    local builds = manifest.builds_of(text)
    local function run(build_name)
      if building then return util.notify('WC3: a build is running.', vim.log.levels.WARN) end
      M._last_build[manifest_path] = build_name or ''
      project.save_files(root)
      building = true
      M._building = true
      events.emit(events.REFRESH, {})
      local args = { 'build', '--project', root }
      if build_name and build_name ~= '' then args[#args + 1] = build_name end
      run_streaming(args, { cwd = root, title = 'WC3 Build' }, function(result)
        building = false
        M._building = false
        local log = table.concat({ result.out or '', result.err or '' }, '')
        if result.stopped then
          M._last_build_result[manifest_path] = {
            stopped = true, code = result.code or -1, at = os.time(),
          }
          events.emit(events.BUILD_DONE, {
            manifest = manifest_path, root = root, build = build_name or '',
            stopped = true, code = result.code or -1, output = log,
          })
          return util.notify('WC3: build stopped.', vim.log.levels.WARN)
        end
        local qf = set_build_quickfix(log, root, 'WC3 Build')
        local n = 0
        for _ in ('\n' .. log):gmatch('\nerror: ') do n = n + 1 end
        M._last_build_result[manifest_path] = {
          code = result.code, quickfix = qf, errors = n, at = os.time(),
        }
        events.emit(events.BUILD_DONE, {
          manifest = manifest_path, root = root, build = build_name or '',
          code = result.code, stopped = false, quickfix = qf, errors = n,
          output = log,
        })
        if result.code == 2 then
          util.error(('WC3: built, with %d error%s in its script; %d quickfix item%s (see :copen / WC3 Build buffer)')
            :format(n, n == 1 and '' or 's', qf, qf == 1 and '' or 's'))
        elseif result.code == 0 then
          local built = (result.out or ''):match('^[^:]+: (.+?) %(')
          util.info('WC3: built ' .. (built or root))
          if qf == 0 then vim.fn.setqflist({}, ' ', { title = 'WC3 Build', items = {} }) end
        else
          util.error(('WC3: the build failed; %d quickfix item%s (see :copen / WC3 Build buffer).')
            :format(qf, qf == 1 and '' or 's'))
        end
      end)
    end
    local chosen = name
    if chosen == '' then chosen = nil end
    if chosen == nil and #builds > 1 then
      local has_default = false
      local labels = {}
      for _, b in ipairs(builds) do
        if b.name == '' then has_default = true end
        labels[#labels + 1] = b.name ~= '' and b.name or '(default)'
      end
      local last = M._last_build[manifest_path]
      if not has_default then
        table.sort(labels, function(a, b)
          if a == last then return true end
          if b == last then return false end
          return a < b
        end)
        return pick.select(labels, { prompt = 'Build which of ' .. root .. '?' }, function(picked)
          if picked then run(picked == '(default)' and '' or picked) end
        end)
      end
    end
    run(chosen)
  end)
end

--- Debounced build per project root (shared by build_on_save and
--- the external-change watch): a burst of writes/pushes across
--- projects must not starve or retarget each other's builds.
local build_timers = {}
local function schedule_build(root, ms)
  local fn = build_timers[root]
  if not fn then
    fn = util.debounce(ms, function()
      build_timers[root] = nil
      -- Another project's build holds the flag: retry shortly
      -- instead of dropping this root's rebuild.
      if building then return schedule_build(root, ms) end
      M.build(root .. '/wc3.bni')
    end)
    build_timers[root] = fn
  end
  fn()
end

--- Build after a project file is written (setup option
--- `build_on_save`): debounced, and silent while a build runs.
function M.register_build_on_save()
  local group = vim.api.nvim_create_augroup('neowar-build-on-save', { clear = true })
  vim.api.nvim_create_autocmd('BufWritePost', {
    group = group,
    callback = function(ev)
      local _, path = util.id_and_path(vim.api.nvim_buf_get_name(ev.buf))
      if path == '' then return end
      if not (require('neowar.lang').supported(vim.bo[ev.buf].filetype)
        or util.ext_of(path) == 'bni') then return end
      local manifest_path = util.manifest_of(path)
      if not manifest_path then return end
      schedule_build(util.dirname(manifest_path), 400)
    end,
  })
end

function M.unregister_build_on_save()
  pcall(vim.api.nvim_del_augroup_by_name, 'neowar-build-on-save')
end

--- Toggle `build_on_save` at runtime. `force` (boolean) sets it;
--- otherwise flips it. Returns the new state.
function M.toggle_build_on_save(force)
  local cfg = require('neowar.config').get()
  local on = force
  if on == nil then on = not cfg.build_on_save end
  cfg.build_on_save = on == true
  if cfg.build_on_save then M.register_build_on_save() else M.unregister_build_on_save() end
  util.info('WC3: build on save: ' .. (cfg.build_on_save and 'on' or 'off'))
  events.emit(events.REFRESH, {})
  return cfg.build_on_save
end

--- The running game's terminal job ({job=, buf=, win=, close=}), or nil.
--- `:Wc3StopTestMap` stops it; its on_exit clears it. A game that
--- stopped failing keeps its terminal (M._test_failed) until the next.
M._test_job = nil
M._test_failed = nil

--- Stop the running Test Map game.
function M.stop_test_map()
  local job = M._test_job
  if not job then
    return util.notify('WC3: no game is running.', vim.log.levels.WARN)
  end
  job.stopped = true
  M._test_job = nil
  pcall(vim.fn.jobstop, job.job)
  util.info('WC3: stopping the game...')
end

--- Build when a project file changes on disk outside Neovim (setup
--- option `build_on_external_change`): the server's File pushes,
--- debounced; builds' own outputs (.w3x) never match the extensions.
function M.register_watch_build()
  local exts = { j = true, zn = true, lua = true, as = true, bni = true, wts = true, fdf = true, toc = true }
  for ext in pairs(require('neowar.lang').BINARY_TEXT_EXTS) do exts[ext] = true end
  require('neowar.lsp').on_file_hook = function(msg)
    local _, path = util.id_and_path(msg.id or '')
    if path == '' or not exts[util.ext_of(path)] then return end
    local manifest_path = util.manifest_of(path)
    if not manifest_path then return end
    schedule_build(util.dirname(manifest_path), 800)
  end
end

function M.unregister_watch_build()
  require('neowar.lsp').on_file_hook = nil
end

--- Toggle `build_on_external_change` at runtime. `force` sets it;
--- otherwise flips it. Returns the new state.
function M.toggle_watch_build(force)
  local cfg = require('neowar.config').get()
  local on = force
  if on == nil then on = not cfg.build_on_external_change end
  cfg.build_on_external_change = on == true
  if cfg.build_on_external_change then M.register_watch_build() else M.unregister_watch_build() end
  util.info('WC3: build on external change: ' .. (cfg.build_on_external_change and 'on' or 'off'))
  events.emit(events.REFRESH, {})
  return cfg.build_on_external_change
end

--- Stop the running build (or Test Map preparation).
function M.stop_build()
  if not running_job then
    return util.notify('WC3: no build is running.', vim.log.levels.WARN)
  end
  running_job.stopped = true
  pcall(function() running_job.handle:kill(15) end)
  util.info('WC3: stopping the build...')
end

M._last_test = nil
M._last_test_build = {}
M._last_test_result = {} -- manifest path -> {phase, code, failed, stopped, errors, warnings, log, at}

local function test_map_command(bin, root, build_name)
  local cmd = { bin, 'test' }
  if build_name and build_name ~= '' then cmd[#cmd + 1] = build_name end
  cmd[#cmd + 1] = '--project'
  cmd[#cmd + 1] = root
  cmd[#cmd + 1] = '--no-start'
  return cmd
end
M._test_map_command = test_map_command

--- Parse the Test Map log into quickfix; returns error/warning counts.
local function test_map_quickfix(log_path, root, text, title)
  local logs = require('neowar.logs')
  local _, e, w = logs.quickfix(text or util.read_file(log_path) or '', {
    root = root, log_path = log_path, title = title or 'WC3 Test Map',
  })
  return e, w
end
M._test_map_quickfix = test_map_quickfix

function M.test_map(arg, build_name)
  project.pick_manifest(arg, 'Test the map of which project?', function(manifest_path)
    if not manifest_path then return end
    M._last_test = manifest_path
    local root = util.dirname(manifest_path)
    local build = (build_name and build_name ~= '') and build_name or nil
    M._last_test_build[manifest_path] = build or ''
    local logs = require('neowar.logs')
    local log_path = logs.test_map_log(root)
    if building then return util.notify('WC3: a build is running.', vim.log.levels.WARN) end
    project.save_files(root)
    local text = project.settings_text(manifest_path)
    project.settings_of(root, text, function(settings, err)
      if err then return util.error('WC3: ' .. err) end
      local status = settings.test or {}
      if not status.game then
        return pick.select({ 'Choose Folder…' }, {
          prompt = 'WC3: Test Map needs the Warcraft III folder: 1.26a (War3.exe, Game.dll) or Reforged.',
        }, function(choice)
          if choice then
            project.choose_game(manifest_path, function(written)
              if written then M.test_map(manifest_path, build) end
            end)
          end
        end)
      end
      if status.error then
        return pick.select({ 'Choose Another Folder…', 'Cancel' }, {
          prompt = 'WC3: Test Map: ' .. status.error,
        }, function(choice)
          if choice == 'Choose Another Folder…' then
            project.choose_game(manifest_path, function() end)
          end
        end)
      end
      building = true
      M._building = true
      events.emit(events.REFRESH, {})
      local bin = server.find_cli()
      if not bin then
        building = false
        M._building = false
        return util.error('WC3: no wc3 CLI binary (see :Wc3BuildServer)')
      end
      -- Built and copied, not started: what starts the game, as JSON;
      -- the game then runs in its own floating terminal.
      local job = { stopped = false }
      job.handle = vim.system(test_map_command(bin, root, build), {
        cwd = root, text = true, env = project.ujapi_env(),
      }, function(result)
        vim.schedule(function()
          if running_job == job then running_job = nil end
          building = false
          M._building = false
          if job.stopped then
            events.emit(events.REFRESH, {})
            return util.notify('WC3: Test Map preparation stopped.', vim.log.levels.WARN)
          end
          if result.code ~= 0 then
            local raw = (result.stdout or '') .. (result.stderr or '')
            logs.write(log_path, raw)
            local e, w = test_map_quickfix(log_path, root, raw, 'WC3 Test Map (build)')
            M._last_test_result[manifest_path] = {
              phase = 'build', code = result.code, failed = true, errors = e,
              warnings = w, log = log_path, at = os.time(),
            }
            events.emit(events.TEST_DONE, {
              manifest = manifest_path, root = root, build = build or '',
              phase = 'build', started = false, failed = true, code = result.code,
              errors = e, warnings = w, log = log_path,
            })
            local first = (result.stderr or ''):match('error: (.*)')
            local extra = (e + w) > 0 and (('; %d error(s), %d warning(s) in quickfix (:copen)'):format(e, w)) or ''
            return util.error('WC3: Test Map: '
              .. (first or ('see :Wc3TestLog (' .. log_path .. ')')) .. extra)
          end
          local ok, launch = pcall(vim.json.decode, result.stdout or '')
          if not ok or type(launch) ~= 'table' or not launch.program then
            events.emit(events.TEST_DONE, {
              manifest = manifest_path, root = root, build = build or '',
              phase = 'launch', started = false, failed = true, code = result.code or -1,
              log = log_path,
            })
            return util.info('WC3 Test Map: ' .. (result.stdout or ''))
          end
          -- A previous failed game's log is closed when the next starts.
          if M._test_failed then
            if M._test_failed.close then pcall(M._test_failed.close) end
            M._test_failed = nil
          end
          local cmd = vim.list_extend({ launch.program }, launch.args or {})
          logs.record_last(log_path)
          events.emit(events.TEST_STARTED, {
            manifest = manifest_path, root = root, build = build or '', log = log_path,
          })
          local rec
          rec = util.terminal_window(cmd, {
            cwd = launch.cwd,
            title = 'Warcraft III',
            log_path = log_path,
            on_log = function(p)
              logs.archive(p)
            end,
            on_exit = function(code, r)
              if M._test_job == r then M._test_job = nil end
              if r.stopped or code == 0 then
                M._last_test_result[manifest_path] = {
                  phase = 'game', code = code or 0, failed = false,
                  stopped = r.stopped == true, log = log_path, at = os.time(),
                }
                events.emit(events.TEST_DONE, {
                  manifest = manifest_path, root = root, build = build or '',
                  phase = 'game', started = true, failed = false,
                  stopped = r.stopped == true, code = code or 0, log = log_path,
                })
              end
            end,
            on_fail = function(code, r)
              M._test_failed = r
              local e, w = test_map_quickfix(log_path, root, nil, 'WC3 Test Map')
              M._last_test_result[manifest_path] = {
                phase = 'game', code = code or -1, failed = true,
                errors = e, warnings = w, log = log_path, at = os.time(),
              }
              events.emit(events.TEST_DONE, {
                manifest = manifest_path, root = root, build = build or '',
                phase = 'game', started = true, failed = true, code = code or -1,
                errors = e, warnings = w, log = log_path,
              })
              local extra = (e + w) > 0
                and ((' %d error(s), %d warning(s) in quickfix (:copen).'):format(e, w)) or ''
              util.notify(('WC3: the game stopped with code %s. Its log is in the terminal and saved (%s): :Wc3TestLog opens it, Y copies, q closes.%s')
                :format(tostring(code), log_path, extra), vim.log.levels.ERROR)
            end,
            on_close = function(r)
              if M._test_failed == r then M._test_failed = nil end
            end,
          })
          M._test_job = rec
          util.info('WC3 Test Map: ' .. (launch.done or ''))
        end)
      end)
      running_job = job
    end)
  end)
end

-- ------------------------------------------------------------ settings


function M.build_last()
  local manifest_path = project.manifest_of(nil)
  if not manifest_path then
    return util.notify('WC3: no project (wc3.bni) found for the current buffer.', vim.log.levels.WARN)
  end
  local name = M._last_build[manifest_path]
  if name == '' then name = nil end
  M.build(manifest_path, name)
end

--- `:Wc3TestLog [errors|warnings|all] [path]`: the last Test Map game's
--- log in a split with quickfix source locations.
function M.test_log(args)
  return require('neowar.logs').open(args)
end

--- `:Wc3Diagnostics [errors|warnings|all]`: project-wide diagnostics
--- picker with quickfix entries, source preview and quick fixes.
function M.diagnostics(args)
  return require('neowar.diagnostics').open(args)
end

--- `:Wc3Wts [path-or-map] [query...]`: pick a map's string table entry.
function M.wts(args)
  return require('neowar.wts').open(args)
end

--- `:Wc3Grep [query]`: case-insensitive literal search in project files.
function M.grep(query)
  return require('neowar.grep').open(query)
end

--- `:Wc3Symbols [workspace] [query]`: document or workspace symbols.
function M.symbols(args)
  return require('neowar.symbols').open(args)
end


--- `:Wc3CodeActions` (optional command range): LSP fixes/refactorings.
function M.code_actions(opts)
  return require('neowar.codeactions').open(opts)
end

--- `:Wc3Help`: contextual commands/keys for the current buffer.
function M.help()
  return require('neowar.help').open()
end

--- `:Wc3JassState [seconds] [players=...] [chat=...] [spells=...]`:
--- run the map's script without the game.
function M.jass_state(arg)
  return require('neowar.agent').jass_state(arg)
end

--- `:Wc3JassStateDiff [previous] [options]`: compare current build's VM
--- state with the previous saved build (or a map/script/recorded state).
function M.jass_state_diff(arg)
  return require('neowar.agent').jass_state_diff(arg)
end

--- `:Wc3JassStateCompare [state.json] [options]`: compare VM state with
--- a game-recorded state (default .wc3/play/state.json).
function M.jass_state_compare(arg)
  return require('neowar.agent').jass_state_compare(arg)
end

--- `:Wc3GamePlay [scenario]`: play a `.scenario` in the game out of sight.
function M.game_play(arg)
  return require('neowar.agent').game_play(arg)
end

--- `:Wc3GamePlayLast`: replay the last scenario.
function M.game_play_last()
  return require('neowar.agent').game_play_last()
end

--- `:Wc3NewScenario [file]`: create a `.scenario` template.
function M.new_scenario(arg)
  return require('neowar.agent').new_scenario(arg)
end

--- `:Wc3TakeCodeOut [map]`: take a map's custom script and custom-text
--- triggers into the project's code (`wct_extract`).
function M.take_code_out(arg)
  return require('neowar.takeout').take(arg)
end

--- `:Wc3TriggerSearch [query]`: search the project's triggers and
--- variables, with a preview and a jump to the trigger view.
function M.trigger_search(query)
  return require('neowar.trigger_search').search(query)
end

function M.test_map_last()
  local manifest_path = M._last_test or project.manifest_of(nil)
  if not manifest_path then
    return util.notify('WC3: no project to test (run :Wc3TestMap once).', vim.log.levels.WARN)
  end
  local build = M._last_test_build[manifest_path]
  if not build or build == '' then
    M.test_map(manifest_path)
  else
    M.test_map(manifest_path, build)
  end
end


function M.open_project(arg)
  project.pick_manifest(arg, 'Open which project?', function(manifest_path)
    if not manifest_path then return end
    vim.cmd.edit(vim.fn.fnameescape(manifest_path))
  end)
end

function M.project_root(arg)
  project.pick_manifest(arg, 'Which project?', function(manifest_path)
    if not manifest_path then return end
    util.info(util.dirname(manifest_path))
  end)
end

function M.cd_project(arg)
  project.pick_manifest(arg, 'Cd to which project?', function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    vim.cmd.cd(vim.fn.fnameescape(root))
    util.info('WC3: cwd = ' .. root)
  end)
end


--- `:Wc3Hub [project]`: the project dashboard/actions buffer.
function M.hub(arg)
  return require('neowar.hub').open(arg)
end

--- `:Wc3SettingsForm [project]`: project settings as an editable form.
function M.settings_form(arg)
  return require('neowar.settings').open_form(arg)
end


--- `:Wc3ProjectInfo`: project settings and Test Map state.
function M.project_info(arg)
  project.pick_manifest(arg, "The settings of which project?", function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    project.settings_of(root, project.settings_text(manifest_path), function(settings, err)
      if err then return util.error('WC3: ' .. err) end
      local test = settings.test or {}
      local lines = {
        'Project: ' .. root,
        '',
        'Test Map:',
        '  game:    ' .. tostring(test.game or '(none — choose one with :Wc3ChooseGame)'),
        '  version: ' .. tostring(test.version or '?'),
        '  reforged:' .. tostring(test.reforged),
        '  runner:  ' .. tostring(test.runner or ''),
        '  launch:  ' .. tostring(test.launch or ''),
        '  wc3-run: ' .. tostring(test.wc3Run or '(not found)')
          .. (test.wc3RunKnows and '' or ' (does not know this Game.dll)'),
      }
      if test.error then lines[#lines + 1] = '  error:   ' .. test.error end
      lines[#lines + 1] = ''
      lines[#lines + 1] = 'UjAPI / AngelScript:'
      local uj = require('neowar.ujapi').inspect(manifest_path)
      for _, l in ipairs(require('neowar.ujapi').summary_lines(uj)) do
        lines[#lines + 1] = '  ' .. l
      end
      lines[#lines + 1] = ''
      lines[#lines + 1] = 'Sections (wc3 settings):'
      for _, s in ipairs(settings.sections or {}) do
        lines[#lines + 1] = '  [' .. (s.name or '?') .. ']'
      end
      util.float(lines, { title = 'WC3: Project', filetype = 'text' })
    end)
  end)
end

local allsettings = {} -- manifest path -> view buffer name

function M.all_settings(arg)
  project.pick_manifest(arg, 'All the settings of which project?', function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    local uri = require('neowar.lsp').ALLSETTINGS_SCHEME .. manifest_path
    local function regenerate()
      project.settings_of(root, project.settings_text(manifest_path), function(settings, err)
        local buf = vim.fn.bufnr(uri)
        if buf == -1 then return end
        if err or not settings or not settings.full then
          util.scratch(uri, '// ' .. (err or 'wc3 settings failed') .. '\n', 'bni', true)
          return
        end
        local full = settings.full
        local b = util.scratch(uri, full.text or '', 'bni', true)
        require('neowar.lsp').set_allsettings_hints(uri, full.hints or {})
        -- Ensure the LSP shim tracks it (inlay hints/completion of bni).
        require('neowar.lsp').start_client(b)
        vim.bo[b].modified = false
      end)
    end
    local buf = util.scratch(uri, '// loading…\n', 'bni', true)
    allsettings[manifest_path] = uri
    vim.cmd('split')
    vim.api.nvim_win_set_buf(0, buf)
    regenerate()
    -- Follows the manifest's text as typed (debounced).
    local ev = manifest_path
    M._allsettings_follow = M._allsettings_follow or {}
    if not M._allsettings_follow[ev] then
      M._allsettings_follow[ev] = true
      local refresh = util.debounce(300, regenerate)
      vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
        callback = function(a)
          local n = vim.api.nvim_buf_get_name(a.buf)
          local _, p = util.id_and_path(n)
          if p == manifest_path and allsettings[manifest_path] then refresh() end
        end,
      })
    end
  end)
end

function M.choose_game(arg)
  project.pick_manifest(arg, "The settings of which project?", function(manifest_path)
    if manifest_path then project.choose_game(manifest_path, function() end) end
  end)
end

--- `:Wc3ProjectSettings [project]`: edit the project's settings with a
--- picker menu (validated by `wc3 tool project_write`).
function M.project_settings(arg)
  return require('neowar.settings').open(arg)
end

-- ------------------------------------------------------------ code views

local function tracked_scratch_refresh(source_uri, view_uri, query_kind, ft, readonly)
  -- Re-query on source changes (debounced), following the cursor's
  -- trigger for the shown views.
  local key = source_uri .. '|' .. view_uri
  if M._views and M._views[key] then return end
  M._views = M._views or {}
  M._views[key] = true
  local refresh = util.debounce(300, function()
    local sbuf = vim.fn.bufnr(source_uri)
    local vbuf = vim.fn.bufnr(view_uri)
    if sbuf == -1 or vbuf == -1 then return end
    local id = select(1, util.id_and_path(source_uri))
    local wins = vim.fn.win_findbuf(sbuf)
    local pos = (wins[1] and vim.api.nvim_win_is_valid(wins[1]))
      and vim.api.nvim_win_get_cursor(wins[1]) or { 1, 0 }
    server.query(query_kind, id, pos[1] - 1, pos[2], '', nil, function(answer)
      if answer and answer.text then
        local text = answer.text
        local cur = vim.api.nvim_buf_get_lines(vbuf, 0, -1, false)
        local new = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
        -- Compare ignoring a trailing empty line difference.
        if table.concat(cur, '\n') ~= table.concat(new, '\n') then
          vim.bo[vbuf].modifiable = true
          vim.api.nvim_buf_set_lines(vbuf, 0, -1, false, new)
          vim.bo[vbuf].modifiable = not readonly
          vim.bo[vbuf].modified = false
        end
      end
    end)
  end)
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'CursorMoved' }, {
    callback = function(a)
      if vim.api.nvim_buf_get_name(a.buf) == source_uri then refresh() end
    end,
  })
end

function M.expand_macros()
  local path = current_path()
  if not path then return util.notify('WC3: open a JASS file first.') end
  local src_name = vim.api.nvim_buf_get_name(0)
  local src_id = current_id()
  local uri = 'wc3expanded://' .. path:gsub('%.j$', '') .. '.expanded.j'
  local buf = util.scratch(uri, '// expanding…\n', 'jass', true)
  vim.cmd('vsplit')
  vim.api.nvim_win_set_buf(0, buf)
  -- The expansion is the analysis's: a query sent just after opening
  -- the file can race it and come back empty.
  server.loaded(function()
    server.query(Q.CONTENT, src_id, 0, 0, 'expanded', nil, function(answer)
      if answer and answer.text then
        util.scratch(uri, answer.text, 'jass', true)
        require('neowar.lsp').start_client(buf)
      end
    end)
  end)
  tracked_scratch_refresh(src_name, uri, Q.CONTENT, 'jass', true)
end

local SHOWN = {
  jass = { scheme = 'wc3jass', ext = 'j', query = Q.TRIGGER_JASS, ft = 'jass', label = 'JASS' },
  lua = { scheme = 'wc3lua', ext = 'lua', query = Q.TRIGGER_LUA, ft = 'lua', label = 'Lua' },
  angelscript = { scheme = 'wc3as', ext = 'as', query = Q.TRIGGER_ANGELSCRIPT, ft = 'angelscript', label = 'AngelScript' },
}

local function show_code(kind)
  local shown = SHOWN[kind]
  local path = current_path()
  if not path then return util.notify('WC3: open a trigger file first.') end
  local src_name = vim.api.nvim_buf_get_name(0)
  local src_id = current_id()
  local pos = vim.api.nvim_win_get_cursor(0)
  local base = util.basename(path):gsub('%..*$', '')
  local uri = shown.scheme .. '://' .. util.dirname(path) .. '/' .. base .. '.' .. shown.ext
  local buf = util.scratch(uri, '// ' .. shown.label .. '…\n', shown.ft, true)
  vim.cmd('vsplit')
  vim.api.nvim_win_set_buf(0, buf)
  require('neowar.lsp').start_client(buf)
  local qtext = ''
  if util.ext_of(path) == 'wtg' then
    local picked = require('neowar.triggers').picked_for(src_id)
    qtext = tostring(math.max((picked or 1) - 1, 0))
  end
  server.query(shown.query, src_id, math.max(pos[1] - 1, 0), pos[2], qtext, nil, function(answer)
    if answer and answer.text then
      util.scratch(uri, answer.text, shown.ft, true)
    end
  end)
  tracked_scratch_refresh(src_name, uri, shown.query, shown.ft, true)
end

function M.show_jass() show_code('jass') end
function M.show_lua() show_code('lua') end
function M.show_angelscript() show_code('angelscript') end

-- ------------------------------------------------------------ txt2 preview

function M.txt2_preview()
  local path = current_path()
  if vim.bo.filetype ~= 'txt2' and not (path and util.ext_of(path) == 'txt2') then
    return util.notify('WC3: open a .txt2 file first.', vim.log.levels.WARN)
  end
  local id = current_id()
  server.query(Q.TXT2_HTML, id, 0, 0, '', nil, function(answer)
    if not answer or not answer.text or answer.text == '' then
      return util.error('WC3: the language server did not answer.')
    end
    local tmp = vim.fn.tempname() .. '.html'
    local ok, err = util.write_file(tmp, answer.text)
    if not ok then return util.error('WC3: ' .. tostring(err)) end
    if vim.ui.open then
      vim.ui.open('file://' .. tmp)
    else
      vim.system({ 'xdg-open', tmp }, {}, function() end)
    end
    util.info('WC3: txt2 preview written to ' .. tmp)
  end)
end

-- ------------------------------------------------------------ ai condition

--- Rich-text segments (strings, or tables carrying more in `s`) to
--- `:Wc3AiCondition [expr]`: the server's parse of an AI condition
--- (name/kind/enabled/known, its phrase, validation errors). With
--- no argument, the `test=` of the `[condition]` at the cursor in a
--- .wai buffer. The AI logic lives in `neowar.ai` (with the editor).
function M.ai_condition(expr_arg)
  require('neowar.ai').condition_command(expr_arg)
end

-- ------------------------------------------------------------ merge

-- A deprotected map script's main/config beside the build's, and back
-- (`wc3.mergeMade`/`Apply`/`Discard` upstream): CONTENT 'merge' gives
-- {left, right} (left: the file's main/config with what they call put
-- in; right: the build's, with the file's own of World Editor's put
-- in), 'merge apply\n<left>' the file with the merge put back.
local merge_texts = {} -- source uri -> {left=, right=, src=path}

local function merge_names(src_path)
  local uri = vim.uri_from_fname(src_path)
  local base = util.basename(src_path)
  return 'wc3merge://' .. base .. '?' .. uri, 'wc3made://' .. base .. '?' .. uri, uri
end

local function merge_trim(l)
  return (l:gsub('^%s+', ''):gsub('%s+$', ''))
end

local function merge_plain(t)
  if t == '' or t:sub(1, 2) == '//' then return true end
  local word = t:match('^(%a+)')
  return word == 'function' or word == 'endfunction'
end

--- Mark lines present on both sides (each once, function/comment/
--- blank lines aside): the ones Apply takes out of the left.
local function merge_mark_pair(uri)
  local st = merge_texts[uri]
  if not st then return end
  local lname, rname = merge_names(st.src)
  local lbuf, rbuf = vim.fn.bufnr(lname), vim.fn.bufnr(rname)
  if lbuf == -1 or rbuf == -1 then return end
  local ns = vim.api.nvim_create_namespace('neowar-merge')
  local function mark(buf, mine, other)
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    local counts = {}
    for _, l in ipairs(other) do
      local t = merge_trim(l)
      if not merge_plain(t) then counts[t] = (counts[t] or 0) + 1 end
    end
    for i, l in ipairs(mine) do
      local t = merge_trim(l)
      if not merge_plain(t) and counts[t] and counts[t] > 0 then
        counts[t] = counts[t] - 1
        pcall(vim.api.nvim_buf_set_extmark, buf, ns, i - 1, 0,
          { end_row = i, end_col = 0, hl_group = 'DiffDelete', hl_eol = true })
      end
    end
  end
  local left_lines = vim.api.nvim_buf_get_lines(lbuf, 0, -1, false)
  local right_lines = vim.api.nvim_buf_get_lines(rbuf, 0, -1, false)
  mark(lbuf, left_lines, right_lines)
  mark(rbuf, right_lines, left_lines)
end

local function merge_open(src_path, left, right)
  local lname, rname, uri = merge_names(src_path)
  merge_texts[uri] = { left = left, right = right, src = src_path }
  local lbuf = util.scratch(lname, left, 'jass', false)
  vim.b[lbuf].neowar_merge_src = uri
  local rbuf = util.scratch(rname, right, 'jass', true)
  vim.b[rbuf].neowar_merge_src = uri
  vim.cmd('split')
  vim.api.nvim_win_set_buf(0, rbuf)
  vim.cmd('vsplit')
  vim.api.nvim_win_set_buf(0, lbuf)
  merge_mark_pair(uri)
  local remark = util.debounce(150, function() merge_mark_pair(uri) end)
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    buffer = lbuf,
    callback = remark,
  })
end

local function merge_close(uri)
  local st = merge_texts[uri]
  if not st then return end
  local lname, rname = merge_names(st.src)
  for _, name in ipairs({ lname, rname }) do
    local b = vim.fn.bufnr(name)
    if b ~= -1 then pcall(vim.api.nvim_buf_delete, b, { force = true }) end
  end
  merge_texts[uri] = nil
end

--- The merge uri of the current buffer (a merge side, or its source
--- file while a merge of it is open), or nil.
local function merge_src_of_current()
  local buf = vim.api.nvim_get_current_buf()
  local uri = vim.b[buf].neowar_merge_src
  if uri and merge_texts[uri] then return uri end
  local _, path = util.id_and_path(vim.api.nvim_buf_get_name(buf))
  if path ~= '' then
    local u = vim.uri_from_fname(path)
    if merge_texts[u] then return u end
  end
  return nil
end

local function merge_has_main_config(path)
  local text
  local buf = vim.fn.bufnr(path)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  else
    text = util.read_file(path) or ''
  end
  for line in (text .. '\n'):gmatch('([^\n]*)\n') do
    if line:match('^%s*function%s+main[%s%(]') or line:match('^%s*function%s+config[%s%(]') then
      return true
    end
  end
  return false
end

--- A root's war3map.j moved into the project's code (asked first):
--- into the first folder of `[code] sources=`, else `src` (added to
--- sources= in wc3.bni). `cb(new_path|nil)`.
local function merge_move(manifest_path, src_path, cb)
  local root = util.dirname(manifest_path)
  local text = manifest_text(manifest_path)
  local raws = manifest.get(text, 'code', 'sources')
  local folder = nil
  for _, raw in ipairs(raws) do
    local f = manifest.unvalue(raw)
    if f ~= '' and not f:find('[*?]') and not f:find('%[') then
      local st = vim.uv.fs_stat(util.join(root, f))
      if (st and st.type == 'directory') or (not st and util.ext_of(f) == '') then
        folder = f
        break
      end
    end
  end
  local dir = folder or 'src'
  local to = util.join(root, dir, util.basename(src_path))
  local rel = project.relative(root, to)
  if vim.uv.fs_stat(to) then
    util.error('WC3: Merge: ' .. rel .. ' is there already: move '
      .. util.basename(src_path) .. " into the project's code yourself")
    return cb(nil)
  end
  local what = folder and ('Move it to ' .. rel .. '?')
    or ('Move it to ' .. rel .. ' and add sources=' .. dir .. ' under [code] in wc3.bni?')
  pick.select({ 'Move and Merge', 'Cancel' }, {
    prompt = util.basename(src_path)
      .. " is the map's own script: a build keeps it as it is, so there's nothing to merge it with. "
      .. what,
  }, function(picked)
    if picked ~= 'Move and Merge' then return cb(nil) end
    vim.fn.mkdir(util.dirname(to), 'p')
    if not os.rename(src_path, to) then
      util.error('WC3: Merge: ' .. util.basename(src_path) .. ' was not moved')
      return cb(nil)
    end
    if not folder then
      local new_raws = vim.deepcopy(raws)
      new_raws[#new_raws + 1] = manifest.value(dir)
      local new_text = manifest.set(text, 'code', 'sources', new_raws)
      local bbuf = util.buf_for_file(manifest_path)
      if bbuf ~= -1 and vim.api.nvim_buf_is_loaded(bbuf) then
        vim.api.nvim_buf_set_lines(bbuf, 0, -1, false,
          vim.split(new_text, '\n', { plain = true }))
        pcall(vim.api.nvim_buf_call, bbuf, function() vim.cmd.write() end)
      else
        util.write_file(manifest_path, new_text)
      end
    end
    local oldbuf = util.buf_for_file(src_path)
    if oldbuf ~= -1 then pcall(vim.api.nvim_buf_delete, oldbuf, { force = true }) end
    vim.cmd.edit(vim.fn.fnameescape(to))
    cb(to)
  end)
end

--- `:Wc3MergeMade [file]`: the file's main/config beside the build's
--- (left editable, right the made script), for a deprotected script.
function M.merge_made(arg_path)
  local src_path = arg_path
  if not src_path or src_path == '' then
    local uri = merge_src_of_current()
    src_path = uri and merge_texts[uri].src or current_path()
  end
  if not src_path or not util.has_ext(src_path, 'j') then
    return util.notify('WC3: open a JASS file with main/config first.', vim.log.levels.WARN)
  end
  if util.buf_for_file(src_path) == -1 then
    vim.cmd.edit(vim.fn.fnameescape(src_path))
  end
  if not merge_has_main_config(src_path) then
    return util.notify('WC3: this file has no main/config to merge.', vim.log.levels.WARN)
  end
  local function ask(attempts_left)
    server.loaded(function()
      server.query(Q.CONTENT, src_path, 0, 0, 'merge', 300000, function(answer)
        if not answer or not answer.text or answer.text == '' then
          return util.error('WC3: the language server did not answer.')
        end
        local ok, v = pcall(vim.json.decode, answer.text)
        if not ok or type(v) ~= 'table' then
          return util.error('WC3: the language server did not answer.')
        end
        if type(v.move) == 'string' and v.move ~= '' then
          if attempts_left <= 0 then
            return util.error('WC3: Merge: the server still sees it as the map\'s own script')
          end
          return merge_move(v.move, src_path, function(moved)
            if not moved then return end
            src_path = moved
            vim.defer_fn(function() ask(attempts_left - 1) end, 250)
          end)
        end
        if type(v.error) == 'string' and v.error ~= '' then
          return util.error('WC3: Merge: ' .. v.error)
        end
        if type(v.left) ~= 'string' or type(v.right) ~= 'string' then
          return util.error('WC3: the language server did not answer.')
        end
        merge_open(src_path, v.left, v.right)
      end)
    end)
  end
  ask(40)
end

--- `:Wc3MergeApply`: put the merge's left text back into its file
--- (left unsaved, as the extension's edit is), and close the merge.
function M.merge_apply()
  local uri = merge_src_of_current()
  if not uri then
    return util.notify('WC3: no merge is open here (:Wc3MergeMade first).', vim.log.levels.WARN)
  end
  local st = merge_texts[uri]
  local lname = (merge_names(st.src))
  local lbuf = vim.fn.bufnr(lname)
  local left_text = lbuf ~= -1
    and (table.concat(vim.api.nvim_buf_get_lines(lbuf, 0, -1, false), '\n') .. '\n')
    or st.left
  server.loaded(function()
    server.query(Q.CONTENT, st.src, 0, 0, 'merge apply\n' .. left_text, 300000, function(answer)
      if not answer or not answer.text then
        return util.error('WC3: the language server did not answer.')
      end
      local ok, v = pcall(vim.json.decode, answer.text)
      if not ok or type(v) ~= 'table' then
        return util.error('WC3: the language server did not answer.')
      end
      if type(v.error) == 'string' and v.error ~= '' then
        return util.error('WC3: Merge: ' .. v.error)
      end
      if type(v.text) ~= 'string' then
        return util.error('WC3: the language server did not answer.')
      end
      local sbuf = vim.fn.bufnr(st.src)
      if sbuf == -1 then
        vim.cmd.edit(vim.fn.fnameescape(st.src))
        sbuf = vim.fn.bufnr(st.src)
      end
      local lines = vim.split(v.text:gsub('\r\n', '\n'), '\n', { plain = true })
      if lines[#lines] == '' then lines[#lines] = nil end
      vim.api.nvim_buf_set_lines(sbuf, 0, -1, false, lines)
      vim.bo[sbuf].modified = true
      merge_close(uri)
      local win = vim.fn.bufwinid(sbuf)
      if win ~= -1 then vim.api.nvim_set_current_win(win) end
      util.info('WC3: merge applied to ' .. util.basename(st.src))
    end)
  end)
end

--- `:Wc3MergeDiscard`: close the merge without applying.
function M.merge_discard()
  local uri = merge_src_of_current()
  if not uri then
    return util.notify('WC3: no merge is open here.', vim.log.levels.WARN)
  end
  local base = util.basename(merge_texts[uri].src)
  merge_close(uri)
  util.info('WC3: merge discarded for ' .. base)
end

-- ------------------------------------------------------------ fix

--- Apply protocol locations ({id, range, name=newText}) as edits:
--- open buffers through the LSP workspace-edit machinery, files not
--- open by rewriting their text (as the extension's `wc3.fix` command).
local function apply_locations(locations, saved_after)
  local by_id = {}
  for _, l in ipairs(locations) do
    by_id[l.id] = by_id[l.id] or {}
    by_id[l.id][#by_id[l.id] + 1] = l
  end
  local dirty_before = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[b].modified then dirty_before[vim.api.nvim_buf_get_name(b)] = true end
  end
  local kept = 0
  for id, list in pairs(by_id) do
    local uri = util.uri_of(id)
    local buf = vim.fn.bufnr(uri)
    if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
      local edits = {}
      for _, l in ipairs(list) do
        edits[#edits + 1] = {
          range = {
            start = { line = l.range[1], character = l.range[2] },
            ['end'] = { line = l.range[3], character = l.range[4] },
          },
          newText = l.name,
        }
      end
      -- Descending by position keeps earlier offsets valid.
      table.sort(edits, function(a, b)
        if a.range.start.line ~= b.range.start.line then
          return a.range.start.line > b.range.start.line
        end
        return a.range.start.character > b.range.start.character
      end)
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      for _, e in ipairs(edits) do
        local s, en = e.range.start, e.range['end']
        if s.line == en.line then
          local line = lines[s.line + 1] or ''
          -- Protocol characters are UTF-16 units (as LSP here).
          local bs = vim.str_byteindex(line, 'utf-16', s.character, false)
          local be = vim.str_byteindex(line, 'utf-16', en.character, false)
          lines[s.line + 1] = line:sub(1, bs) .. e.newText .. line:sub(be + 1)
        else
          local first = (lines[s.line + 1] or ''):sub(1, vim.str_byteindex(lines[s.line + 1] or '', 'utf-16', s.character, false))
          local last = (lines[en.line + 1] or ''):sub(vim.str_byteindex(lines[en.line + 1] or '', 'utf-16', en.character, false) + 1)
          local replacement = vim.split(e.newText, '\n', { plain = true })
          replacement[1] = first .. replacement[1]
          replacement[#replacement] = replacement[#replacement] .. last
          local new_lines = {}
          for i = 1, s.line do new_lines[#new_lines + 1] = lines[i] end
          for _, l in ipairs(replacement) do new_lines[#new_lines + 1] = l end
          for i = en.line + 2, #lines do new_lines[#new_lines + 1] = lines[i] end
          lines = new_lines
        end
      end
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      if saved_after then
        if dirty_before[vim.api.nvim_buf_get_name(buf)] then
          kept = kept + 1
        else
          pcall(vim.api.nvim_buf_call, buf, function() vim.cmd.write() end)
        end
      end
    else
      local _, path = util.id_and_path(uri)
      if path ~= '' and (util.has_ext(path, 'j') or path:match('%.[^%.]+$')) then
        local text = util.read_file(path) or ''
        local text_lines = vim.split(text, '\n', { plain = true })
        -- Apply on disk text by line/UTF-16 offsets, last first.
        local sorted = vim.deepcopy(list)
        table.sort(sorted, function(a, b)
          if a.range[1] ~= b.range[1] then return a.range[1] > b.range[1] end
          return a.range[2] > b.range[2]
        end)
        for _, l in ipairs(sorted) do
          if l.range[1] == l.range[3] then
            local line = text_lines[l.range[1] + 1] or ''
            local bs = vim.str_byteindex(line, 'utf-16', l.range[2], false)
            local be = vim.str_byteindex(line, 'utf-16', l.range[4], false)
            text_lines[l.range[1] + 1] = line:sub(1, bs) .. l.name .. line:sub(be + 1)
          else
            local first = (text_lines[l.range[1] + 1] or ''):sub(1, vim.str_byteindex(text_lines[l.range[1] + 1] or '', 'utf-16', l.range[2], false))
            local last = (text_lines[l.range[3] + 1] or ''):sub(vim.str_byteindex(text_lines[l.range[3] + 1] or '', 'utf-16', l.range[4], false) + 1)
            local repl = vim.split(l.name, '\n', { plain = true })
            repl[1] = first .. repl[1]
            repl[#repl] = repl[#repl] .. last
            local nl = {}
            for i = 1, l.range[1] do nl[#nl + 1] = text_lines[i] end
            for _, x in ipairs(repl) do nl[#nl + 1] = x end
            for i = l.range[3] + 2, #text_lines do nl[#nl + 1] = text_lines[i] end
            text_lines = nl
          end
        end
        vim.fn.mkdir(util.dirname(path), 'p')
        util.write_file(path, table.concat(text_lines, '\n'))
      end
    end
  end
  return kept
end

function M.fix(uri_arg)
  local path, name
  if uri_arg then
    _, path = util.id_and_path(uri_arg)
    name = uri_arg
  else
    path, name = current_path()
    name = vim.api.nvim_buf_get_name(0)
  end
  if path and not util.has_ext(path, 'j') then
    local ft = vim.bo.filetype
    if ft == 'angelscript' or ft == 'zinc' or ft == 'lua'
      or util.ext_of(path) == 'as' then
      return require('neowar.quickfix').open({ buf = vim.api.nvim_get_current_buf() })
    end
  end
  if not path or not util.has_ext(path, 'j') then
    return util.notify('WC3: open a JASS file first.', vim.log.levels.WARN)
  end
  _ = name
  local id = select(1, util.id_and_path(vim.api.nvim_buf_get_name(0)))
  if uri_arg then id = select(1, util.id_and_path(uri_arg)) end
  util.info('WC3 Fix: fixing…')
  server.query(Q.FIX, id, 0, 0, '', 300000, function(answer)
    if not answer then return util.error('WC3: the language server did not answer.') end
    if #answer.locations == 0 then return util.info('WC3 Fix: nothing to fix.') end
    local kept = apply_locations(answer.locations, true)
    local said = {}
    local ok, decoded = pcall(vim.json.decode, answer.text or '{}')
    if ok and type(decoded) == 'table' and type(decoded.counts) == 'table' then
      said = decoded.counts
    end
    local parts, places = {}, 0
    for kind, count in pairs(said) do
      parts[#parts + 1] = kind .. ' ' .. count
      places = places + count
    end
    local files = {}
    for _, l in ipairs(answer.locations) do files[l.id] = true end
    local nfiles = 0
    for _ in pairs(files) do nfiles = nfiles + 1 end
    util.info(('WC3 Fix: %d place%s%s (%s), %s.'):format(
      places > 0 and places or #answer.locations,
      places == 1 and '' or 's',
      nfiles > 1 and (' in ' .. nfiles .. ' files') or '',
      table.concat(parts, ', '),
      kept > 0 and ('saved but ' .. kept .. ' with unsaved changes of their own') or 'saved'))
  end)
end

-- ------------------------------------------------------------ split

function M.split()
  local path = current_path()
  if not path or not util.has_ext(path, 'j') then
    return util.notify('WC3: split which .j file?', vim.log.levels.WARN)
  end
  local buf = vim.api.nvim_get_current_buf()
  if vim.bo[buf].modified then
    pcall(vim.api.nvim_buf_call, buf, function() vim.cmd.write() end)
  end
  local to = path:gsub('%.j$', '')
  project.run_wc3({ 'split', path, '--to', to, '--dry' }, { cwd = util.dirname(path) }, function(plan)
    if plan.code ~= 0 then
      return util.error('WC3: ' .. ((plan.err or ''):gsub('%s+$', '') or 'the split failed'))
    end
    local ok, decoded = pcall(vim.json.decode, plan.out or '')
    if not ok then return util.error('WC3: the split failed') end
    local files = decoded.files or {}
    local counts, functions = {}, 0
    for _, f in ipairs(files) do
      functions = functions + (f.functions or 0)
      local kind = f.path and f.path:match('^([^/]+)/') or (f.path or '?')
      counts[kind] = (counts[kind] or 0) + 1
    end
    local parts = {}
    for kind, n in pairs(counts) do
      parts[#parts + 1] = kind:sub(-2) == '.j' and kind or (kind .. ': ' .. n)
    end
    pick.select({ 'Split', 'Cancel' }, {
      prompt = ('Split %s into %d files in %s/? (%s; %d functions; same-named files there are replaced; the file is removed)')
        :format(util.basename(path), #files, util.basename(to), table.concat(parts, ', '), functions),
    }, function(choice)
      if choice ~= 'Split' then return end
      project.run_wc3({ 'split', path, '--to', to, '--remove' }, { cwd = util.dirname(path) }, function(done)
        if done.code ~= 0 then
          return util.error('WC3: ' .. ((done.err or ''):gsub('%s+$', '') or 'the split failed'))
        end
        local b = util.buf_for_file(path)
        if b ~= -1 then pcall(vim.api.nvim_buf_delete, b, { force = true }) end
        util.info(('WC3: %s split into %d files in %s/'):format(util.basename(path), #files, to))
      end)
    end)
  end)
end

-- ------------------------------------------------------------ conversions

local IMAGE_EXTS = { blp = true, dds = true, tga = true, png = true, jpg = true, jpeg = true }

local function sync_convert(name, to, quality, mips, data)
  local args = server.wait_for(function(cb)
    server.convert(name, to, quality, mips, data, cb)
  end)
  if not args then return nil, 'the language server did not answer' end
  return args[2], args[1]
end

local function convert_one(file, to, quality, mips)
  local bytes, err = util.read_file(file)
  if not bytes then return nil, err end
  local out, cerr = sync_convert(file, to, quality, mips, bytes)
  if not out then return nil, cerr end
  local dest = file:gsub('%.[^%./]+$', '') .. '.' .. to
  local ok, werr = util.write_file(dest, out)
  if not ok then return nil, werr end
  return dest
end

function M.image_convert(args)
  local to = args.format and args.format ~= '' and args.format or nil
  local files = args.files and #args.files > 0 and args.files or nil
  if not to then
    return pick.select({ 'blp', 'png', 'jpg', 'tga' }, { prompt = 'Convert images to:' }, function(picked)
      if picked then M.image_convert({ format = picked, files = files }) end
    end)
  end
  local targets = {}
  if files then
    for _, f in ipairs(files) do
      local st = vim.uv.fs_stat(vim.fn.expand(f))
      if st and st.type == 'directory' then
        -- One level of a folder (the extension recurses; keep it simple
        -- but walk fully: map scripts name pictures anywhere).
        local function walk(dir)
          local handle = vim.uv.fs_scandir(dir)
          if not handle then return end
          while true do
            local name, typ = vim.uv.fs_scandir_next(handle)
            if not name then break end
            local full = util.join(dir, name)
            if typ == 'directory' then walk(full)
            elseif IMAGE_EXTS[util.ext_of(full)] then targets[#targets + 1] = full end
          end
        end
        walk(vim.fn.expand(f))
      elseif IMAGE_EXTS[util.ext_of(f)] then
        targets[#targets + 1] = vim.fn.expand(f)
      end
    end
  else
    local path = current_path()
    if path and IMAGE_EXTS[util.ext_of(path)] then targets = { path } end
  end
  if #targets == 0 then
    return util.notify('WC3: no image to convert (open one, or name files/a folder).', vim.log.levels.WARN)
  end
  local quality = args.quality or 90
  local done, failed = 0, {}
  for _, f in ipairs(targets) do
    local dest, err = convert_one(f, to, quality, 0)
    if dest then done = done + 1 else failed[#failed + 1] = util.basename(f) .. ': ' .. tostring(err) end
  end
  if #failed > 0 then
    util.error(('WC3: converted %d, failed: %s'):format(done, table.concat(failed, '; ')))
  else
    util.info(('WC3: converted %d image%s to %s'):format(done, done == 1 and '' or 's', to))
  end
end

function M.image_info()
  local path = current_path()
  if not path then return util.notify('WC3: open an image first.') end
  local bytes = util.read_file(path)
  if not bytes then return util.error('WC3: cannot read ' .. path) end
  local args = server.wait_for(function(cb) server.texture(path, bytes, cb) end)
  if not args then return util.error('WC3: the language server did not answer') end
  if args[1] then return util.error('WC3: ' .. args[1]) end
  local t = args[2]
  local lines = {
    util.basename(path),
    ('  %s %s, %d×%d, alpha %d bits'):format(
      t.version ~= '' and t.version or '?', t.encoding ~= '' and t.encoding or '?',
      t.width, t.height, t.alpha_bits),
  }
  for i, m in ipairs(t.mips or {}) do
    lines[#lines + 1] = ('  mip %d: %d×%d%s'):format(i - 1, m.width, m.height,
      m.error ~= '' and (' — ' .. m.error .. ' (damaged)') or '')
  end
  if t.cells and #t.cells > 0 then
    lines[#lines + 1] = '  pathing cells: ' .. #t.cells .. ' bytes'
  end
  util.float(lines, { title = 'WC3: Image', enter = true })
end

function M.preview_image()
  local path = current_path()
  if not path or not IMAGE_EXTS[util.ext_of(path)] then
    return util.notify('WC3: open an image (BLP/DDS/TGA/PNG/JPEG) first.')
  end
  local tmp = vim.fn.tempname() .. '.png'
  local bytes = util.read_file(path)
  if not bytes then return util.error('WC3: cannot read ' .. path) end
  local out, err = sync_convert(path, 'png', 90, 0, bytes)
  if not out then return util.error('WC3: ' .. tostring(err)) end
  util.write_file(tmp, out)
  local cmd = cfg().image_command
  if cmd and #cmd > 0 then
    local argv = vim.deepcopy(cmd)
    argv[#argv + 1] = tmp
    vim.system(argv, {}, function() end)
  elseif vim.ui.open then
    vim.ui.open('file://' .. tmp)
  else
    util.info('WC3: preview written to ' .. tmp)
  end
end

-- ------------------------------------------------------------ image grid cut

-- A sheet cut into cells (`wc3.image.gridCut` upstream): the server
-- decodes the sheet (TEXTURE, mip RGBA), cells are sliced here and
-- written to `<stem>_cells/` beside it through CONVERT (each cell
-- sent as a synthesized uncompressed TGA, as upstream's writeCells).
-- Empty cells (all the corner's colour, or clear) are skipped unless
-- asked; the grid is guessed from the background runs, the last one
-- typed, or one typed now.

local function grid_alike(rgba, i, bg)
  if bg[4] == 0 then return rgba:byte(i + 3) < 16 end
  local d = 0
  for k = 0, 3 do d = d + math.abs(rgba:byte(i + k) - bg[k + 1]) end
  return d <= 24
end

local function grid_guess(p)
  local bg = { p.rgba:byte(1, 4) }
  local function line_empty(cols, n)
    local across = cols and p.height or p.width
    for k = 0, across - 1 do
      local x, y = cols and n or k, cols and k or n
      if not grid_alike(p.rgba, (y * p.width + x) * 4 + 1, bg) then return false end
    end
    return true
  end
  local function axis(cols)
    local size = cols and p.width or p.height
    local runs = {}
    for n = 0, size - 1 do
      if not line_empty(cols, n) then
        local last = runs[#runs]
        if last and last.finish == n then last.finish = n + 1
        else runs[#runs + 1] = { start = n, finish = n + 1 } end
      end
    end
    if #runs < 2 then return 0, size end
    local counts, best_len, best_count = {}, nil, -1
    for _, r in ipairs(runs) do
      local len = r.finish - r.start
      counts[len] = (counts[len] or 0) + 1
    end
    for len, c in pairs(counts) do
      if c > best_count or (c == best_count and len > best_len) then
        best_len, best_count = len, c
      end
    end
    local cell = math.max(1, math.floor((runs[#runs].start - runs[1].start) / (#runs - 1)))
    local length = math.min(cell, best_len)
    local offset = math.max(0, runs[1].start - math.floor((cell - length) / 2))
    if #runs * cell > size then cell = math.max(1, math.floor(size / #runs)) end
    if offset + #runs * cell > size then offset = size - #runs * cell end
    return math.min(offset, size - 1), math.max(1, math.min(cell, size))
  end
  local ox, cw = axis(true)
  local oy, ch = axis(false)
  return { ox = ox, cw = cw, oy = oy, ch = ch }
end

local function grid_cells(p, g)
  local bg = { p.rgba:byte(1, 4) }
  local out = {}
  local row = 0
  for y = g.oy, p.height - g.ch, g.ch do
    local col = 0
    for x = g.ox, p.width - g.cw, g.cw do
      local empty = true
      for yy = y, y + g.ch - 1 do
        if not empty then break end
        local base = (yy * p.width + x) * 4 + 1
        for xx = 0, g.cw - 1 do
          if not grid_alike(p.rgba, base + xx * 4, bg) then
            empty = false
            break
          end
        end
      end
      out[#out + 1] = { row = row, col = col, x = x, y = y, empty = empty }
      col = col + 1
    end
    row = row + 1
  end
  return out
end

local function grid_cell_pixels(p, x, y, w, h)
  local parts = {}
  for yy = 0, h - 1 do
    local s = ((y + yy) * p.width + x) * 4 + 1
    parts[#parts + 1] = p.rgba:sub(s, s + w * 4 - 1)
  end
  return table.concat(parts)
end

local function grid_cell_name(stem, row, col, rows, cols)
  local function pad(n, total)
    local s = tostring(n)
    return string.rep('0', math.max(0, #tostring(total) - #s)) .. s
  end
  return stem .. '_' .. pad(row + 1, rows) .. '_' .. pad(col + 1, cols)
end

--- An uncompressed TGA (type 2, top-down) from RGBA bytes.
local function grid_tga(rgba, w, h)
  local parts = { string.char(0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    w % 256, math.floor(w / 256) % 256, h % 256, math.floor(h / 256) % 256, 32, 40) }
  for i = 1, #rgba, 4 do
    parts[#parts + 1] = string.char(
      rgba:byte(i + 2), rgba:byte(i + 1), rgba:byte(i), rgba:byte(i + 3))
  end
  return table.concat(parts)
end

local function gridcut_state_path()
  return vim.fn.stdpath('state') .. '/neowar/gridcut.json'
end

local function grid_load_last()
  local text = util.read_file(gridcut_state_path())
  if not text then return nil end
  local ok, decoded = pcall(vim.json.decode, text)
  if not ok or type(decoded) ~= 'table' then return nil end
  local g = { ox = decoded.ox, cw = decoded.cw, oy = decoded.oy, ch = decoded.ch }
  if type(g.ox) ~= 'number' or type(g.cw) ~= 'number'
    or type(g.oy) ~= 'number' or type(g.ch) ~= 'number'
    or g.cw < 1 or g.ch < 1 or g.ox < 0 or g.oy < 0 then
    return nil
  end
  return g
end

local function grid_save_last(g)
  vim.fn.mkdir(util.dirname(gridcut_state_path()), 'p')
  util.write_file(gridcut_state_path(), vim.json.encode(
    { ox = g.ox, cw = g.cw, oy = g.oy, ch = g.ch }))
end

local function grid_collect(inputs)
  local targets = {}
  local function add(f)
    if IMAGE_EXTS[util.ext_of(f)] and not f:find('_cells/') and not f:find('_cells\\') then
      targets[#targets + 1] = f
    end
  end
  local function walk(dir)
    local handle = vim.uv.fs_scandir(dir)
    if not handle then return end
    while true do
      local name, typ = vim.uv.fs_scandir_next(handle)
      if not name then break end
      local full = util.join(dir, name)
      if typ == 'directory' then walk(full) else add(full) end
    end
  end
  for _, f in ipairs(inputs) do
    local expanded = vim.fn.expand(f)
    local st = vim.uv.fs_stat(expanded)
    if st and st.type == 'directory' then walk(expanded)
    elseif st then add(expanded) end
  end
  return targets
end

--- Cut one sheet; returns (cells_written, error_string|nil).
local function grid_cut_sheet(file, grid_in, format, skip_empty)
  local bytes, rerr = util.read_file(file)
  if not bytes then return 0, rerr end
  local args = server.wait_for(function(cb) server.texture(file, bytes, cb) end)
  if not args then return 0, 'the language server did not answer' end
  if args[1] then return 0, args[1] end
  local t = args[2]
  local mip = nil
  for _, m in ipairs((t and t.mips) or {}) do
    if m.rgba and #m.rgba > 0 then mip = m break end
  end
  if not mip then return 0, 'no picture in it' end
  local p = { width = mip.width, height = mip.height, rgba = mip.rgba }
  local g = grid_in == 'guess' and grid_guess(p) or grid_in
  local cells = {}
  local rows, cols = 0, 0
  for _, c in ipairs(grid_cells(p, g)) do
    rows = math.max(rows, c.row + 1)
    cols = math.max(cols, c.col + 1)
    if not (skip_empty and c.empty) then cells[#cells + 1] = c end
  end
  if #cells == 0 then
    return 0, ('no cells of %dx%d from %d, %d'):format(g.cw, g.ch, g.ox, g.oy)
  end
  -- Padding counts the written cells' rows/cols, as upstream's.
  local wrows, wcols = 0, 0
  for _, c in ipairs(cells) do
    wrows = math.max(wrows, c.row + 1)
    wcols = math.max(wcols, c.col + 1)
  end
  rows, cols = wrows, wcols
  local stem = util.basename(file):gsub('%.[^%./]+$', '')
  local dir = util.join(util.dirname(file), stem .. '_cells')
  vim.fn.mkdir(dir, 'p')
  local written = 0
  for _, c in ipairs(cells) do
    local rgba = grid_cell_pixels(p, c.x, c.y, g.cw, g.ch)
    local out, cerr = sync_convert('cell.tga', format, 90, 0, grid_tga(rgba, g.cw, g.ch))
    if not out then return written, cerr or 'convert failed' end
    local dest = util.join(dir, grid_cell_name(stem, c.row, c.col, rows, cols) .. '.' .. format)
    local ok, werr = util.write_file(dest, out)
    if not ok then return written, werr end
    written = written + 1
  end
  return written, nil
end

--- `:Wc3ImageGridCut [files...]`: cut picture sheets into cells in
--- `<stem>_cells/` beside each. `given` ({grid='guess'|{ox,cw,oy,ch},
--- format=, skip=, overwrite=}) skips the dialogs (the tests);
--- returns {written=, sheets=, failed=} when it runs synchronously.
function M.grid_cut(files_arg, given)
  given = given or {}
  local inputs = files_arg
  if not inputs or #inputs == 0 then
    local p = current_path()
    inputs = p and { p } or {}
  end
  local files = grid_collect(inputs)
  if #files == 0 then
    return util.notify('WC3: pick sheets of pictures, or folders of them, to cut into cells.',
      vim.log.levels.WARN)
  end
  local function run_with(grid, format, overwrite)
    _ = overwrite -- the prompt already settled it, above
    local written, sheets, failed = 0, {}, {}
    local skip = given.skip ~= false
    for _, file in ipairs(files) do
      local n, err = grid_cut_sheet(file, grid, format, skip)
      written = written + n
      if err then
        failed[#failed + 1] = util.basename(file) .. ': ' .. tostring(err)
      else
        sheets[#sheets + 1] = file
      end
    end
    local said = ('WC3: %d cells of %d sheet%s written'):format(
      written, #sheets, #sheets == 1 and '' or 's')
    if #failed > 0 then
      util.error(said .. ('; %d failed: %s'):format(#failed, table.concat(failed, '; ')))
    else
      util.info(said)
    end
    return { written = written, sheets = sheets, failed = failed }
  end
  local function proceed(grid, format)
    if given.overwrite ~= nil then
      return run_with(grid, format, given.overwrite)
    end
    local any_existing = false
    for _, file in ipairs(files) do
      local stem = util.basename(file):gsub('%.[^%./]+$', '')
      local dir = util.join(util.dirname(file), stem .. '_cells')
      local handle = vim.uv.fs_scandir(dir)
      if handle and vim.uv.fs_scandir_next(handle) ~= nil then
        any_existing = true
        break
      end
    end
    if not any_existing then return run_with(grid, format, true) end
    local result = nil
    pick.select({ 'Write Over', 'Cancel' }, {
      prompt = 'Cell folders have files already. Cells of the same names are written over; the others kept.',
    }, function(picked)
      if picked == 'Write Over' then result = run_with(grid, format, true) end
    end)
    return result
  end
  if given.grid and given.format then
    return proceed(given.grid, given.format)
  end
  local last = grid_load_last()
  local items = { { label = "Guess Each One's", grid = 'guess' } }
  if last then
    items[#items + 1] = {
      label = ('The Last One: %dx%d from %d, %d'):format(last.cw, last.ch, last.ox, last.oy),
      grid = last,
    }
  end
  items[#items + 1] = { label = 'Type One…', grid = 'type' }
  local title = #files == 1 and util.basename(files[1]) or (#files .. ' sheets')
  pick.select(items, { prompt = 'Cut ' .. title .. ' into cells' }, function(picked)
    if not picked then return end
    local function ask_format(grid)
      pick.select({ 'png', 'blp', 'tga' }, { prompt = "The cells' format" }, function(fmt)
        if fmt then proceed(grid, fmt) end
      end)
    end
    if picked.grid ~= 'type' then
      ask_format(picked.grid)
      return
    end
    vim.ui.input({
      prompt = 'X offset, cell width, Y offset, cell height (pixels): ',
      default = last and ('%d, %d, %d, %d'):format(last.ox, last.cw, last.oy, last.ch)
        or '0, 64, 0, 64',
    }, function(typed)
      if not typed then return end
      local nums = {}
      for n in typed:gmatch('%d+') do nums[#nums + 1] = tonumber(n) end
      if #nums ~= 4 or nums[2] < 1 or nums[4] < 1 then
        return util.notify('WC3: four numbers: 0, 64, 0, 64', vim.log.levels.WARN)
      end
      local g = { ox = nums[1], cw = nums[2], oy = nums[3], ch = nums[4] }
      grid_save_last(g)
      ask_format(g)
    end)
  end)
end

function M.model_convert()
  local path = current_path()
  if not path then return util.notify('WC3: open a model first.') end
  local ext = util.ext_of(path)
  if ext ~= 'mdx' and ext ~= 'mdl' then
    return util.notify('WC3: not a model (.mdx/.mdl).', vim.log.levels.WARN)
  end
  local to_mdl = ext == 'mdx'
  local target = path:sub(1, #path - #ext - 1) .. (to_mdl and '.mdl' or '.mdx')
  server.ensure()
  local op, name, data
  local protocol_mod = protocol
  if to_mdl then
    local bytes = util.read_file(path)
    if not bytes then return util.error('WC3: cannot read ' .. path) end
    local args = server.wait_for(function(cb)
      server.objects(protocol_mod.OBJECTS_OP.TO_TEXT, path, bytes, cb)
    end)
    if not args or args[1] then return util.error('WC3: ' .. ((args and args[1]) or 'no answer')) end
    data = args[2]
  else
    local text
    local buf = util.buf_for_file(path)
    if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
      text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
    else
      text = util.read_file(path)
    end
    if not text then return util.error('WC3: cannot read ' .. path) end
    local args = server.wait_for(function(cb)
      server.objects(protocol_mod.OBJECTS_OP.TO_BYTES, target, text, cb)
    end)
    if not args or args[1] then return util.error('WC3: ' .. ((args and args[1]) or 'no answer')) end
    data = args[2]
  end
  local ok, err = util.write_file(target, data)
  if not ok then return util.error('WC3: ' .. err) end
  util.info('WC3: ' .. util.basename(path) .. ' written as ' .. util.basename(target))
end

-- ------------------------------------------------------------ hex

function M.hex(arg)
  local path = (arg and arg.path ~= '' and arg.path) or select(2, current_path())
  if not path then
    local name = vim.api.nvim_buf_get_name(0)
    path = select(2, util.id_and_path(name))
  end
  if not path or path == '' then
    return util.notify('WC3: which file? (:Wc3Hex <file>)', vim.log.levels.WARN)
  end
  if vim.fn.executable('xxd') == 0 then
    return util.error('WC3: xxd not found (needed for :Wc3Hex)')
  end
  local uri = 'xxd://' .. path
  local buf = vim.fn.bufnr(uri)
  if buf == -1 then
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, uri)
  end
  local lines = vim.fn.systemlist({ 'xxd', path })
  if vim.v.shell_error ~= 0 then
    return util.error('WC3: cannot read ' .. path)
  end
  vim.bo[buf].buftype = 'acwrite'
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = 'xxd'
  vim.bo[buf].modified = false
  vim.b[buf].neowar_hex_path = path
  vim.cmd('split')
  vim.api.nvim_win_set_buf(0, buf)
end

function M.register_hex_autocmd()
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    group = vim.api.nvim_create_augroup('neowar-hex', { clear = true }),
    pattern = 'xxd://*',
    callback = function(ev)
      local buf = ev.buf
      local path = vim.b[buf].neowar_hex_path
      local name = vim.api.nvim_buf_get_name(buf)
      if not path then path = name:sub(8) end
      local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
      -- The buffer shows xxd's default format (offsets + ASCII), so
      -- reverse that; '-p' would read the offset column as hex bytes.
      local out = vim.system({ 'xxd', '-r' }, { stdin = text, text = false }):wait()
      if out.code ~= 0 then
        return util.error('WC3: xxd -r failed: ' .. tostring(out.stderr))
      end
      local ok, err = util.write_file(path, out.stdout or '')
      if not ok then return util.error('WC3: ' .. err) end
      vim.bo[buf].modified = false
      util.info('WC3: wrote ' .. path)
    end,
  })
end

--- `:Wc3SaveAs [dest]`: copy the current file (inside a map too, via
--- its saved bytes) to a place picked. Unsaved buffer edits are not
--- taken, as the extension's provider read takes the file's bytes.
function M.save_as(dest_arg)
  local buf = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  local _, path = util.id_and_path(name)
  if name:sub(1, 6) == 'xxd://' then
    path = vim.b[buf].neowar_hex_path or path
  end
  if path == '' then
    return util.notify('WC3: which file? (open one first)', vim.log.levels.WARN)
  end
  local is_map = name:sub(1, 9) == 'wc3map://'
  local function proceed(dest)
    if not dest or dest == '' then return end
    dest = vim.fn.expand(dest)
    if dest == path then
      return util.notify('WC3: that is the file itself.', vim.log.levels.WARN)
    end
    local bytes
    if is_map then
      local args = server.wait_for(function(cb)
        server.fs(protocol.FS_OP.READ, path, '', 0, '', function(ans, err) cb(ans, err) end)
      end, 60000)
      local ans = args and args[1]
      if not ans or ans.error then
        return util.error('WC3: cannot read ' .. path .. ': '
          .. tostring((args and args[2]) or 'read failed'))
      end
      bytes = ans.data
    else
      local err
      bytes, err = util.read_file(path)
      if not bytes then return util.error('WC3: cannot read ' .. path .. ': ' .. tostring(err)) end
    end
    local ok, werr = util.write_file(dest, bytes)
    if not ok then return util.error('WC3: cannot write ' .. dest .. ': ' .. tostring(werr)) end
    util.info('WC3: saved a copy to ' .. dest)
  end
  if dest_arg and dest_arg ~= '' then return proceed(dest_arg) end
  vim.ui.input({
    prompt = 'Save As: ',
    default = vim.uv.cwd() .. '/' .. util.basename(path),
  }, proceed)
end

--- `:Wc3RevealFolder [path]`: open the current file's folder (or the
--- given file's/folder's) in the OS file manager.
function M.reveal_folder(arg_path)
  local path = arg_path
  if not path or path == '' then path = current_path() end
  if not path or path == '' then
    return util.notify('WC3: open a file first (or name one).', vim.log.levels.WARN)
  end
  path = vim.fn.expand(path)
  local st = vim.uv.fs_stat(path)
  local dir = (st and st.type == 'directory') and path or util.dirname(path)
  if vim.ui.open then
    vim.ui.open('file://' .. dir)
  else
    vim.system({ 'xdg-open', dir }, {}, function() end)
  end
end

-- ------------------------------------------------------------ projects

local function template_text()
  local root = server.plugin_root()
  local path = util.join(root, 'templates', 'wc3.bni.template')
  return util.read_file(path) or ''
end

local function project_manifest_text(o)
  local text = template_text()
  text = text:gsub('{game}', function()
    return o.game and ('game=' .. manifest.value(o.game)) or '// game="C:/Games/Warcraft III"'
  end, 1)
  local roots = {}
  if o.roots then
    for _, r in ipairs(o.roots) do roots[#roots + 1] = 'root=' .. manifest.value(r) end
  end
  text = text:gsub('{root}', function()
    return #roots > 0 and table.concat(roots, '\n') or '// root=root'
  end, 1)
  text = text:gsub('{code}', function()
    return o.code and ('sources=' .. manifest.value(o.code)) or '// sources=src'
  end, 1)
  text = text:gsub('{script}', function()
    if not o.angelscript then return '' end
    return '// AngelScript: a war3map.as in a root is kept as it is; one in [code]\n'
      .. '// sources= is one script with what the build makes (gg_unit_ ... seen in it).\n'
      .. 'script=as\n'
  end, 1)
  text = text:gsub('{out}', function()
    return manifest.value('build/' .. (o.out or 'map.w3x'))
  end, 1)
  text = text:gsub('{test}', function()
    if not o.angelscript then return '// [test]' end
    return "// The map's script is AngelScript, which only UjAPI runs.\n[test]\nujapi=1"
  end, 1)
  text = text:gsub('{icons}', function()
    return o.icons and 'source=icons' or '// source=icons'
  end, 1)
  return text
end

local LOCAL = 'wc3.local.bni'
local LOCAL_HEAD = '// My own settings of this project, kept out of the repository (.gitignore).\n'
  .. '// A section here replaces the same section of wc3.bni whole.\n'
local IGNORED = { '.DS_Store', 'build/', '.wc3/', LOCAL }
local BIG = 90 * 1024 * 1024
local ROOT = 'root'
local BACKUP = '.backup'

--- Write a new project's `wc3.bni`; a game folder outside the project
--- goes into `wc3.local.bni` (one's own, ignored) instead. True when it
--- did. `o`: {roots, code, out, angelscript}.
local function write_new_settings(project_dir, game, o)
  o = vim.deepcopy(o or {})
  local rel_game = game and project.relative(project_dir, game) or nil
  local own = rel_game ~= nil
    and (rel_game:sub(1, 1) == '/' or rel_game:match('^%a:') ~= nil or false)
  if own then o.game = nil else o.game = rel_game end
  util.write_file(util.join(project_dir, 'wc3.bni'), project_manifest_text(o))
  if own then
    local text = manifest.set(LOCAL_HEAD, 'project', 'game', { manifest.value(rel_game) })
    util.write_file(util.join(project_dir, LOCAL), text)
  end
  return own
end

local function gitignore(project_dir, lines)
  local file = util.join(project_dir, '.gitignore')
  local was = util.read_file(file) or ''
  local has = {}
  for l in was:gmatch('[^\n]+') do has[l:match('^%s*(.-)%s*$')] = true end
  local add = {}
  for _, l in ipairs(lines) do
    if not has[l] then add[#add + 1] = l end
  end
  if #add == 0 and was ~= '' then return end
  local prefix = (was ~= '' and was:sub(-1) ~= '\n') and '\n' or ''
  util.write_file(file, was .. prefix .. table.concat(add, '\n') .. (#add > 0 and '\n' or ''))
end

--- Ask for the game's folder: known ones with their versions through
--- `wc3 game`, another (typed, checked), or later
--- (`neowar.game.pick`). `cb(game|nil, cancelled)`.
local function ask_game(cb)
  require('neowar.game').pick({
    prompt = "The game the project is for (its files are under the map's)",
    later = true,
  }, cb)
end

function M.new_project(arg)
  local folder = arg and arg.path ~= '' and arg.path or nil
  local function make(the_folder)
    if not the_folder or the_folder == '' then return end
    the_folder = vim.fn.expand(the_folder)
    if vim.uv.fs_stat(util.join(the_folder, 'wc3.bni')) then
      util.notify(the_folder .. ' is a project already: its wc3.bni opened.')
      vim.cmd.edit(vim.fn.fnameescape(util.join(the_folder, 'wc3.bni')))
      return
    end
    ask_game(function(game, cancelled)
      if cancelled then return end
      vim.fn.mkdir(util.join(the_folder, ROOT), 'p')
      local own = write_new_settings(the_folder, game, { roots = { ROOT } })
      gitignore(the_folder, IGNORED)
      vim.cmd.edit(vim.fn.fnameescape(util.join(the_folder, 'wc3.bni')))
      util.info('WC3: project made in ' .. the_folder
        .. (game and '' or ' (no game yet: set game= in wc3.bni)')
        .. (own and ' (your game folder in wc3.local.bni)' or ''))
    end)
  end
  if folder then return make(folder) end
  vim.ui.input({ prompt = "The new project's folder: ", default = vim.uv.cwd() .. '/' }, make)
end

local AS_SCRIPT_TEMPLATE = table.concat({
  '// AngelScript map script (UjAPI): config() runs before main().',
  '// Include project files with: #include "Scripts\\name.as"',
  '',
  'void config() {',
  '}',
  '',
  'void main() {',
  '}',
  '',
}, '\n')

--- Write `key=raw` into every `[section]` of its settings file (the
--- local file when it replaces that section), adding the section when
--- absent. Returns changed_boolean, target|nil, err|nil.
local function set_settings_section(manifest_path, section, key, raw)
  local target = project.file_for(manifest_path, section)
  local old = project.text_of(target)
  local count = 0
  for _, sec in ipairs(manifest.parse(old)) do
    if sec.name == section then count = count + 1 end
  end
  local text = old
  if count == 0 then
    text = manifest.set(text, section, key, { raw })
  else
    for i = 0, count - 1 do
      text = manifest.set(text, section, key, { raw }, i)
    end
  end
  if text == old then return false, target end
  local ok, err = project.write_settings(target, text)
  if not ok then return nil, target, err end
  return true, target
end

local function first_entry_dir(root, text)
  local function trim(s) return (s or ''):match('^%s*(.-)%s*$') end
  local candidates = {}
  for _, raw in ipairs(manifest.get(text, 'code', 'sources')) do
    local value = manifest.unvalue(raw)
    for part in (value .. ','):gmatch('([^,]*),') do
      part = trim(part)
      if part ~= '' then
        local prefix = part:match('^([^%*%?]*)') or ''
        prefix = prefix:gsub('[/\\]+$', '')
        if prefix ~= '' then
          local p = prefix
          if p:sub(1, 1) ~= '/' and not p:match('^%a:') then p = util.join(root, p) end
          p = vim.fs.normalize(p)
          local st = vim.uv.fs_stat(p)
          if st and st.type == 'directory' then return p end
          candidates[#candidates + 1] = p
        end
      end
    end
  end
  local mroots = manifest.get(text, 'map', 'root')
  for i = #mroots, 1, -1 do
    local v = manifest.unvalue(mroots[i])
    if v ~= '' then
      local p = v
      if p:sub(1, 1) ~= '/' and not p:match('^%a:') then p = util.join(root, p) end
      p = vim.fs.normalize(p)
      local st = vim.uv.fs_stat(p)
      if st and st.type == 'directory' then return p end
    end
  end
  if candidates[1] then return candidates[1] end
  return root
end

--- `:Wc3NewAngelScriptProject [folder]`: new project with script=as and
--- `[test] ujapi=1` and an entry src/war3map.as.
function M.new_angel_script_project(arg)
  local folder = arg and arg.path ~= '' and arg.path or nil
  local function make(the_folder)
    if not the_folder or the_folder == '' then return end
    the_folder = vim.fn.expand(the_folder)
    local existing = util.join(the_folder, 'wc3.bni')
    if vim.uv.fs_stat(existing) then
      util.notify(the_folder .. ' is a project already: its wc3.bni opened.')
      vim.cmd.edit(vim.fn.fnameescape(existing))
      return
    end
    ask_game(function(game, cancelled)
      if cancelled then return end
      vim.fn.mkdir(util.join(the_folder, ROOT), 'p')
      vim.fn.mkdir(util.join(the_folder, 'src'), 'p')
      local o = { roots = { ROOT }, code = 'src', angelscript = true }
      local own = write_new_settings(the_folder, game, o)
      util.write_file(util.join(the_folder, 'src', 'war3map.as'), AS_SCRIPT_TEMPLATE)
      gitignore(the_folder, IGNORED)
      local manifest_path = util.join(the_folder, 'wc3.bni')
      vim.cmd.edit(vim.fn.fnameescape(manifest_path))
      util.info('WC3: AngelScript/UjAPI project made in ' .. the_folder
        .. (game and '' or ' (no game yet: set game= in wc3.bni)')
        .. (own and ' (your game folder in wc3.local.bni)' or ''))
      if not require('neowar.ujapi').find_folder() then
        util.notify('WC3: no UjAPI folder found; :Wc3Ujapi shows status, :Wc3UjapiInstall copies it.',
          vim.log.levels.WARN)
      end
    end)
  end
  if folder then return make(folder) end
  vim.ui.input({ prompt = "The new project's folder: ", default = vim.uv.cwd() .. '/' }, make)
end

--- `:Wc3SwitchToAngelScript [project]`: set script=as on every build,
--- [test] ujapi=1, and create war3map.as when no entry exists.
function M.switch_to_angel_script(arg)
  local arg_path = nil
  if type(arg) == 'table' then arg_path = arg.path elseif type(arg) == 'string' then arg_path = arg end
  if arg_path == '' then arg_path = nil end
  project.pick_manifest(arg_path, 'Switch which project to AngelScript/UjAPI?', function(manifest_path)
    if not manifest_path then return end
    local root = util.dirname(manifest_path)
    local changed = {}
    local ok, target, err = set_settings_section(manifest_path, 'build', 'script', 'as')
    if ok == nil then return util.error('WC3: switch to AngelScript: ' .. tostring(err)) end
    if ok then changed[#changed + 1] = 'build script=as (' .. util.basename(target) .. ')' end
    ok, target, err = set_settings_section(manifest_path, 'test', 'ujapi', '1')
    if ok == nil then return util.error('WC3: switch to AngelScript: ' .. tostring(err)) end
    if ok then changed[#changed + 1] = '[test] ujapi=1 (' .. util.basename(target) .. ')' end
    local info = require('neowar.ujapi').inspect(manifest_path)
    local created = nil
    if #info.project.entries == 0 then
      local dir = first_entry_dir(root, project.settings_text(manifest_path))
      vim.fn.mkdir(dir, 'p')
      local entry = util.join(dir, 'war3map.as')
      if not vim.uv.fs_stat(entry) then
        local wok = util.write_file(entry, AS_SCRIPT_TEMPLATE)
        if wok then
          created = entry
          changed[#changed + 1] = 'created ' .. util.basename(entry) .. ' (' .. dir .. ')'
        end
      end
    end
    if #changed == 0 then
      util.info('WC3: ' .. root .. ' is already set up for AngelScript/UjAPI.')
    else
      util.info('WC3: switched ' .. root .. ' to AngelScript/UjAPI: ' .. table.concat(changed, '; '))
    end
    if not require('neowar.ujapi').find_folder() then
      util.notify('WC3: no UjAPI folder found; :Wc3Ujapi shows status, :Wc3UjapiInstall copies it.',
        vim.log.levels.WARN)
    end
    return { manifest = manifest_path, changed = changed, created = created }
  end)
end

local function back_up(project_dir, map)
  local dir = util.join(project_dir, BACKUP)
  vim.fn.mkdir(dir, 'p')
  local t = os.date('*t')
  local stamp = ('%04d-%02d-%02d_%02d:%02d:%02d'):format(t.year, t.month, t.day, t.hour, t.min, t.sec)
  local name = util.basename(map)
  local backup = util.join(dir, stamp .. '_' .. name)
  local n = 2
  while vim.uv.fs_stat(backup) do
    local stem = name:gsub('%.[^%.]*$', '')
    local ext = name:match('(%.[^%.]*)$') or ''
    backup = util.join(dir, ('%s_%s (%d)%s'):format(stamp, stem, n, ext))
    n = n + 1
  end
  local data = util.read_file(map)
  if data then util.write_file(backup, data) end
  return backup
end

function M.new_project_from_map(arg)
  local map = arg and arg.path ~= '' and arg.path or nil
  local function make(the_map)
    if not the_map then return end
    the_map = vim.fn.expand(the_map)
    local project_dir = util.dirname(the_map)
    if util.basename(project_dir) == BACKUP then
      return util.notify(util.basename(the_map)
        .. ' is a backup a project keeps as the map was; the project is '
        .. util.dirname(project_dir) .. '.', vim.log.levels.WARN)
    end
    if vim.uv.fs_stat(util.join(project_dir, 'wc3.bni')) then
      util.notify("There's a project there already (" .. util.join(project_dir, 'wc3.bni')
        .. '): its wc3.bni opened; add the map as a root in [map] if it isn\'t one.')
      vim.cmd.edit(vim.fn.fnameescape(util.join(project_dir, 'wc3.bni')))
      return
    end
    local ext = util.ext_of(the_map)
    local function proceed(keep)
      local base = keep and util.basename(the_map) or ('map.' .. ext)
      local same = keep or util.basename(the_map):lower() == base
      if not same and vim.uv.fs_stat(util.join(project_dir, base)) then
        return util.notify(util.join(project_dir, base)
          .. " is there already: the project's map would be it. Move it away first.",
          vim.log.levels.WARN)
      end
      ask_game(function(game, cancelled)
        if cancelled then return end
        local backup = back_up(project_dir, the_map)
        if not same then
          util.write_file(util.join(project_dir, base), util.read_file(the_map) or '')
          os.remove(the_map)
        end
        local map_path = util.join(project_dir, base)
        project.run_wc3({ 'angelscript', map_path }, {}, function(r)
          local is_as = false
          if r.code == 0 then
            local ok, v = pcall(vim.json.decode, r.out or 'null')
            is_as = ok and type(v) == 'string' and v ~= ''
          end
          vim.fn.mkdir(util.join(project_dir, keep and 'src' or ROOT), 'p')
          local o = keep and { roots = { base }, code = 'src', out = base }
            or { roots = { base, ROOT }, out = base }
          o.angelscript = is_as
          local own = write_new_settings(project_dir, game, o)
          local lines = vim.list_extend(vim.deepcopy(IGNORED), { BACKUP .. '/' })
          local st = vim.uv.fs_stat(backup)
          if st and st.size > BIG then lines[#lines + 1] = '/' .. base end
          gitignore(project_dir, lines)
          vim.cmd.edit(vim.fn.fnameescape(util.join(project_dir, 'wc3.bni')))
          util.info('WC3: project made in ' .. project_dir
            .. (keep and ' (map kept as it is)' or '')
            .. (is_as and ' (AngelScript map)' or '')
            .. (own and ' (your game folder in wc3.local.bni)' or '')
            .. ' (original kept in .backup/)')
        end)
      end)
    end
    pick.select({
      {
        label = 'Files in a Folder',
        detail = 'The map is renamed map.' .. ext
          .. ', its files can be taken out into root/: for version control and work on it together.',
        keep = false,
      },
      {
        label = 'Keep the Map as It Is',
        detail = util.basename(the_map)
          .. ' stays what the World Editor edits; the code goes in src/, a build puts them together.',
        keep = true,
      },
    }, {
      prompt = ('A project of %s: how is its map kept?'):format(util.basename(the_map)),
      format_item = function(it) return it.label end,
      preview = function(it) return { it.label, '', it.detail or '' } end,
      preview_title = 'New project',
    }, function(chosen)
      if chosen then proceed(chosen.keep) end
    end)
  end
  if map then return make(map) end
  local p = current_path()
  if p and (util.has_ext(p, 'w3x') or util.has_ext(p, 'w3m')) then return make(p) end
  vim.ui.input({ prompt = 'The .w3x/.w3m map: ', default = vim.uv.cwd() .. '/' }, make)
end

-- ------------------------------------------------------------ maps

local function fs_sync(op, path, to, flags, data)
  local args = server.wait_for(function(cb)
    server.fs(op, path, to, flags, data, function(ans, err) cb(ans, err) end)
  end)
  if not args then return nil, 'the language server did not answer' end
  return args[1], args[2]
end

local function map_arg(arg)
  if arg and arg.path and arg.path ~= '' then return arg.path end
  local p = current_path()
  if p and (util.has_ext(p, 'w3x') or util.has_ext(p, 'w3m')) then return p end
  local name = vim.api.nvim_buf_get_name(0)
  if name:sub(1, 10) == 'wc3map:///' then
    local inner = name:sub(10)
    local m = util.map_of(inner)
    if m then return m end
  end
  return nil
end

function M.map_info(arg)
  local map = map_arg(arg)
  if not map then
    return vim.ui.input({ prompt = 'The map (.w3x/.w3m): ' }, function(p)
      if p and p ~= '' then M.map_info({ path = vim.fn.expand(p) }) end
    end)
  end
  server.ensure()
  local ans, err = fs_sync(protocol.FS_OP.INFO, map, '', 0, '')
  if not ans then return util.error('WC3: ' .. tostring(err)) end
  if ans.error then
    return util.error('WC3: ' .. tostring(ans.error_message ~= '' and ans.error_message or ans.error))
  end
  local lines = { 'Map: ' .. map, '' }
  local ok, info = pcall(vim.json.decode, ans.data or '')
  if ok and type(info) == 'table' then
    local keys = {}
    for k in pairs(info) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
      local v = info[k]
      if type(v) ~= 'table' then lines[#lines + 1] = ('%-12s %s'):format(k .. ':', tostring(v)) end
    end
  else
    lines[#lines + 1] = ans.data or ''
  end
  util.float(lines, { title = 'WC3: Map', enter = true })
  return map
end

function M.map_restore_names(arg)
  local map = map_arg(arg)
  if not map then return util.notify('WC3: which map? (:Wc3MapRestoreNames <map>)', vim.log.levels.WARN) end
  server.ensure()
  local flags = protocol.FS_FLAG.CREATE
  if arg and arg.deep then flags = flags + protocol.FS_FLAG.DEEP end
  local ans, err = fs_sync(protocol.FS_OP.RESTORE_NAMES, map, '', flags, '')
  if not ans then return util.error('WC3: ' .. tostring(err)) end
  if ans.error then
    return util.error('WC3: ' .. tostring(ans.error_message ~= '' and ans.error_message or ans.error))
  end
  util.info('WC3: names restored into (listfile) of ' .. util.basename(map))
  if ans.data and ans.data ~= '' then util.float(vim.split(ans.data, '\n'), { title = 'WC3: (listfile)' }) end
end

function M.map_to_folder(arg)
  local map = map_arg(arg)
  if not map then return util.notify('WC3: which map? (:Wc3MapToFolder <map>)', vim.log.levels.WARN) end
  local folder = arg and arg.to or util.join(util.dirname(map), 'root')
  server.ensure()
  -- Dry first when the server supports reporting conflicts (flag 16);
  -- the answer's data is JSON either way. The VS Code dialog asks per
  -- file; v1 shows the plan and converts with overwrite.
  local dry = fs_sync(protocol.FS_OP.EXTRACT, map, folder, protocol.FS_FLAG.DRY, '')
  local plan_text = dry and dry.data or ''
  local function confirm()
    local ans, err = fs_sync(protocol.FS_OP.EXTRACT, map, folder, protocol.FS_FLAG.OVERWRITE, '')
    if not ans then return util.error('WC3: ' .. tostring(err)) end
    if ans.error then
      return util.error('WC3: ' .. tostring(ans.error_message ~= '' and ans.error_message or ans.error))
    end
    util.info('WC3: ' .. util.basename(map) .. ' converted into ' .. folder .. '/ (original kept in .backup/)')
  end
  if plan_text ~= '' then
    local lines = { 'Converting ' .. map .. ' into ' .. folder .. ':', plan_text, '',
      '(The original map file is left untouched.)' }
    util.float(lines, { title = 'WC3: Convert to folder', enter = false })
    pick.select({ 'Convert (overwrite)', 'Cancel' }, { prompt = 'Convert the map to a folder?' }, function(choice)
      if choice == 'Convert (overwrite)' then confirm() end
    end)
  else
    confirm()
  end
end

local function map_fs(op, path, to, flags, data, cb)
  local ok, reason = server.ensure()
  if not ok then return cb(nil, reason or 'cannot start wc3 server') end
  server.fs(op, path, to or '', flags or 0, data or '', function(ans, err)
    vim.schedule(function() cb(ans, err) end)
  end)
end

local function fs_reason(ans, err)
  if err then return tostring(err) end
  if ans and ans.error and ans.error ~= 0 then
    return tostring(ans.error_message ~= '' and ans.error_message or ('fs error ' .. tostring(ans.error)))
  end
  return nil
end

local function map_inner(map, p)
  p = p:gsub('^%s+', ''):gsub('%s+$', '')
  if p:sub(1, #map + 1) == map .. '/' then return p end
  if p:sub(1, 1) == '/' or p:match('^%a:[/\\]') then return p end
  return map .. '/' .. p:gsub('^/+', '')
end

function M.map_files(arg)
  local map = map_arg(arg)
  if not map then
    return vim.ui.input({ prompt = 'The map (.w3x/.w3m): ' }, function(p)
      if p and p ~= '' then M.map_files({ path = vim.fn.expand(p) }) end
    end)
  end
  server.ensure()
  local found = {}
  local function walk(dir_path)
    local ans = fs_sync(protocol.FS_OP.READ_DIR, dir_path, '', 0, '')
    if not ans or ans.error then return end
    for _, e in ipairs(ans.entries or {}) do
      local full = dir_path .. '/' .. e.name
      if e.kind == 2 then walk(full)
      else found[#found + 1] = full end
    end
  end
  walk(map)
  table.sort(found)
  local NEW, IMPORT, RENAME, DELETE = 'New file…', 'Import file…', 'Rename file…', 'Delete file…'
  local items = { NEW, IMPORT, RENAME, DELETE }
  for _, f in ipairs(found) do items[#items + 1] = f end
  local action_desc = {
    [NEW] = 'Create a new file inside the map (then open it).',
    [IMPORT] = 'Copy a local file into the map (then open it).',
    [RENAME] = 'Pick a map file and rename it inside the map.',
    [DELETE] = 'Pick a map file and delete it from the map.',
  }
  local preview_cache = {}
  local function looks_text(data)
    if data:find('\0', 1, true) then return false end
    local head = data:sub(1, 4096)
    local bad = 0
    for i = 1, #head do
      local b = head:byte(i)
      if (b < 32 and b ~= 9 and b ~= 10 and b ~= 13) or b == 127 then bad = bad + 1 end
    end
    return bad <= math.max(2, #head * 0.02)
  end
  local function file_preview(path)
    if preview_cache[path] then return preview_cache[path] end
    local lines = { 'in ' .. map, 'file: ' .. path, '' }
    local uri = 'wc3map://' .. path
    local buf = vim.fn.bufnr(uri)
    local content = nil
    local binary_size = nil
    if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
      content = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    else
      local ans, err = fs_sync(protocol.FS_OP.READ, path, '', 0, '')
      if not ans or ans.error then
        lines[#lines + 1] = '(cannot read: ' .. tostring(
          ans and ans.error_message ~= '' and ans.error_message or ans and ans.error or err or '?') .. ')'
        preview_cache[path] = lines
        return lines
      end
      local data = ans.data or ''
      if not looks_text(data) then
        binary_size = #data
      else
        content = vim.split(data:gsub('\r\n', '\n'), '\n', { plain = true })
        if content[#content] == '' then content[#content] = nil end
      end
    end
    if binary_size then
      lines[#lines + 1] = ('binary file: %d bytes'):format(binary_size)
      lines[#lines + 1] = 'Enter: open (known binary formats show their text form)'
    elseif not content or #content == 0 then
      lines[#lines + 1] = '(empty file)'
    else
      local cap = 300
      for i = 1, math.min(#content, cap) do lines[#lines + 1] = content[i] end
      if #content > cap then
        lines[#lines + 1] = ('… (%d more lines)'):format(#content - cap)
      end
    end
    preview_cache[path] = lines
    return lines
  end
  local function fail(prefix, ans, err)
    util.error('WC3: ' .. prefix .. ': ' .. tostring(fs_reason(ans, err)))
  end
  local function reopen()
    return M.map_files({ path = map })
  end
  local function pick_existing(prompt, cb)
    if #found == 0 then return util.notify('WC3: no files in ' .. map, vim.log.levels.WARN) end
    pick.select(found, {
      prompt = prompt,
      preview = function(p)
        return { 'in ' .. map, 'file: ' .. p }
      end,
      preview_title = 'Map file',
    }, function(p)
      if p then cb(p) end
    end)
  end
  local function do_new()
    vim.ui.input({ prompt = 'New map file path: ', default = map .. '/newfile' }, function(p)
      if not p or p == '' then return end
      local dest = map_inner(map, p)
      -- (A zero-byte member doesn't read back through storm-rs's mapfs:
      -- start new text files with one newline.)
      map_fs(protocol.FS_OP.WRITE, dest, '', protocol.FS_FLAG.CREATE, '\n', function(ans, err)
        local why = fs_reason(ans, err)
        if why then return fail('cannot create ' .. dest, ans, err) end
        util.info('WC3: created ' .. dest)
        vim.cmd.edit('wc3map://' .. dest)
      end)
    end)
  end
  local function do_import()
    vim.ui.input({ prompt = 'Local file to import: ', completion = 'file' }, function(src)
      if not src or src == '' then return end
      src = vim.fn.expand(src)
      local data = util.read_file(src)
      if data == nil then return util.error('WC3: cannot read ' .. src) end
      vim.ui.input({ prompt = 'Import into map as: ', default = map .. '/' .. util.basename(src) },
        function(dest)
          if not dest or dest == '' then return end
          dest = map_inner(map, dest)
          local flags = protocol.FS_FLAG.CREATE + protocol.FS_FLAG.OVERWRITE
          map_fs(protocol.FS_OP.WRITE, dest, '', flags, data, function(ans, err)
            local why = fs_reason(ans, err)
            if why then return fail('cannot import ' .. dest, ans, err) end
            util.info('WC3: imported ' .. util.basename(src) .. ' -> ' .. dest)
            vim.cmd.edit('wc3map://' .. dest)
          end)
        end)
    end)
  end
  local function do_rename()
    pick_existing('Rename which map file?', function(from)
      vim.ui.input({ prompt = 'Rename map file to: ', default = from }, function(to)
        if not to or to == '' or to == from then return end
        to = map_inner(map, to)
        map_fs(protocol.FS_OP.RENAME, from, to, protocol.FS_FLAG.OVERWRITE, '', function(ans, err)
          local why = fs_reason(ans, err)
          if why then return fail('cannot rename ' .. from, ans, err) end
          local old_name = 'wc3map://' .. from
          local old_buf = vim.fn.bufnr(old_name)
          if old_buf ~= -1 and vim.api.nvim_buf_is_valid(old_buf) then
            if vim.api.nvim_get_current_buf() == old_buf then
              vim.cmd.edit('wc3map://' .. to)
              pcall(vim.cmd.bwipeout, old_buf)
            elseif not vim.bo[old_buf].modified then
              pcall(vim.api.nvim_buf_delete, old_buf, { force = true })
            end
          end
          util.info('WC3: renamed ' .. from .. ' -> ' .. to)
          reopen()
        end)
      end)
    end)
  end
  local function do_delete()
    pick_existing('Delete which map file?', function(target)
      pick.select({ 'Delete', 'Cancel' }, { prompt = 'Delete map file ' .. target .. '?' }, function(choice)
        if choice ~= 'Delete' then return end
        map_fs(protocol.FS_OP.DELETE, target, '', 0, '', function(ans, err)
          local why = fs_reason(ans, err)
          if why then return fail('cannot delete ' .. target, ans, err) end
          local buf = vim.fn.bufnr('wc3map://' .. target)
          if buf ~= -1 and vim.api.nvim_buf_is_valid(buf) then
            if vim.api.nvim_get_current_buf() == buf then
              pcall(vim.cmd.bwipeout)
            elseif not vim.bo[buf].modified then
              pcall(vim.api.nvim_buf_delete, buf, { force = true })
            end
          end
          util.info('WC3: deleted ' .. target)
          reopen()
        end)
      end)
    end)
  end
  pick.select(items, {
    prompt = util.basename(map) .. ' — open or act:',
    preview = function(picked)
      if action_desc[picked] then
        return { picked, '', action_desc[picked], 'in ' .. map }
      end
      return file_preview(picked)
    end,
    preview_title = 'Map file',
  }, function(picked)
    if not picked then return end
    if picked == NEW then return do_new() end
    if picked == IMPORT then return do_import() end
    if picked == RENAME then return do_rename() end
    if picked == DELETE then return do_delete() end
    vim.cmd.edit('wc3map://' .. picked)
  end)
  return map
end

function M.maps()
  local cwd = vim.uv.cwd()
  local found = {}
  local projects = project.manifests(cwd, 200)
  for _, m in ipairs(projects) do found[#found + 1] = m end
  local maps = vim.fn.globpath(cwd, '**/*.{w3x,w3m}', false, true)
  for _, m in ipairs(maps) do found[#found + 1] = m end
  if #found == 0 then return util.notify('WC3: no wc3.bni projects or maps under ' .. cwd) end
  pick.select(found, {
    prompt = 'WC3 Maps/Projects:',
    preview = function(path)
      if util.basename(path) == 'wc3.bni' then
        return require('neowar.picker').manifest_preview(path)
      end
      local st = vim.uv.fs_stat(path)
      return {
        path,
        st and ('size: %d bytes'):format(st.size or 0) or '',
        st and ('modified: %s'):format(os.date('%Y-%m-%d %H:%M:%S',
          math.floor(st.mtime or 0))) or '',
      }
    end,
    preview_title = 'Project / Map',
  }, function(picked)
    if not picked then return end
    vim.cmd.edit(vim.fn.fnameescape(picked))
  end)
end

-- ------------------------------------------------------------ assets

function M.asset_plan(arg)
  local file = arg and arg.path ~= '' and arg.path or current_path()
  if not file then return util.notify('WC3: which model or texture? (:Wc3AssetPlan <file>)') end
  local root = util.manifest_of(file)
  local folder = root and util.dirname(root) or vim.uv.cwd()
  project.run_wc3({ 'asset-plan', folder, file }, { cwd = folder }, function(r)
    if r.code ~= 0 then return util.error('WC3: ' .. ((r.err or ''):gsub('%s+$', ''))) end
    local lines = vim.split(r.out or '', '\n', { plain = true })
    util.float(lines, { title = 'WC3: Asset plan', enter = true })
  end)
end

-- ------------------------------------------------------------ server/misc

function M.declarations_check()
  require('neowar.declarations').check(true, function(result)
    if type(result) == 'number' then
      util.info(("WC3: the game's declarations checked: %d changed."):format(result))
    else
      util.error("WC3: the game's declarations couldn't be checked (" .. tostring(result) .. ').')
    end
  end)
end

function M.server_log()
  local log = server.state.log
  local lines = vim.deepcopy(log)
  for _, s in ipairs(server.state.status or {}) do
    lines[#lines + 1] = '[busy] ' .. s
  end
  if #lines == 0 then lines = { '(no log yet)' } end
  util.float(lines, { title = 'WC3: Server Log', enter = true, filetype = 'log' })
end

function M.server_status()
  local steps = server.state.status or {}
  local lines = #steps > 0 and vim.deepcopy(steps) or { '(idle)' }
  local bin = server.state.bin
  if bin then table.insert(lines, 1, 'binary: ' .. bin.path .. ' (' .. bin.mode .. ')') end
  util.float(lines, { title = 'WC3: Server Status', enter = true })
end

function M.status()
  local st = require('neowar').status()
  local lines = {
    'server:   ' .. tostring(st.server),
    'building: ' .. tostring(st.building),
    'busy:     ' .. tostring(st.busy_count),
  }
  local bin = server.state.bin
  if bin then lines[#lines + 1] = 'binary:   ' .. bin.path .. ' (' .. bin.mode .. ')' end
  local manifest_path = project.manifest_of(nil)
  lines[#lines + 1] = 'project:  ' .. (manifest_path or '(none)')
  if manifest_path then
    local last = st.last_build[manifest_path]
    lines[#lines + 1] = 'last build: ' .. ((last and last ~= '') and last or '(default/none)')
  end
  local cfg = require('neowar.config').get()
  lines[#lines + 1] = 'build on save: ' .. (cfg.build_on_save and 'on' or 'off')
  lines[#lines + 1] = 'build on external change: ' .. (cfg.build_on_external_change and 'on' or 'off')
  if manifest_path then
    local uj = require('neowar.ujapi').inspect(manifest_path)
    lines[#lines + 1] = 'ujapi:    ' .. (uj.found or '(not found)')
  end
  if st.busy_count > 0 then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'Busy:'
    for _, item in ipairs(st.busy) do lines[#lines + 1] = '  - ' .. tostring(item) end
  end
  util.float(lines, { title = 'WC3: Status', enter = true })
end

function M.restart_server()
  require('neowar.lsp')._state.initialized = false
  server.stop()
  local ok, reason = server.ensure()
  if not ok then return util.error('neowar: ' .. (reason or 'cannot restart')) end
  -- The shim's docs were cleared by on_exit: stop the client and
  -- re-attach every supported buffer so didOpen goes out again.
  for _, client in ipairs(vim.lsp.get_clients({ name = 'neowar' })) do
    pcall(function() client:stop() end)
  end
  local lsp = require('neowar.lsp')
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf)
      and require('neowar.lang').supported(vim.bo[buf].filetype) then
      lsp.start_client(buf)
    end
  end
  util.info('WC3: server restarted')
end

function M.roots_changed()
  require('neowar.lsp').refresh_roots()
  util.info('WC3: roots sent: ' .. table.concat(require('neowar.lsp').roots(), ', '))
end

function M.build_server(arg)
  local dir = arg and arg.path ~= '' and arg.path or cfg().build_dir
    or util.join(server.plugin_root(), '..', 'wc3-build-src')
  local script = util.join(server.plugin_root(), 'scripts', 'build-server.sh')
  local buf = log_buffer('Wc3BuildServer')
  show_log(buf)
  log_append(buf, 'Building wc3 into ' .. dir .. ' (clones sibling WarRaft repos, cargo build --release; needs cargo + cmake)\n')
  vim.system({ 'bash', script, dir }, {
    text = true,
    stdout = function(_, data) if data then log_append(buf, data) end end,
    stderr = function(_, data) if data then log_append(buf, data) end end,
  }, function(result)
    vim.schedule(function()
      if result.code == 0 then
        util.info('WC3: built. Set bin in setup() or put wc3 in <plugin>/bin/.')
      else
        util.error('WC3: build failed (code ' .. result.code .. '); see the log.')
      end
    end)
  end)
end

function M.mcp_config()
  local bin = server.state.bin and server.state.bin.path or '<path-to-wc3>'
  if bin == '<path-to-wc3>' or util.basename(bin) == 'wc3-server' then
    local cli = server.find_cli()
    bin = cli or 'wc3'
  end
  local lines = {
    '-- .mcp.json (Claude Code and other MCP clients; `wc3 mcp`):',
    '{',
    '  "mcpServers": {',
    '    "wc3": { "command": ' .. vim.json.encode(bin) .. ', "args": ["mcp"] }',
    '  }',
    '}',
    '',
    '-- Env WC3_DECLARATIONS points at the kept declarations',
    '-- (' .. require('neowar.declarations').cache_file() .. ').',
  }
  util.float(lines, { title = 'WC3: MCP', enter = true, filetype = 'jsonc' })
end

local function rawcode_under_cursor()
  local word = vim.fn.expand('<cword>')
  if type(word) == 'string' and word:match('^[%w][%w][%w][%w]$') then
    return word
  end
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1
  local around = line:sub(math.max(1, col - 8), math.min(#line, col + 8))
  local q = around:match("'([%w][%w][%w][%w])'")
  return q
end

local function current_object_section(code)
  local buf = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  local _, path = util.id_and_path(name)
  local ext = util.ext_of(path)
  if not ext:match('^w3%w$') then return nil, 'open an object file (.w3a/.w3u/...) first' end
  local sections = require('neowar.sections')
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local parsed = sections.parse(lines)
  local target = code
  if not target or target == '' then
    local row = vim.api.nvim_win_get_cursor(0)[1]
    for _, sec in ipairs(parsed) do
      if #sec.header == 4 and row >= sec.start and row <= sec.stop then
        target = sec.header
        break
      end
    end
  end
  if not target or target == '' then return nil, 'no object section found (place cursor inside one or pass rawcode)' end
  for _, sec in ipairs(parsed) do
    if sec.header == target and #sec.header == 4 then
      return { buf = buf, lines = lines, section = sec, code = target, path = path }
    end
  end
  return nil, 'object [' .. target .. '] not found in this file'
end


-- ------------------------------------------------------------ map archive files

local function current_map_path()
  local name = vim.api.nvim_buf_get_name(0)
  local _, path = util.id_and_path(name)
  if name:sub(1, 9) == 'wc3map://' then
    return path, name
  end
  if path ~= '' and util.in_map(path) then
    return path, name
  end
  return nil, name
end

local function fs_map(op, path, to, flags, data, cb)
  local ok, reason = server.ensure()
  if not ok then return cb(nil, reason or 'cannot start wc3 server') end
  server.fs(op, path, to or '', flags or 0, data or '', function(ans, err)
    vim.schedule(function() cb(ans, err) end)
  end)
end

function M.map_new_file(arg)
  local base = arg
  if not base or base == '' then
    local cur = current_map_path()
    if cur then base = util.dirname(cur) .. '/' else
      return util.notify('WC3: open a map file (wc3map://) or pass a full map-inner path.')
    end
  end
  vim.ui.input({ prompt = 'New map file path: ', default = base }, function(p)
    if not p or p == '' then return end
    local flags = protocol.FS_FLAG.CREATE
    fs_map(protocol.FS_OP.WRITE, p, '', flags, '', function(ans, err)
      if err then return util.error('WC3: ' .. tostring(err)) end
      if ans and ans.error and ans.error ~= 0 then
        return util.error('WC3: cannot create file (fs error ' .. tostring(ans.error) .. '): ' .. p)
      end
      vim.cmd.edit(vim.fn.fnameescape(util.uri_of(p)))
      util.info('WC3: created ' .. p)
    end)
  end)
end

function M.map_rename_file(arg)
  local cur = current_map_path()
  local from = (arg and arg ~= '') and arg or cur
  if not from then return util.notify('WC3: open a map file first.') end
  vim.ui.input({ prompt = 'Rename map file to: ', default = from }, function(to)
    if not to or to == '' or to == from then return end
    fs_map(protocol.FS_OP.RENAME, from, to, protocol.FS_FLAG.OVERWRITE, '', function(ans, err)
      if err then return util.error('WC3: ' .. tostring(err)) end
      if ans and ans.error and ans.error ~= 0 then
        return util.error('WC3: cannot rename (fs error ' .. tostring(ans.error) .. '): ' .. from)
      end
      local old_name = vim.api.nvim_buf_get_name(0)
      local _, old_path = util.id_and_path(old_name)
      if old_path == from then
        vim.cmd.edit(vim.fn.fnameescape(util.uri_of(to)))
        pcall(vim.cmd.bwipeout, vim.fn.fnameescape(old_name))
      end
      util.info('WC3: renamed to ' .. to)
    end)
  end)
end

function M.map_delete_file(arg)
  local cur = current_map_path()
  local target = (arg and arg ~= '') and arg or cur
  if not target then return util.notify('WC3: open a map file first.') end
  pick.select({ 'Delete', 'Cancel' }, { prompt = 'Delete map file ' .. target .. '?' }, function(choice)
    if choice ~= 'Delete' then return end
    fs_map(protocol.FS_OP.DELETE, target, '', 0, '', function(ans, err)
      if err then return util.error('WC3: ' .. tostring(err)) end
      if ans and ans.error and ans.error ~= 0 then
        return util.error('WC3: cannot delete (fs error ' .. tostring(ans.error) .. '): ' .. target)
      end
      local name = vim.api.nvim_buf_get_name(0)
      local _, path = util.id_and_path(name)
      if path == target then pcall(vim.cmd.bwipeout) end
      util.info('WC3: deleted ' .. target)
    end)
  end)
end

function M.map_import_file(arg)
  local cur = current_map_path()
  local map = cur and util.map_of(cur) or nil
  if not map then
    return util.notify('WC3: open a file inside a map first.')
  end
  local function do_import(src)
    if not src or src == '' then return end
    src = vim.fn.expand(src)
    local data = util.read_file(src)
    if data == nil then return util.error('WC3: cannot read ' .. src) end
    local default = map .. '/' .. util.basename(src)
    vim.ui.input({ prompt = 'Import into map as: ', default = default }, function(dest)
      if not dest or dest == '' then return end
      local flags = protocol.FS_FLAG.CREATE + protocol.FS_FLAG.OVERWRITE
      fs_map(protocol.FS_OP.WRITE, dest, '', flags, data, function(ans, err)
        if err then return util.error('WC3: ' .. tostring(err)) end
        if ans and ans.error and ans.error ~= 0 then
          return util.error('WC3: cannot import (fs error ' .. tostring(ans.error) .. '): ' .. dest)
        end
        util.info('WC3: imported ' .. util.basename(src) .. ' -> ' .. dest)
        vim.cmd.edit(vim.fn.fnameescape(util.uri_of(dest)))
      end)
    end)
  end
  if arg and arg ~= '' then return do_import(arg) end
  vim.ui.input({ prompt = 'Local file to import: ', completion = 'file' }, do_import)
end

-- Placed things pickers (delegate; placement.lua).
function M.units(args) return require('neowar.placement').units(args) end
function M.doodads(args) return require('neowar.placement').doodads(args) end

-- AngelScript includes and API catalog (delegate).
function M.as_includes(args) return require('neowar.asincludes').open(args) end
function M.as_api(args) return require('neowar.asapi').open(args) end

-- UjAPI status/install (delegate; ujapi.lua).
function M.ujapi(args) return require('neowar.ujapi').status_command(args) end
function M.ujapi_install(args) return require('neowar.ujapi').install_command(args) end

-- Asset audit (delegate; audit.lua).
function M.missing_assets(args) return require('neowar.audit').missing_assets(args) end
function M.asset_audit(args) return require('neowar.audit').missing_assets(args) end
function M.preflight(args) return require('neowar.preflight').run(args) end

-- Map images and derived files (delegate; mapimages.lua).
function M.map_image(args) return require('neowar.mapimages').map_image(args) end
function M.map_derive(args) return require('neowar.mapimages').map_derive(args) end
function M.image_edit(args) return require('neowar.imageedit').open(args) end
function M.icon_sets(args) return require('neowar.icons').icon_sets(args) end
function M.icon_preview(args) return require('neowar.icons').icon_preview(args) end

-- Editor catalogs (delegate; catalog.lua).
function M.trigger_functions(args) return require('neowar.catalog').trigger_functions(args) end
function M.trigger_types(args) return require('neowar.catalog').trigger_types(args) end
function M.natives(args) return require('neowar.catalog').natives(args) end

-- Map metadata pickers (delegate; mapmeta.lua).
function M.regions(args) return require('neowar.mapmeta').regions(args) end
function M.cameras(args) return require('neowar.mapmeta').cameras(args) end
function M.sounds(args) return require('neowar.mapmeta').sounds(args) end
function M.imports(args) return require('neowar.mapmeta').imports(args) end
function M.minimap_icons(args) return require('neowar.mapmeta').minimap_icons(args) end

-- Object browser + rawcode info (delegate; objbrowser.lua).
function M.object_browser(arg) require('neowar.objbrowser').open(arg) end
function M.object_diff(args) return require('neowar.objtools').diff(args) end
function M.object_find(args) return require('neowar.objtools').find(args) end
function M.object_info(rawcodes)
  if not rawcodes or #rawcodes == 0 then
    local r = rawcode_under_cursor()
    if r then rawcodes = { r }
    else return util.notify('WC3: give rawcode(s) or place cursor on one.') end
  end
  require('neowar.objbrowser').info(rawcodes)
end
function M.object_new(arg) require('neowar.objbrowser').new(arg) end
function M.object_standards(kind) require('neowar.objbrowser').standards(kind) end
function M.object_editor(arg, code)
  if (not code or code == '') then
    code = rawcode_under_cursor()
  end
  require('neowar.objeditor').open(arg, code)
end

function M.object_delete(code)
  local ctx, err = current_object_section(code ~= '' and code or nil)
  if not ctx then return util.notify('WC3: ' .. err) end
  pick.select({ 'Delete', 'Cancel' }, { prompt = 'Delete object [' .. ctx.code .. '] from ' .. util.basename(ctx.path) .. '?' }, function(choice)
    if choice ~= 'Delete' then return end
    local s = ctx.section
    vim.api.nvim_buf_set_lines(ctx.buf, s.start - 1, s.stop, false, {})
    util.info('WC3: deleted object [' .. ctx.code .. ']')
  end)
end

function M.object_duplicate(code)
  local ctx, err = current_object_section(code ~= '' and code or nil)
  if not ctx then return util.notify('WC3: ' .. err) end
  vim.ui.input({ prompt = 'Duplicate [' .. ctx.code .. '] as rawcode: ' }, function(newcode)
    if not newcode or newcode == '' then return end
    if not newcode:match('^[%w][%w][%w][%w]$') then
      return util.error('WC3: rawcode must be exactly 4 chars')
    end
    if current_object_section(newcode) then
      return util.error('WC3: object [' .. newcode .. '] already exists in this file')
    end
    local s = ctx.section
    local chunk = {}
    for i = s.start, s.stop do chunk[#chunk + 1] = ctx.lines[i] end
    if #chunk == 0 then return util.error('WC3: empty object section') end
    chunk[1] = '[' .. newcode .. ']'
    -- keep _parent if present; insert after section
    local insert_at = s.stop
    local out = { '' }
    for _, l in ipairs(chunk) do out[#out + 1] = l end
    vim.api.nvim_buf_set_lines(ctx.buf, insert_at, insert_at, false, out)
    util.info('WC3: duplicated [' .. ctx.code .. '] -> [' .. newcode .. ']')
  end)
end
function M.object_rename(code)
  local ctx, err = current_object_section(code ~= '' and code or nil)
  if not ctx then return util.notify('WC3: ' .. err) end
  vim.ui.input({ prompt = 'Rename [' .. ctx.code .. '] to rawcode: ', default = ctx.code }, function(newcode)
    if not newcode or newcode == '' or newcode == ctx.code then return end
    if not newcode:match('^[%w][%w][%w][%w]$') then
      return util.error('WC3: rawcode must be exactly 4 chars')
    end
    local other = current_object_section(newcode)
    if other then return util.error('WC3: object [' .. newcode .. '] already exists in this file') end
    local s = ctx.section
    vim.api.nvim_buf_set_lines(ctx.buf, s.start - 1, s.start, false, { '[' .. newcode .. ']' })
    util.info('WC3: renamed object [' .. ctx.code .. '] -> [' .. newcode .. ']')
  end)
end
M._object_clipboard = nil

local function project_root_for_current()
  local p = project.manifest_of(nil)
  if not p then return nil end
  return util.dirname(p)
end

local function grep_rawcode(root, code)
  local cmd = { 'rg', '--vimgrep', '--no-heading', '-S', '-g', '!*.w3x', '-g', '!*.w3m', '-g', '!*.w3n', code, root }
  local out = vim.system(cmd, { text = true }):wait()
  if out.code ~= 0 and out.code ~= 1 then
    -- fallback to grep
    local out2 = vim.system({ 'grep', '-RIn', '--exclude-dir=.git', code, root }, { text = true }):wait()
    return out2.stdout or ''
  end
  return out.stdout or ''
end

function M.object_refs(code)
  local c = (code and code ~= '') and code or rawcode_under_cursor()
  if not c or c == '' then return util.notify('WC3: give rawcode or place cursor on one.') end
  local root = project_root_for_current() or vim.uv.cwd()
  local out = grep_rawcode(root, c)
  local items = {}
  for _, line in ipairs(vim.split(out, '\n', { plain = true })) do
    local file, lnum, col, text = line:match('^(.-):(%d+):(%d+):(.*)$')
    if file then
      items[#items + 1] = { filename = file, lnum = tonumber(lnum), col = tonumber(col), text = text }
    else
      local f2, l2, t2 = line:match('^(.-):(%d+):(.*)$')
      if f2 then items[#items + 1] = { filename = f2, lnum = tonumber(l2), col = 1, text = t2 } end
    end
  end
  vim.fn.setqflist({}, ' ', { title = 'WC3 refs ' .. c, items = items })
  if #items == 0 then
    util.info('WC3: no references found for ' .. c)
  else
    util.info('WC3: ' .. #items .. ' reference(s) for ' .. c .. ' (quickfix)')
    vim.cmd('copen')
  end
end

function M.object_rename_refs(old, new)
  local o = (old and old ~= '') and old or rawcode_under_cursor()
  if not o or o == '' then return util.notify('WC3: give old rawcode or place cursor on one.') end
  local n = new
  local function do_replace(newcode)
    if not newcode or newcode == '' or newcode == o then return end
    if not newcode:match('^[%w][%w][%w][%w]$') then
      return util.error('WC3: rawcode must be exactly 4 chars')
    end
    local root = project_root_for_current() or vim.uv.cwd()
    local out = grep_rawcode(root, o)
    local files = {}
    for _, line in ipairs(vim.split(out, '\n', { plain = true })) do
      local file = line:match('^(.-):%d+:%d+:') or line:match('^(.-):%d+:')
      if file and file ~= '' then files[file] = true end
    end
    local list = vim.tbl_keys(files)
    table.sort(list)
    if #list == 0 then return util.info('WC3: no references found for ' .. o) end
    pick.select({ 'Replace', 'Cancel' }, { prompt = ('Replace %s -> %s in %d file(s)?'):format(o, newcode, #list) }, function(choice)
      if choice ~= 'Replace' then return end
      local changed = 0
      for _, file in ipairs(list) do
        local data = util.read_file(file)
        if data and data:find(o, 1, true) then
          local rep = data:gsub(vim.pesc(o), newcode)
          if rep ~= data then
            local ok = util.write_file(file, rep)
            if ok then changed = changed + 1 end
          end
        end
      end
      util.info(('WC3: renamed %s -> %s in %d file(s)'):format(o, newcode, changed))
      M.object_refs(newcode)
    end)
  end
  if n and n ~= '' then return do_replace(n) end
  vim.ui.input({ prompt = 'Rename rawcode refs ' .. o .. ' -> ', default = o }, do_replace)
end


function M.object_copy(code)
  local ctx, err = current_object_section(code ~= '' and code or nil)
  if not ctx then return util.notify('WC3: ' .. err) end
  local s = ctx.section
  local chunk = {}
  for i = s.start, s.stop do chunk[#chunk + 1] = ctx.lines[i] end
  M._object_clipboard = { code = ctx.code, lines = chunk, ext = util.ext_of(ctx.path) }
  util.info('WC3: copied object [' .. ctx.code .. ']')
end

function M.object_paste(code)
  local clip = M._object_clipboard
  if not clip or not clip.lines or #clip.lines == 0 then
    return util.notify('WC3: no copied object (use :Wc3ObjectCopy first).')
  end
  local buf = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  local _, path = util.id_and_path(name)
  local ext = util.ext_of(path)
  if not ext:match('^w3%w$') then
    return util.notify('WC3: open an object file (.w3a/.w3u/...) first.')
  end
  local target = code
  local function insert(newcode)
    if not newcode:match('^[%w][%w][%w][%w]$') then
      return util.error('WC3: rawcode must be exactly 4 chars')
    end
    local existing = current_object_section(newcode)
    if existing then return util.error('WC3: object [' .. newcode .. '] already exists in this file') end
    local lines = vim.deepcopy(clip.lines)
    lines[1] = '[' .. newcode .. ']'
    local out = { '' }
    for _, l in ipairs(lines) do out[#out + 1] = l end
    local last = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_buf_set_lines(buf, last, last, false, out)
    util.info('WC3: pasted object as [' .. newcode .. ']')
  end
  if target and target ~= '' then return insert(target) end
  vim.ui.input({ prompt = 'Paste object as rawcode: ', default = clip.code }, function(newcode)
    if not newcode or newcode == '' then return end
    insert(newcode)
  end)
end


-- Phase-2 buffer editors (delegates; implementations in their modules).

function M.trigger_view(arg) require('neowar.triggers').open(arg) end
function M.slk_table(arg) require('neowar.slk').open(arg) end
function M.storage(arg) require('neowar.storage').open(arg) end
function M.extract_triggers(arg) require('neowar.extract').extract(arg) end
function M.custom_piece(arg) require('neowar.triggers').open_piece_command(arg) end
function M.convert_custom_text() require('neowar.triggers').convert_custom_command() end
function M.ai_editor(arg) require('neowar.ai').open(arg) end
function M.ai_script() require('neowar.ai').script() end

-- Quick fixes for AS/Zinc/Lua (implementation in `quickfix.lua`).
function M.quickfix(opts) require('neowar.quickfix').open(opts) end

-- Refactorings and block auto-closing (implementation in `refactor.lua`).

function M.refactor_move(opts) require('neowar.refactor').move_to_file(opts) end
function M.refactor_extract_function(opts) require('neowar.refactor').extract_function(opts) end
function M.refactor_extract_local(opts) require('neowar.refactor').extract_local(opts) end
function M.refactor_inline(opts) require('neowar.refactor').inline(opts) end

-- Screen transitions and the CLI-only modes (implementations in their modules).

function M.transitions(opts) require('neowar.transitions').open(opts) end
function M.transitions_last(opts) require('neowar.transitions').last(opts) end
function M.game_check(args) require('neowar.cli').game_check(args) end
function M.angelscript(arg) require('neowar.cli').angelscript(arg) end
function M.check_we(args) require('neowar.cli').check_we(args) end
function M.assets(arg) require('neowar.cli').assets(arg) end
function M.asset_add(args) require('neowar.cli').asset_add(args) end
function M.mcp_install(args) require('neowar.cli').mcp_install(args) end
function M.tool(args) require('neowar.cli').tool(args) end
function M.run(args) require('neowar.cli').run(args) end

M._views = {}

return M
