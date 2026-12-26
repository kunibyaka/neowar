-- Extract Triggers (`:Wc3ExtractTriggers`): a map's `war3map.wtg`
-- taken out into the project's code — `triggers/` beside `wc3.bni`,
-- with its own `[code] sources=` added when no mask covers it; the
-- map's `war3map.wtg`/`.wct` moved away (trash). As JASS (default,
-- each trigger a `.j` as a build makes it) or as `.trg` files. A port
-- of `registerTriggerExtract` in the extension; the server splits the
-- text (`QUERY.TRIGGER_EXTRACT`, unsaved edits counted).

local util = require('neowar.util')
local server = require('neowar.server')
local protocol = require('neowar.protocol')
local manifest = require('neowar.manifest')
local project = require('neowar.project')

local pick = require('neowar.pick')

local M = {}

--- The folder a sources mask starts at (its part before the first
--- wildcard component), absolute under `root`.
local function mask_base(root, raw)
  local f = manifest.unvalue(raw)
  local cut = f:find('[*?]')
  if cut then
    -- back to the last separator before the first wildcard
    local head = f:sub(1, cut - 1)
    f = head:match('^(.*)[/\\]') or '.'
  end
  f = f:gsub('[/\\]+$', '')
  if f == '' or f == '.' then return root end
  if f:sub(1, 1) == '/' or f:match('^%a:') then return f end
  return util.join(root, f)
end

local function plan_for(wtg_path)
  local st = vim.uv.fs_stat(wtg_path)
  local on_disk = st ~= nil and st.type == 'file'
  local manifest_path = on_disk and project.manifest_of(wtg_path) or nil
  local plan = {
    wtg = wtg_path,
    wct = util.join(util.dirname(wtg_path), 'war3map.wct'),
    manifest = manifest_path,
    to = nil,
    why = nil,
    add = false,
  }
  plan.wct_there = on_disk and vim.uv.fs_stat(plan.wct) ~= nil
  if not on_disk or util.map_of(wtg_path) then
    plan.why = util.basename(wtg_path)
      .. " is inside a map archive: triggers are taken out of a map's folder (a root of files)."
    return plan
  end
  if not manifest_path then
    plan.why = "No wc3.bni above the map: the triggers go into a project's code."
    return plan
  end
  local root = util.dirname(manifest_path)
  plan.to = util.join(root, 'triggers')
  plan.raws = manifest.get(util.read_file(manifest_path) or '', 'code', 'sources')
  plan.add = true
  for _, raw in ipairs(plan.raws) do
    local base = mask_base(root, raw)
    if plan.to == base or plan.to:sub(1, #base + 1) == base .. '/' then
      plan.add = false
      break
    end
  end
  local to_st = vim.uv.fs_stat(plan.to)
  if to_st then
    if to_st.type ~= 'directory' then
      plan.why = 'triggers is not a folder: triggers are extracted only into an empty folder.'
    else
      local handle = vim.uv.fs_scandir(plan.to)
      local non_empty = false
      if handle then
        while true do
          local name = vim.uv.fs_scandir_next(handle)
          if not name then break end
          if name ~= '.DS_Store' then non_empty = true break end
        end
      end
      if non_empty then
        plan.why = 'triggers/ is not empty: triggers are extracted only into an empty folder.'
      end
    end
  end
  return plan
end

local function trash(path)
  if vim.fn.executable('gio') == 1 then
    local out = vim.system({ 'gio', 'trash', path }, { text = true }):wait()
    if out.code == 0 then return true end
  end
  local dest = path .. '.extracted-away'
  local ok = os.rename(path, dest)
  if ok then
    util.info('WC3: moved aside to ' .. dest .. ' (no trash tool found)')
    return true
  end
  return false
end

local function close_buffers_for(paths)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buf)
    local _, p = util.id_and_path(name)
    for _, gone in ipairs(paths) do
      if p == gone then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
  end
end

local function write_manifest_sources(manifest_path, raws)
  local buf = util.buf_for_file(manifest_path)
  local text
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  else
    text = util.read_file(manifest_path) or ''
  end
  local new_raws = vim.list_extend(vim.deepcopy(raws), { manifest.value('triggers') })
  local after = manifest.set(text, 'code', 'sources', new_raws)
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    local diff = manifest.line_diff(text, after)
    vim.api.nvim_buf_set_lines(buf, diff.start, diff.end_, false, diff.lines)
    vim.bo[buf].modified = true
    pcall(vim.api.nvim_buf_call, buf, function() vim.cmd.write() end)
  else
    util.write_file(manifest_path, after)
  end
end

