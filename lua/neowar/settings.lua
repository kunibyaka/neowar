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
      local function format_warnings(res)
        if type(res) ~= 'table' or type(res.problems) ~= 'table' or #res.problems == 0 then
          return nil
        end
        local out = {}
        for _, p in ipairs(res.problems) do
          if type(p) == 'table' then
            local where = tostring(p.file or 'settings')
            local line = tonumber(p.line)
            if line and line > 0 then where = where .. ':' .. tostring(line) end
            out[#out + 1] = where .. ': ' .. tostring(p.message or p.level or 'warning')
          elseif type(p) == 'string' and p ~= '' then
            out[#out + 1] = p
          end
        end
        if #out == 0 then return nil end
        return 'WC3: Project Settings warnings:\n' .. table.concat(out, '\n')
      end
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
            local warn = format_warnings(res)
            if warn then util.notify(warn, vim.log.levels.WARN) end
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
        local completion = nil
        if kind == 'file' or kind == 'folderOrMap' or kind == 'mask' then
          completion = 'file'
        elseif kind == 'folder' then
          completion = 'dir'
        end
        local input_opts = {
          prompt = ('WC3 [%s] %s%s: '):format(it.section, it.key.name, hint),
          default = table.concat(it.display, '; '),
        }
        if completion then input_opts.completion = completion end
        vim.ui.input(input_opts, function(value)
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
      local effective_text = project.settings_text(manifest_path)
      local cur_test_build = manifest.get(effective_text, 'test', 'build')[1]
      cur_test_build = cur_test_build and manifest.unvalue(cur_test_build) or ''
      local build_names = {}
      for _, b in ipairs(manifest.builds_of(effective_text)) do
        if b.name ~= '' then build_names[#build_names + 1] = b.name end
      end
      local build_file = project.file_for(manifest_path, 'build')
      local build_text = project.text_of(build_file)
      local build_sections = {}
      for _, s in ipairs(manifest.parse(build_text)) do
        if s.name == 'build' then build_sections[#build_sections + 1] = s end
      end

      local function add_build()
        vim.ui.input({ prompt = 'New build name (letters, digits, _ and -): ' }, function(name)
          if name == nil then return end
          name = trim(name)
          if name == '' then return open_menu() end
          if not name:match('^[%w_%-]+$') then
            util.error('WC3: Project Settings: build names are letters, digits, _ and -.')
            return open_menu()
          end
          for _, b in ipairs(manifest.builds_of(project.settings_text(manifest_path))) do
            if b.name == name then
              util.error('WC3: Project Settings: a build named ' .. name .. ' exists already.')
              return open_menu()
            end
          end
          local old = project.text_of(build_file)
          local after = manifest.add_section(old, 'build', { { 'name', manifest.value(name) } })
          write_change(build_file, after, 'build', 'add build ' .. name)
        end)
      end

      local function remove_build()
        local file = project.file_for(manifest_path, 'build')
        local text = project.text_of(file)
        local secs = {}
        for _, s in ipairs(manifest.parse(text)) do
          if s.name == 'build' then secs[#secs + 1] = s end
        end
        if #secs == 0 then
          util.notify('WC3: Project Settings: no [build] section to remove.', vim.log.levels.WARN)
          return open_menu()
        end
        local function label_of(s)
          local name = ''
          for _, item in ipairs(s.items) do
            if item.key == 'name' then name = manifest.unvalue(trim(item.raw)) break end
          end
          return name ~= '' and name or '(default build)'
        end
        local function remove_at(idx, label)
          local after = manifest.remove_section(text, 'build', idx - 1)
          write_change(file, after, 'build', 'remove build ' .. label)
        end
        if #secs == 1 then return remove_at(1, label_of(secs[1])) end
        local labels = {}
        for _, s in ipairs(secs) do labels[#labels + 1] = label_of(s) end
        pick.select(labels, {
          prompt = 'Remove which [build]?',
          preview = function(lbl)
            return { 'Remove [build] ' .. lbl, '', 'The build and its settings are deleted from ' .. file .. '.' }
          end,
          preview_title = 'Remove build',
        }, function(lbl)
          if not lbl then return end
          for i, s in ipairs(secs) do
            if label_of(s) == lbl then return remove_at(i, lbl) end
          end
          open_menu()
        end)
      end

      local function choose_test_build()
        local labels = { '(default build)' }
        for _, name in ipairs(build_names) do labels[#labels + 1] = name end
        local fake_test = {
          section = 'test',
          index = 0,
          key = { name = 'build', kind = 'text' },
        }
        pick.select(labels, {
          prompt = 'WC3: test build ([test] build=)',
          preview = function(lbl)
            return {
              '[test] build=',
              '',
              'Current: ' .. (cur_test_build ~= '' and cur_test_build or '(default build)'),
              'Choose:  ' .. lbl,
              '',
              'Enter sets the build Test Map runs.',
            }
          end,
          preview_title = 'Test build',
        }, function(lbl)
          if not lbl then return end
          if lbl == '(default build)' then
            return edit_value(fake_test, {})
          end
          edit_value(fake_test, { manifest.value(lbl) })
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
      items[#items + 1] = {
        action = 'test_build',
        label = 'Choose test build… (' .. (cur_test_build ~= '' and cur_test_build or 'default') .. ')',
      }
      items[#items + 1] = { action = 'add_build', label = 'Add build…' }
      if #build_sections > 0 then
        items[#items + 1] = { action = 'remove_build', label = 'Remove build…' }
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
            if it.action == 'add_build' then
              return {
                'Add build…',
                '',
                'Adds a new [build] section with a name (letters, digits, _ and -).',
                'Its out=, script=, compatible= etc. use their defaults until edited.',
              }
            end
            if it.action == 'remove_build' then
              return {
                'Remove build…',
                '',
                'Pick a [build] section and delete it from ' .. build_file .. '.',
              }
            end
            if it.action == 'test_build' then
              local lines = {
                'Choose test build… ([test] build=)',
                '',
                'Current: ' .. (cur_test_build ~= '' and cur_test_build or '(default build)'),
                '',
                'Available named builds:',
              }
              if #build_names == 0 then lines[#lines + 1] = '  (none — only the default build)' end
              for _, name in ipairs(build_names) do lines[#lines + 1] = '  ' .. name end
              lines[#lines + 1] = ''
              lines[#lines + 1] = 'Enter chooses the build Test Map runs.'
              return lines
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
          if choice.action == 'test_build' then return choose_test_build() end
          if choice.action == 'add_build' then return add_build() end
          if choice.action == 'remove_build' then return remove_build() end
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
