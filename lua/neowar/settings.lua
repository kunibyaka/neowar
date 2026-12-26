-- Interactive Project Settings (`:Wc3ProjectSettings`): the keys of
-- `wc3 settings` read from wc3.bni / wc3.local.bni as one text, edited
-- one at a time through `wc3 tool project_write` (which validates the
-- whole file before writing it). The settings page of the VS Code
-- extension, as a picker menu.

local util = require('neowar.util')
local manifest = require('neowar.manifest')
local project = require('neowar.project')
local pick = require('neowar.pick')
local agent = require('neowar.agent')

local M = {}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function encode(kind, v)
  if kind == 'flag' or kind == 'number' or kind == 'choice' or kind == 'command' then
    return v
  end
  return manifest.value(v)
end
M._encode = encode

--- The editable rows of `schema` for the settings text `text`: one per
--- key and place, with its current raw and display values.
function M.rows(schema, text)
  local parsed = manifest.parse(text or '')
  local out = {}
  schema = schema or {}
  for _, sec in ipairs(schema or {}) do
    local places = {}
    for _, ps in ipairs(parsed) do
      if ps.name == sec.name then places[#places + 1] = ps end
    end
    if #places == 0 then
      places = { { name = sec.name, items = {}, virtual = true } }
    elseif not sec.many then
      places = { places[1] }
    end
    local multi_place = #places > 1
    for idx, place in ipairs(places) do
      local where = '[' .. sec.name .. ']'
      if multi_place then where = where .. ' #' .. idx end
      for _, key in ipairs(sec.keys or {}) do
        local raws, display = {}, {}
        if key.kind == 'player' then
          for _, item in ipairs(place.items) do
            if item.key:match('^player%d+$') then
              local raw = trim(item.raw)
              raws[#raws + 1] = item.key .. '=' .. raw
              display[#display + 1] = item.key .. '=' .. manifest.unvalue(raw)
            end
          end
        else
          for _, item in ipairs(place.items) do
            if item.key == key.name then
              local raw = trim(item.raw)
              raws[#raws + 1] = raw
              display[#display + 1] = manifest.unvalue(raw)
            end
          end
        end
        local shown
        if #display == 0 then
          shown = (key.default and key.default ~= '') and ('(default: ' .. key.default .. ')') or '(unset)'
        else
          shown = table.concat(display, '; ')
        end
        out[#out + 1] = {
          kind = 'field',
          section = sec.name,
          section_title = sec.title or sec.name,
          help = sec.help or '',
          key = key,
          index = idx - 1,
          place_label = where,
          raws = raws,
          display = display,
          label = ('%-8s %-14s = %s'):format(where, key.name, shown),
        }
      end
    end
  end
  return out
end

--- Sheet text with `section` `key` set to `raws` at `index`; for
--- `player` the lines are `playerN=...` and replace every player slot.
function M.set_rows(text, section, key, raw_values, index)
  if key.kind == 'player' then
    local t = text
    local sec = nil
    local names = {}
    for i = 0, 20 do
      -- The current section's player keys (parse again as lines vanish).
      local n = 0
      for _, s in ipairs(manifest.parse(t)) do
        if s.name == section then
          if n == index then sec = s end
          n = n + 1
        end
      end
      if not sec then break end
      local seen = {}
      for _, item in ipairs(sec.items) do
        if item.key:match('^player%d+$') and not seen[item.key] then
          seen[item.key] = true
          names[#names + 1] = item.key
        end
      end
      break
    end
    for _, name in ipairs(names) do
      t = manifest.set(t, section, name, {}, index)
    end
    for _, line in ipairs(raw_values) do
      local k, v = line:match('^(player%d+)%s*=%s*(.-)%s*$')
      if not k then error('player lines are player1=user,human; …') end
      t = manifest.set(t, section, k, { v }, index)
    end
    return t
  end
  return manifest.set(text, section, key.name, raw_values, index)
end

local function field_preview(it)
  local k = it.key
  local lines = {
    it.section_title .. ' — ' .. k.name,
    '',
    it.help ~= '' and it.help or '(no description)',
    '',
    'current: ' .. (#it.display == 0 and '(not set)' or table.concat(it.display, '; ')),
    'default: ' .. ((k.default and k.default ~= '') and k.default or '(none)'),
    'kind:    ' .. tostring(k.kind or 'text'),
  }
  if k.choices and #k.choices > 0 then
    lines[#lines + 1] = 'choices: ' .. table.concat(k.choices, ', ')
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'Enter: edit'
  return lines
end

local function test_preview(settings)
  local t = settings and settings.test or {}
  local lines = { 'Test Map', '' }
  if t.game then lines[#lines + 1] = 'game:    ' .. tostring(t.game) else lines[#lines + 1] = 'game:    (none)' end
  if t.version then lines[#lines + 1] = 'version: ' .. tostring(t.version) end
  if t.runner then lines[#lines + 1] = 'runner:  ' .. tostring(t.runner) end
  if t.launch then lines[#lines + 1] = 'launch:  ' .. tostring(t.launch) end
  if t.wc3Run then lines[#lines + 1] = 'wc3-run: ' .. tostring(t.wc3Run) end
  if t.error then lines[#lines + 1] = 'error:   ' .. tostring(t.error) end
  return lines
end

function M._rows_preview(it)
  if it.action == 'game' then return nil end
  return field_preview(it)
end

--- Open the settings menu for `manifest_path`.
function M.open_manifest(manifest_path)
  local root = util.dirname(manifest_path)
  local local_path = util.join(root, project.LOCAL)
  local function refresh()
    project.settings_of(root, project.settings_text(manifest_path), function(settings, err)
      if err then return util.error('WC3: Project Settings: ' .. err) end
      if type(settings) ~= 'table' then
        return util.error('WC3: Project Settings: wc3 settings gave no settings.')
      end
      local open_menu
      local function after_write(target, new_text, section, key_name)
        local ok, werr = project.write_settings(target, new_text)
        if not ok then return util.error('WC3: Project Settings: ' .. tostring(werr)) end
        _ = section
        util.info(('WC3: Project Settings: set %s'):format(key_name))
        refresh()
      end
      local function write_change(target, new_text, section, key_name)
        agent.call_tool('project_write', { path = target, text = new_text }, { cwd = root },
          function(res, werr)
            if werr then
              util.error('WC3: Project Settings: ' .. werr)
              return open_menu()
            end
            if res == nil then
              util.error('WC3: Project Settings: nothing written.')
              return open_menu()
            end
            after_write(target, new_text, section, key_name)
          end)
      end
      local function edit_value(it, raw_values)
        local target = project.file_for(manifest_path, it.section)
        local old = project.text_of(target)
        local ok, new_text = pcall(M.set_rows, old, it.section, it.key, raw_values, it.index)
        if not ok then
          util.error('WC3: Project Settings: ' .. tostring(new_text))
          return open_menu()
        end
        if new_text == old then return open_menu() end
        write_change(target, new_text, it.section, it.section .. ' ' .. it.key.name)
      end
      local function edit_field(it)
        local k = it.key
        local kind = k.kind or 'text'
        if kind == 'flag' or kind == 'choice' then
          local choices = {}
          if kind == 'choice' and type(k.choices) == 'table' then
            for _, c in ipairs(k.choices) do choices[#choices + 1] = tostring(c) end
          else
            choices = { '1', '0' }
          end
          choices[#choices + 1] = '(default)'
          pick.select(choices, {
            prompt = ('WC3 [%s] %s (%s)'):format(it.section, it.key.name, kind),
            preview = function(choice)
              return {
                ('[%s] %s'):format(it.section, it.key.name),
                '',
                it.help,
                '',
                'current: ' .. (#it.display == 0 and '(not set)' or table.concat(it.display, '; ')),
                'default: ' .. ((k.default and k.default ~= '') and k.default or '(none)'),
                '',
                'Enter: set to ' .. tostring(choice),
              }
            end,
            preview_title = 'Setting',
          }, function(choice)
            if choice == nil then return end
            if choice == '(default)' then
              return edit_value(it, {})
            end
            edit_value(it, { choice })
          end)
          return
        end
        local hint = ''
        if k.many then hint = ' (separate several with ;)' end
        if kind == 'player' then hint = ' (playerN=..., separated with ;)' end
        vim.ui.input({
          prompt = ('WC3 [%s] %s%s: '):format(it.section, it.key.name, hint),
          default = table.concat(it.display, '; '),
        }, function(value)
          if value == nil then return end
          local v = trim(value)
          local raws = {}
          if v ~= '' then
            if kind == 'player' then
              for part in (v .. ';'):gmatch('([^;]*);') do
                part = trim(part)
                if part ~= '' then
                  if not part:match('^player%d+%s*=') then
                    util.error('WC3: Project Settings: a player line is playerN=user,race (got ' .. part .. ').')
                    return open_menu()
                  end
                  raws[#raws + 1] = part
                end
              end
              if #raws == 0 then raws = {} end
            elseif k.many then
              for part in (v .. ';'):gmatch('([^;]*);') do
                part = trim(part)
                if part ~= '' then raws[#raws + 1] = encode(kind, part) end
              end
            else
              raws[1] = encode(kind, v)
            end
          end
          edit_value(it, raws)
        end)
      end
      local items = {}
      items[#items + 1] = {
        action = 'game',
        label = 'Choose game folder…',
        help = test_preview(settings),
      }
      items[#items + 1] = {
        action = 'open',
        label = 'Open wc3.bni',
        path = manifest_path,
      }
      if vim.uv.fs_stat(local_path) then
        items[#items + 1] = {
          action = 'open',
          label = 'Open wc3.local.bni',
          path = local_path,
        }
      end
      for _, row in ipairs(M.rows(settings.sections, project.settings_text(manifest_path))) do
        items[#items + 1] = row
      end
      open_menu = function()
        pick.select(items, {
          prompt = 'WC3: Project Settings — ' .. root,
          format_item = function(it)
            return it.label .. (it.action == 'game' and (' (' .. tostring((settings.test or {}).runner or '?') .. ')') or '')
          end,
          preview = function(it)
            if it.action == 'game' then return it.help end
            if it.action == 'open' then
              return {
                'Open ' .. it.path,
                '',
                'The settings are editable here one at a time; this opens the file as text.',
              }
            end
            return field_preview(it)
          end,
          preview_title = 'Project Settings',
        }, function(choice)
          if not choice then return end
          if choice.action == 'open' then
            vim.cmd('split ' .. vim.fn.fnameescape(choice.path))
            return
          end
          if choice.action == 'game' then
            return project.choose_game(manifest_path, function(written)
              if written then refresh() end
            end)
          end
          if choice.kind == 'field' then edit_field(choice) end
        end)
      end
      open_menu()
    end)
  end
  refresh()
end

--- `:Wc3ProjectSettings [project]`.
function M.open(arg)
  project.pick_manifest(arg, 'The settings of which project?', function(manifest_path)
    if manifest_path then M.open_manifest(manifest_path) end
  end)
end

return M
