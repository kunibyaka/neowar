-- Take Code out of Triggers (`:Wc3TakeCodeOut`): `wct_extract` — a map's
-- custom script and custom-text triggers written into the project's
-- code folder, those triggers taken off the map (the map backed up in
-- `.backup/` first), `[code] sources=` updated when it doesn't cover the
-- folder. Mirror of the extension's `wc3.wct.takeOut`.

local util = require('neowar.util')
local manifest = require('neowar.manifest')
local project = require('neowar.project')
local pick = require('neowar.pick')
local agent = require('neowar.agent')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function mask_base(root, raw)
  local f = manifest.unvalue(raw)
  local cut = f:find('[*?]')
  if cut then
    local head = f:sub(1, cut - 1)
    f = head:match('^(.*)[/\\]') or '.'
  end
  f = f:gsub('[/\\]+$', '')
  if f == '' or f == '.' then return nil end
  if f:match('%.[%w]+$') then return nil end
  if f:sub(1, 1) == '/' or f:match('^%a:') then return vim.fs.normalize(f) end
  return vim.fs.normalize(util.join(root, f))
end

--- The project's code folder: the first plain folder in `[code]
--- sources=`, else `src` (to be added to sources=).
function M.code_folder(root, manifest_path)
  local file = project.file_for(manifest_path, 'code')
  local text = project.text_of(file)
  local raws = manifest.get(text, 'code', 'sources')
  for _, raw in ipairs(raws) do
    local base = mask_base(root, raw)
    if base then return base, false, raws, file end
  end
  return vim.fs.normalize(util.join(root, 'src')), true, raws, file
end

local function list_maps(root)
  local found = vim.fs.find(function(name)
    return name:match('%.w3[xm]$')
  end, { path = root, type = 'file', limit = 100 })
  local out = {}
  for _, p in ipairs(found) do
    local rel = project.relative(root, p)
    if rel:sub(1, 2) ~= '..' and not rel:match('^build/') and not rel:match('^%.wc3/') then
      out[#out + 1] = p
    end
  end
  table.sort(out)
  return out
end

local function abs_path(p)
  p = vim.fn.expand(p)
  if p:sub(1, 1) ~= '/' and not p:match('^%a:') then
    p = util.join(vim.uv.cwd(), p)
  end
  return vim.fs.normalize(p)
end

local function write_sources(file, raws, dir)
  local base = project.text_of(file)
  local new_raws = vim.deepcopy(raws)
  local rel = project.relative(util.dirname(util.manifest_of(file)), dir)
  if rel == '' then rel = '.' end
  new_raws[#new_raws + 1] = manifest.value(rel)
  local after = manifest.set(base, 'code', 'sources', new_raws)
  local ok, err = project.write_settings(file, after)
  if not ok then return nil, err end
  return true
end

local function preview_lines(plan, root, into, state)
  local lines = {
    'Take Code out of Triggers',
    '',
    'Map:   ' .. project.relative(root, abs_path(plan.map)),
    'Code:  ' .. project.relative(root, into),
    '',
  }
  if plan.add then
    lines[#lines + 1] = 'sources= is added under [code] in wc3.bni.'
  end
  lines[#lines + 1] = 'The map is copied to .backup/ first; the chosen triggers and the custom script are taken off it.'
  if plan.notes and #plan.notes > 0 then
    local notes = {}
    for _, n in ipairs(plan.notes) do
      if not (plan.add and tostring(n):find("isn't in [code] sources", 1, true)) then
        notes[#notes + 1] = tostring(n)
      end
    end
    if #notes > 0 then
      lines[#lines + 1] = ''
      for _, n in ipairs(notes) do lines[#lines + 1] = 'note: ' .. n end
    end
  end
  if plan.left and #plan.left > 0 then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'Stays on the map:'
    for _, pair in ipairs(plan.left) do
      lines[#lines + 1] = ('  %s — %s'):format(tostring(pair[1]), tostring(pair[2]))
    end
  end
  if state then
    lines[#lines + 1] = ''
    lines[#lines + 1] = ('Selected: custom=%s, triggers=%d'):format(
      state.custom and 'yes' or 'no', #state.selected)
  end
  return lines
end

local function choose_map(arg, cb)
  if arg ~= nil and trim(tostring(arg)) ~= '' then
    return cb(abs_path(trim(tostring(arg))))
  end
  local name = vim.api.nvim_buf_get_name(0)
  local _, cur = util.id_and_path(name)
  if cur ~= '' and (util.has_ext(cur, 'w3x') or util.has_ext(cur, 'w3m')) then
    return cb(vim.fs.normalize(cur))
  end
  local manifest_path = project.manifest_of(nil)
  local root = manifest_path and util.dirname(manifest_path) or vim.uv.cwd()
  local maps = list_maps(root)
  if #maps == 0 then
    return util.notify('WC3: no map found: pass one (:Wc3TakeCodeOut <map.w3x>).', vim.log.levels.WARN)
  end
  if #maps == 1 then return cb(maps[1]) end
  pick.select(maps, {
    prompt = 'Take code out of which map?',
    preview = function(p)
      local st = vim.uv.fs_stat(p)
      return {
        p,
        st and ('size: ' .. tostring(st.size) .. ' bytes') or '',
      }
    end,
    preview_title = 'Map',
  }, function(chosen)
    if chosen then cb(chosen) end
  end)
end

--- `:Wc3TakeCodeOut [map]`.
function M.take(arg)
  choose_map(arg, function(map)
    map = abs_path(map)
    local manifest_path = project.manifest_of(map)
    if not manifest_path then
      return util.error('WC3: Take Code Out: ' .. map .. ' is in no project (wc3.bni).')
    end
    local root = util.dirname(manifest_path)
    project.save_files(root)
    local into, add, raws, code_file = M.code_folder(root, manifest_path)
    agent.call_tool('wct_extract', {
      archive = map,
      into = into,
      dry_run = true,
    }, { cwd = root }, function(plan, err)
      if err then return util.error('WC3: Take Code Out: ' .. err) end
      if type(plan) ~= 'table' then
        return util.error('WC3: Take Code Out: the tool gave no plan.')
      end
      -- Build the toggle list: custom script (if any), on triggers, off triggers.
      local state = { custom = false, selected = {}, off_selected = {} }
      local items = {}
      local function add_toggle(key, label, more, off)
        items[#items + 1] = {
          toggle = key, off = off, label = label, more = more,
        }
      end
      local has_custom = false
      for _, f in ipairs(plan.files or {}) do
        if f == '_custom.j' then has_custom = true end
      end
      if has_custom then
        state.custom = true
        add_toggle('custom', "The map's custom script", '_custom.j', false)
      end
      for _, name in ipairs(plan.triggers or {}) do
        state.selected[name] = true
        add_toggle(name, name, tostring(name):gsub('[^A-Za-z0-9_]', '_') .. '.j', false)
      end
      for _, name in ipairs(plan.off or {}) do
        state.off_selected[name] = false
        add_toggle(name, name .. ' (off)', 'World Editor leaves its code out; take it too?', true)
      end
      plan.map = map
      plan.add = add
      if #items == 0 then
        return util.notify('WC3: Take Code Out: this map has no custom script or custom-text triggers with code.', vim.log.levels.WARN)
      end
      local function labels()
        local rows = {}
        for _, it in ipairs(items) do
          local on
          if it.toggle == 'custom' then on = state.custom
          elseif it.off then on = state.off_selected[it.toggle]
          else on = state.selected[it.toggle] == true end
          rows[#rows + 1] = {
            label = ('[%s] %s'):format(on and 'x' or ' ', it.label),
            more = it.more, toggle = it.toggle, off = it.off, __toggle = true,
          }
        end
        local selected = {}
        if state.custom then selected[#selected + 1] = '_custom.j' end
        for _, name in ipairs(plan.triggers or {}) do
          if state.selected[name] then selected[#selected + 1] = name end
        end
        for _, name in ipairs(plan.off or {}) do
          if state.off_selected[name] then selected[#selected + 1] = name end
        end
        rows[#rows + 1] = {
          label = ('Extract selected (%d)'):format(#selected + (state.custom and 1 or 0)),
          __extract = true, selected = selected,
        }
        rows[#rows + 1] = { label = 'Cancel', __cancel = true }
        return rows, selected
      end
      local function open()
        local rows, selected = labels()
        pick.select(rows, {
          prompt = 'Code of ' .. util.basename(map) .. ' into ' .. project.relative(root, into),
          format_item = function(it)
            return it.more and (it.label .. ' — ' .. it.more) or it.label
          end,
          preview = function(it)
            if it.__toggle or it.__extract or it.__cancel then
              return preview_lines(plan, root, into, {
                custom = state.custom,
                selected = selected,
              })
            end
            return { it.label }
          end,
          preview_title = 'Take Code Out',
        }, function(choice)
          if not choice or choice.__cancel then return end
          if choice.__toggle then
            if choice.toggle == 'custom' then
              state.custom = not state.custom
            elseif choice.off then
              state.off_selected[choice.toggle] = not state.off_selected[choice.toggle]
            else
              state.selected[choice.toggle] = not state.selected[choice.toggle]
            end
            return open()
          end
          if choice.__extract then
            if not state.custom and #selected == 0 then
              util.notify('WC3: Take Code Out: nothing selected.', vim.log.levels.WARN)
              return open()
            end
            local triggers = {}
            for _, name in ipairs(plan.triggers or {}) do
              if state.selected[name] then triggers[#triggers + 1] = name end
            end
            for _, name in ipairs(plan.off or {}) do
              if state.off_selected[name] then triggers[#triggers + 1] = name end
            end
            if add then
              local ok, werr = write_sources(code_file, raws, into)
              if not ok then return util.error('WC3: Take Code Out: ' .. tostring(werr)) end
            end
            local args = {
              archive = map,
              into = into,
              custom = state.custom and true or false,
              triggers = triggers,
            }
            agent.call_tool('wct_extract', args, { cwd = root }, function(done, ferr)
              if ferr then return util.error('WC3: Take Code Out: ' .. ferr) end
              if type(done) ~= 'table' then
                return util.error('WC3: Take Code Out: the tool gave no answer.')
              end
              local files = done.files or {}
              local msg = ('WC3: Take Code Out: %d file(s) in %s'):format(
                #files, project.relative(root, into))
              if done.backup ~= nil and done.backup ~= vim.NIL and done.backup ~= '' then
                msg = msg .. '; map backed up to ' .. tostring(done.backup)
              end
              if done.notes and #done.notes > 0 then
                msg = msg .. ' (' .. table.concat(done.notes, '; ') .. ')'
              end
              util.info(msg)
              local first = files[1]
              if first then
                local path = util.join(into, first)
                if vim.uv.fs_stat(path) then
                  vim.cmd('split ' .. vim.fn.fnameescape(path))
                end
              end
            end)
          end
        end)
      end
      open()
    end)
  end)
end

M._code_folder = M.code_folder
M._preview_lines = preview_lines

return M
