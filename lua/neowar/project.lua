-- A project (`wc3.bni`) as the plugin asks about it: the one place
-- that finds a manifest, saves a project's files before something
-- reads the disk, runs `wc3` once for an answer, and chooses the
-- game's folder. A port of the `project.js` / `project-settings.js`
-- helpers of the VS Code extension.

local util = require('neowar.util')
local manifest = require('neowar.manifest')

local pick = require('neowar.pick')

local M = {}

M.MANIFEST = 'wc3.bni'

--- The manifest of a file or folder (its path), or the current
--- buffer's, or nil.
function M.manifest_of(start)
  if start == nil or start == '' then
    local buf = vim.api.nvim_get_current_buf()
    local name = vim.api.nvim_buf_get_name(buf)
    if name == '' then return nil end
    local _, path = util.id_and_path(name)
    if path == '' then return nil end
    start = path
  end
  return util.manifest_of(start)
end

--- The workspace's manifests under `root` (default cwd), at most
--- `most`. Hidden folders are skipped by the finder.
function M.manifests(root, most)
  root = root or vim.uv.cwd()
  local found = vim.fs.find('wc3.bni', {
    path = root,
    upward = false,
    limit = most or math.huge,
    type = 'file',
  })
  return found
end

--- Pick a project's manifest: `arg` (a file/folder/manifest path) wins;
--- else the current buffer's project; else a pick over the workspace's.
--- `prompt` titles the pick. Returns the manifest path or nil.
function M.pick_manifest(arg, prompt, cb)
  if arg and arg ~= '' then
    local found = M.manifest_of(arg) or (arg:match('wc3%.bni$') and arg or nil)
    if found then return cb(found) end
  end
  local here = M.manifest_of(nil)
  if here then return cb(here) end
  local all = M.manifests(nil, 50)
  if #all == 0 then
    util.notify('no wc3.bni in the workspace or above the active file', vim.log.levels.WARN)
    return cb(nil)
  end
  if #all == 1 then return cb(all[1]) end
  pick.select(all, {
    prompt = prompt or 'Which project?',
    preview = function(path)
      local text = util.read_file(path) or ''
      local lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
      if #lines > 300 then
        local keep = vim.list_slice(lines, 1, 300)
        keep[#keep + 1] = ('… (%d more lines)'):format(#lines - 300)
        lines = keep
      end
      return lines
    end,
    preview_title = 'wc3.bni',
  }, function(picked)
    cb(picked)
  end)
end

--- A path as `wc3.bni` in `project` writes it: relative when inside,
--- absolute when outside (unless `up` to allow `../`).
function M.relative(project, file, up)
  -- Plain component-wise relative computation:
  local function parts(p)
    local out = {}
    for part in p:gmatch('[^/]+') do out[#out + 1] = part end
    return out
  end
  local a, b = parts(project), parts(file)
  local i = 1
  while a[i] and b[i] and a[i] == b[i] do i = i + 1 end
  local ups = {}
  for _ = i, #a do ups[#ups + 1] = '..' end
  if #ups > 0 and not up then return file end
  for j = i, #b do ups[#ups + 1] = b[j] end
  if #ups == 0 then return '.' end
  return table.concat(ups, '/')
end

--- Save every dirty file buffer under `root` (a build/Test Map reads
--- the disk). Synchronous writes of loaded buffers only.
function M.save_files(root)
  if not root then return end
  local prefix = root:gsub('/$', '') .. '/'
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[buf].modified and vim.api.nvim_buf_is_loaded(buf) then
      local name = vim.api.nvim_buf_get_name(buf)
      local id, path = util.id_and_path(name)
      _ = id
      if path ~= '' and (path == root or path:sub(1, #prefix) == prefix) then
        -- wc3obj buffers write through their BufWriteCmd (conversion);
        -- plain file buffers write directly.
        pcall(vim.api.nvim_buf_call, buf, function()
          vim.cmd.write()
        end)
      end
    end
  end
end

--- UjAPI folder for `[test] ujapi=1` / AngelScript maps: `$WC3_UJAPI`,
--- `<plugin>/ujapi` (beside `bin/`, as the VS Code extension ships it),
--- else `~/.wc3/ujapi` (`wc3 install`'s copy). `{WC3_UJAPI = dir}` or nil.
function M.ujapi_env()
  local dirs = {}
  local function add(d)
    if type(d) == 'string' and d ~= '' then dirs[#dirs + 1] = d end
  end
  add(vim.env.WC3_UJAPI)
  local ok, server = pcall(require, 'neowar.server')
  if ok and server.plugin_root then add(util.join(server.plugin_root(), 'ujapi')) end
  if vim.env.HOME and vim.env.HOME ~= '' then
    add(util.join(vim.env.HOME, '.wc3', 'ujapi'))
  end
  for _, d in ipairs(dirs) do
    if vim.uv.fs_stat(util.join(d, 'UjAPI.dll')) then
      return { WC3_UJAPI = d }
    end
  end
  return nil
end

local function cli_env(extra)
  local env = M.ujapi_env()
  if extra and next(extra) ~= nil then
    env = vim.tbl_extend('force', env or {}, extra)
  end
  return env ~= nil and next(env) ~= nil and env or nil
end

M.LOCAL = 'wc3.local.bni'

--- A settings file's text: the loaded buffer (saved or not), else disk.
function M.text_of(path)
  local buf = vim.fn.bufnr(path)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  end
  return util.read_file(path) or ''
end

--- The project's settings as they're in force (wc3.bni with the
--- sections of wc3.local.bni replacing its own).
function M.settings_text(manifest_path)
  local root = util.dirname(manifest_path)
  return manifest.in_force(M.text_of(manifest_path), M.text_of(util.join(root, M.LOCAL)))
end

--- The file a setting of `section` is written in: wc3.local.bni when
--- it has that section, else wc3.bni.
function M.file_for(manifest_path, section)
  local local_path = util.join(util.dirname(manifest_path), M.LOCAL)
  if manifest.section_of(M.text_of(local_path), section, 0) then
    return local_path
  end
  return manifest_path
end

--- Put `text` into `path`'s loaded buffer, if any (keeping the cursor's
--- line as far as it can), else leave it to the caller to write.
function M.set_buffer_text(path, text)
  local buf = vim.fn.bufnr(path)
  if buf == -1 or not vim.api.nvim_buf_is_loaded(buf) then return false end
  local before = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  if before == text then
    vim.bo[buf].modified = false
    return true
  end
  local diff = manifest.line_diff(before, text)
  vim.api.nvim_buf_set_lines(buf, diff.start, diff.end_, false, diff.lines)
  vim.bo[buf].modified = false
  return true
end

--- Write `text` straight to a settings file (making parent folders),
--- updating its loaded buffer too. True, or nil + error.
function M.write_settings(path, text)
  local ok, err = util.write_file(path, text)
  if not ok then return nil, err end
  M.set_buffer_text(path, text)
  return true
end

--- Run the `wc3` CLI to its end. `cb({code=integer, out=string, err=string})`
--- (code -1: it didn't start). `opts`: {cwd, input, bin, env, on_out, on_err}.
function M.run_wc3(args, opts, cb)
  opts = opts or {}
  local bin = opts.bin
  if not bin then
    local server = require('neowar.server')
    bin = server.find_cli()
  end
  if not bin then
    return cb({ code = -1, out = '', err = 'no wc3 CLI binary (see :Wc3BuildServer)' })
  end
  vim.system(vim.list_extend({ bin }, args), {
    cwd = opts.cwd,
    stdin = opts.input,
    text = true,
    env = cli_env(opts.env),
  }, function(result)
    vim.schedule(function()
      cb({
        code = result.code,
        out = result.stdout or '',
        err = result.stderr or '',
      })
      if opts.on_out then opts.on_out(result.stdout or '') end
      if opts.on_err then opts.on_err(result.stderr or '') end
    end)
  end)
  return bin
end

--- Like `run_wc3`, synchronous (`vim.system():wait`): for completion and
--- other main-loop helpers that cannot wait on a callback.
function M.run_wc3_sync(args, opts)
  opts = opts or {}
  local bin = opts.bin
  if not bin then
    local server = require('neowar.server')
    bin = server.find_cli()
  end
  if not bin then
    return { code = -1, out = '', err = 'no wc3 CLI binary (see :Wc3BuildServer)' }
  end
  local ok, res = pcall(function()
    return vim.system(vim.list_extend({ bin }, args), {
      cwd = opts.cwd,
      stdin = opts.input,
      text = true,
      env = cli_env(opts.env),
    }):wait(opts.timeout or 10000)
  end)
  if not ok or type(res) ~= 'table' then
    return { code = -1, out = '', err = tostring(res) }
  end
  return { code = res.code or -1, out = res.stdout or '', err = res.stderr or '' }
end

--- `wc3 settings` of `root` for the manifest text `text`:
--- `cb({sections=, test=, full=} | nil, error)`.
function M.settings_of(root, text, cb)
  M.run_wc3({ 'settings', '--project', root, '-' }, { cwd = root, input = text }, function(r)
    if r.code ~= 0 and r.out == '' then
      return cb(nil, ('wc3 settings (%s): %s'):format(r.code, (r.err:gsub('%s+$', ''))))
    end
    local ok, decoded = pcall(vim.json.decode, r.out)
    if not ok then
      return cb(nil, ('wc3 settings (%s): %s'):format(r.code, (r.err:gsub('%s+$', '') or r.out)))
    end
    -- JSON null decodes to vim.NIL (truthy userdata): normalize the
    -- test section's nullable fields or `not test.game` never fires
    -- for a folder settings did not recognise.
    if type(decoded) == 'table' and type(decoded.test) == 'table' then
      for k, v in pairs(decoded.test) do
        if v == vim.NIL then decoded.test[k] = nil end
      end
    end
    cb(decoded, nil)
  end)
end

--- Is `dir` a game's folder? (`util.is_game_dir`).

--- The game's folder chosen for the project of `manifest_path`:
--- asked as a path (input), checked by `wc3 settings` exactly as the
--- extension checks it (Warcraft III 1.26a or Reforged), and written
--- into `wc3.bni` only when it is one (`[project] game=` when the
--- project has none, else `[test] game=`), then saved.
--- `cb(written_boolean)`.
function M.choose_game(manifest_path, cb)
  local root = util.dirname(manifest_path)
  local function write(picked)
    local doc_text
    local buf = vim.fn.bufnr(manifest_path)
    if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
      doc_text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
    else
      doc_text = util.read_file(manifest_path) or ''
    end
    local v = manifest.value(M.relative(root, picked))
    local after
    if #manifest.get(doc_text, 'project', 'game') > 0 then
      after = manifest.set(doc_text, 'test', 'game', { v })
    else
      after = manifest.set(doc_text, 'project', 'game', { v })
    end
    -- Write into the document (opened if needed) and save.
    local target_buf = buf
    if target_buf == -1 or not vim.api.nvim_buf_is_loaded(target_buf) then
      vim.cmd.edit(vim.fn.fnameescape(manifest_path))
      target_buf = vim.api.nvim_get_current_buf()
    end
    local diff = manifest.line_diff(doc_text, after)
    vim.api.nvim_buf_set_lines(target_buf, diff.start,
      diff.end_ + (diff.end_ == diff.start and 0 or 0), false, diff.lines)
    vim.bo[target_buf].modified = true
    pcall(vim.api.nvim_buf_call, target_buf, function() vim.cmd.write() end)
    cb(true)
  end
  require('neowar.game').pick({
    prompt = "The game the project is for (its files are under the map's)",
  }, function(picked, cancelled)
    if cancelled or not picked then return cb(false) end
    write(picked)
  end)
end

return M