--- Extract the triggers of `arg` (a .wtg path; default current buffer).
function M.extract(arg)
  local wtg_path = arg and arg.path ~= '' and vim.fn.expand(arg.path) or nil
  local src_buf = nil
  if not wtg_path then
    local name = vim.api.nvim_buf_get_name(0)
    local _, p = util.id_and_path(name)
    if p ~= '' and util.ext_of(p) == 'wtg' then
      wtg_path = p
      src_buf = vim.api.nvim_get_current_buf()
    end
  end
  if not wtg_path then
    return util.notify('WC3: open the triggers (war3map.wtg) first.', vim.log.levels.WARN)
  end
  -- The text form's buffer (unsaved edits count).
  local obj_name = 'wc3obj://' .. wtg_path
  src_buf = src_buf or vim.fn.bufnr(obj_name)
  if src_buf == -1 or not vim.api.nvim_buf_is_loaded(src_buf) then
    vim.cmd('split')
    vim.cmd.edit('wc3obj://' .. wtg_path)
    src_buf = vim.api.nvim_get_current_buf()
  end

  local plan = plan_for(wtg_path)
  local root = plan.manifest and util.dirname(plan.manifest) or nil
  local rel = function(f)
    return root and project.relative(root, f, true) or f
  end
  local lines = {
    'Extract Triggers',
    '',
    'The triggers go into the project\'s code, a folder of its own:',
    '  ' .. (plan.to and rel(plan.to) or '—'),
    '',
  }
  if plan.add then
    lines[#lines + 1] = 'sources=triggers is added under [code] in wc3.bni: the folder is the project\'s code.'
    lines[#lines + 1] = ''
  end
  lines[#lines + 1] = 'These map files are moved away (trash): the project\'s files stand for them, and a build makes the map of those.'
  lines[#lines + 1] = '  ' .. rel(plan.wtg)
  if plan.wct_there then lines[#lines + 1] = '  ' .. rel(plan.wct) end
  if plan.why then
    lines[#lines + 1] = ''
    lines[#lines + 1] = plan.why
  end
  util.float(lines, { title = 'WC3: Extract Triggers' })

  local choices = { 'Convert to JASS', 'Extract as .trg files' }
  if not plan.why then choices[#choices + 1] = 'Cancel' end
  pick.select(choices, {
    prompt = 'Extract Triggers:',
    preview = function(choice)
      local lines = { choice, '' }
      if choice == 'Convert to JASS' then
        lines[#lines + 1] = 'Each trigger becomes a .j file, as a build makes it, in '
          .. (plan.to and rel(plan.to) or '—') .. '.'
      elseif choice == 'Extract as .trg files' then
        lines[#lines + 1] = 'Each trigger becomes a .trg file (the editor\'s phrases) in '
          .. (plan.to and rel(plan.to) or '—') .. '.'
      else
        lines[#lines + 1] = 'Leave the map and the project as they are.'
      end
      if not plan.why then
        lines[#lines + 1] = ''
        lines[#lines + 1] = 'Moved away (trash): ' .. rel(plan.wtg)
          .. (plan.wct_there and (', ' .. rel(plan.wct)) or '')
        if plan.add then
          lines[#lines + 1] = 'sources=triggers is added under [code] in wc3.bni.'
        end
      end
      if plan.why then
        lines[#lines + 1] = ''
        lines[#lines + 1] = plan.why
      end
      return lines
    end,
    preview_title = 'Extract Triggers',
  }, function(choice)
    if not choice or choice == 'Cancel' then return end
    if plan.why then return util.notify('WC3: ' .. plan.why, vim.log.levels.WARN) end
    local as_jass = choice == 'Convert to JASS'
    local id = util.id_and_path(vim.api.nvim_buf_get_name(src_buf))
    require('neowar.lsp').ensure_attached(src_buf)
    server.query(protocol.QUERY.TRIGGER_EXTRACT, id, 0, 0, as_jass and 'jass' or '', 120000, function(answer)
      if not answer or not answer.text or answer.text == '' then
        return util.error('WC3: the language server did not answer.')
      end
      local ok, result = pcall(vim.json.decode, answer.text)
      if not ok or type(result) ~= 'table' then
        return util.error('WC3: the language server did not answer.')
      end
      if result.error then return util.error('WC3: ' .. result.error) end
      if plan.add then
        write_manifest_sources(plan.manifest, plan.raws)
      end
      vim.fn.mkdir(plan.to, 'p')
      for _, folder in ipairs(result.folders or {}) do
        vim.fn.mkdir(util.join(plan.to, folder), 'p')
      end
      for _, file in ipairs(result.files or {}) do
        local rel_path, content = file[1], file[2]
        util.write_file(util.join(plan.to, rel_path), content)
      end
      local gone = { plan.wtg }
      if plan.wct_there then gone[#gone + 1] = plan.wct end
      close_buffers_for(gone)
      for _, f in ipairs(gone) do trash(f) end
      local ext = as_jass and '.j' or '.trg'
      local count = 0
      for _, file in ipairs(result.files or {}) do
        local rel_path = file[1]
        if rel_path:sub(-#ext) == ext and util.basename(rel_path):sub(1, 1) ~= '_' then
          count = count + 1
        end
      end
      util.info(('WC3: %d trigger%s extracted to %s%s; %s moved away.')
        :format(count, count == 1 and '' or 's', rel(plan.to), as_jass and ' as JASS' or '',
          table.concat(vim.tbl_map(util.basename, gone), ' and ')))
    end)
  end)
end

return M
