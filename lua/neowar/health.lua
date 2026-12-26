-- `:checkhealth neowar`

local M = {}

function M.check()
  local server = require('neowar.server')
  local util = require('neowar.util')
  vim.health.start('neowar')

  local bin, reason = server.find_bin()
  if bin then
    vim.health.ok(('wc3 server binary: %s (%s)'):format(bin.path, bin.mode))
  else
    vim.health.error('no wc3 server binary: ' .. (reason or ''),
      { 'Set neowar bin in setup(), $WC3_BIN, or :Wc3BuildServer (needs cargo + cmake)' })
  end

  local cli, cli_reason = server.find_cli()
  if cli then
    vim.health.ok('wc3 CLI binary: ' .. cli)
    local out = vim.fn.system({ cli, 'version' })
    if vim.v.shell_error == 0 then
      vim.health.info(out:gsub('%s+$', ''))
    else
      vim.health.warn('`wc3 version` failed: ' .. (out:gsub('%s+$', '')))
    end
  else
    vim.health.warn('no full wc3 CLI (build/test need it): ' .. (cli_reason or ''),
      { 'Run :Wc3BuildServer, needs cargo + cmake' })
  end

  if vim.fn.executable('xxd') == 1 then
    vim.health.ok('xxd (for :Wc3Hex)')
  else
    vim.health.warn(':Wc3Hex needs xxd')
  end

  if vim.fn.executable('curl') == 1 then
    vim.health.ok('curl (for warraft.org declarations)')
  else
    vim.health.warn('curl not found: declaration docs on hover unavailable')
  end

  local runner = vim.env.WC3_RUN
  if not runner or runner == '' then runner = vim.fn.exepath('wc3-run') end
  if (not runner or runner == '') then
    local mac = vim.fn.expand('~/Library/Application Support/wc3/wc3-run')
    if vim.uv.fs_stat(mac) then runner = mac end
  end
  if runner and runner ~= '' then
    vim.health.ok('wc3-run (for :Wc3TestMap): ' .. runner)
  else
    vim.health.warn('wc3-run not found (:Wc3TestMap needs it on Linux/macOS)',
      { 'Set $WC3_RUN or put wc3-run on PATH' })
  end

  local manifest_path = util.manifest_of(vim.uv.cwd())
  if manifest_path then
    local text = util.read_file(manifest_path) or ''
    local games = require('neowar.manifest').get(text, 'project', 'game')
    local names = {}
    for _, raw in ipairs(games) do
      local g = require('neowar.manifest').unvalue(raw)
      local resolved = g
      if g:sub(1, 1) ~= '/' and not g:match('^%a:') then
        resolved = util.join(util.dirname(manifest_path), g)
      end
      names[#names + 1] = resolved .. (util.is_game_dir(resolved) and ' (a game folder)' or ' (NOT a game folder)')
    end
    vim.health.info('project of cwd: ' .. manifest_path)
    if #names > 0 then
      for _, n in ipairs(names) do vim.health.info('  game=' .. n) end
    else
      vim.health.warn('  no [project] game= (name checks need the game\'s files)',
        { ':Wc3ChooseGame' })
    end
  else
    vim.health.info('no wc3.bni above the cwd (files outside a project use defaults)')
  end

  local uj = require('neowar.ujapi').inspect(manifest_path)
  if uj.found then
    vim.health.ok('UjAPI folder: ' .. uj.found .. ' (' .. tostring(uj.source) .. ')')
    for _, f in ipairs(uj.files or {}) do
      if f.present then
        vim.health.ok('  ' .. f.name)
      else
        vim.health.warn('  ' .. f.name .. ' missing in ' .. uj.found)
      end
    end
  else
    vim.health.warn('no UjAPI folder found (needed for [test] ujapi=1 and AngelScript maps)',
      { 'Put UjAPI.dll, UjAPI.mpq and Modules/AngelScript.dll in <plugin>/ujapi, ~/.wc3/ujapi or set config.ujapi / $WC3_UJAPI' })
  end
  for _, w in ipairs(uj.warnings or {}) do vim.health.warn(w) end

  if server.is_running() then
    vim.health.ok('wc3 server is running')
  else
    vim.health.info('wc3 server not started yet (starts on the first supported buffer)')
  end
end

return M
