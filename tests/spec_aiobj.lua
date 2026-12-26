-- AI editor (view, condition ops, script export) and object field
-- editor. Env: NEOWAR_TEST_BIN (required), NEOWAR_TEST_GAME (the
-- condition/script checks need TriggerData/AIEditorData from a game),
-- NEOWAR_FIXTURE (required, made by run.sh).
local failures = 0
local function check(cond, msg)
  if not cond then
    failures = failures + 1
    io.write('FAIL: ' .. msg .. '\n')
  else
    io.write('ok: ' .. msg .. '\n')
  end
  io.flush()
end

local fixture = assert(os.getenv('NEOWAR_FIXTURE'), 'NEOWAR_FIXTURE not set')
local bin = assert(os.getenv('NEOWAR_TEST_BIN'), 'NEOWAR_TEST_BIN not set')
local game = os.getenv('NEOWAR_TEST_GAME')
local has_game = game ~= nil and game ~= ''

-- Dialog stubs: queued answers, the first item when a queue is empty.
local input_queue, select_queue = {}, {}
vim.ui.input = function(opts, cb)
  local v = table.remove(input_queue, 1)
  if v == nil then v = opts.default end
  cb(v)
end
vim.ui.select = function(items, opts, cb)
  local pick = table.remove(select_queue, 1)
  if pick == nil then pick = items[1] end
  cb(pick)
end

require('neowar').setup({
  bin = bin, lazy = false, warraft_url = false, rename_warn_in_maps = false,
})

local function write(path, text)
  local f = assert(io.open(path, 'wb'))
  f:write(text)
  f:close()
end

-- ------------------------------------------------------------ sections
local sections = require('neowar.sections')
local parsed = sections.parse({ '[a]', 'x=1', 'y = two', '[b]', 'z=' })
check(#parsed == 2, 'sections: two sections')
check(parsed[1].header == 'a' and parsed[1].finish == 3, 'sections: the first runs to the next header')
check(sections.field(parsed[1], 'y').value == 'two', 'sections: key=value with spaces')
check(sections.field(parsed[2], 'z').line == 5, 'sections: line numbers are 1-based')
check(sections.at(parsed, 4) == parsed[2], 'sections: the section at a line')

-- ------------------------------------------------------------ AI editor
-- The AI editor reads the text form; a plain buffer with the name
-- stands in for the binary-as-text one (no conversion needed).
local wai_path = fixture .. '/src/ai.wai'
local wai_lines = {
  '[wai]', 'version=2', 'name="Test AI"', 'race=2', 'options=0',
  'workers=opeo, opeo, ogre, ogre', 'heroes=none, none, none',
  'hero_orders=0, 0, 0, 0, 0, 0',
  'skills=none, none, none, none, none, none, none, none, none, none',
  'skills=none, none, none, none, none, none, none, none, none, none',
  'skills=none, none, none, none, none, none, none, none, none, none',
  'skills=none, none, none, none, none, none, none, none, none, none',
  'skills=none, none, none, none, none, none, none, none, none, none',
  'skills=none, none, none, none, none, none, none, none, none, none',
  'skills=none, none, none, none, none, none, none, none, none, none',
  'skills=none, none, none, none, none, none, none, none, none, none',
  'skills=none, none, none, none, none, none, none, none, none, none',
  'repeat_waves=1', 'minimum_forces=1', 'initial_delay=0',
  'game_options=0', 'game_speed=3', 'map=""', '',
  '[condition]', 'index=0', 'name="First"',
  'test=OperatorCompareInteger(GetGold(), OperatorGreaterEq, "500")', '',
  '[condition]', 'index=1', 'name="Second"',
  'test=OperatorCompareBoolean("true", OperatorEqual, "false")', '',
  '[build]', 'id=ogre', 'town=-1', 'condition=0', '',
}
write(wai_path, table.concat(wai_lines, '\n') .. '\n')
local wai_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(wai_buf, wai_path)
vim.api.nvim_buf_set_lines(wai_buf, 0, -1, false, wai_lines)
vim.bo[wai_buf].filetype = 'wai'
vim.api.nvim_win_set_buf(0, wai_buf)

local ai = require('neowar.ai')
local st = ai.open()
local view = vim.api.nvim_buf_get_lines(st.view_buf, 0, -1, false)
local view_text = table.concat(view, '\n')
check(#st.sections == 4, 'AI editor: four sections read')
check(view_text:find('AI "Test AI" (Orc)', 1, true) ~= nil, 'AI editor: the [wai] summary')
check(view_text:find('condition 0: "First"', 1, true) ~= nil, 'AI editor: a condition listed')
check(view_text:find('build 0: ogre', 1, true) ~= nil, 'AI editor: a build listed')

-- Add a condition (index follows the count).
local before = #st.sections
ai.add_condition(st, 'OperatorCompareInteger(GetGold(), OperatorGreater, "100")')
vim.wait(2000, function() return #st.sections > before end, 50)
local added
for _, s in ipairs(st.sections) do
  if s.header == 'condition' and s.index == 2 then added = s end
end
check(added ~= nil, 'AI editor: add a condition (indexed next)')

-- Delete it from the view (the section at the cursor); conditions renumber.
if added then
  local row
  for i, r in ipairs(st.rows) do
    if r.section == added then row = i break end
  end
  if row then
    vim.api.nvim_set_current_buf(st.view_buf)
    vim.api.nvim_win_set_cursor(0, { row, 0 })
    select_queue = { 'Delete' }
    vim.api.nvim_feedkeys('d', 'x', false)
    vim.wait(2000, function() return #st.sections == before end, 50)
    check(#st.sections == before, 'AI editor: delete the condition')
    local still = false
    for _, s in ipairs(st.sections) do
      if s.header == 'condition' and s.index == 2 then still = true end
    end
    check(not still, 'AI editor: conditions renumber after a delete')
  end
end

if has_game then
  local test = 'OperatorCompareInteger(GetGold(), OperatorGreaterEq, "500")'
  local answered = false
  ai._ask(0, st.src_id, test, '', function(decoded)
    answered = true
    check(decoded ~= nil and decoded.node ~= nil, 'AI condition: VIEW answers a node')
    check(decoded ~= nil and decoded.node.known == true, 'AI condition: VIEW knows the function')
  end)
  vim.wait(30000, function() return answered end, 50)

  ai.script(st)
  local exported = vim.wait(30000, function()
    return vim.api.nvim_buf_get_name(0):find('wc3ai%-script') ~= nil
  end, 100)
  check(exported, 'AI script: exported into a buffer')
  if exported then
    local script = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
    check(script:find('globals', 1, true) ~= nil, 'AI script: a JASS AI script')
    check(script:find('Grunt', 1, true) == nil and script:find('Test AI', 1, true) ~= nil,
      'AI script: the AI\'s name in it')
    vim.cmd('bwipeout!')
  end
end

-- ------------------------------------------------------------ object editor
local server = require('neowar.server')
local protocol = require('neowar.protocol')
local obj_path = fixture .. '/root/war3map.w3u'
local obj_text = '[w3u]\nversion=2\n\n[h000]\n_parent=hfoo\n\n[h001]\n_parent=ogru\n'
local args = server.wait_for(function(cb)
  server.objects(protocol.OBJECTS_OP.TO_BYTES, obj_path, obj_text, cb)
end, 60000)
if args and not args[1] then
  write(obj_path, args[2])
  vim.cmd.edit('wc3obj://' .. obj_path)
  check(vim.bo.filetype == 'w3u', 'object file opens as its text form')

  input_queue, select_queue = {}, {}
  local objeditor = require('neowar.objeditor')
  local ov = objeditor.open(nil, 'h000')
  local ost = objeditor._states[ov]
  local otext = table.concat(vim.api.nvim_buf_get_lines(ov, 0, -1, false), '\n')
  check(otext:find('_parent = hfoo', 1, true) ~= nil, 'object editor: fields listed')

  local function submit_popup(value)
    local pb = nil
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(w).relative ~= '' then
        local b = vim.api.nvim_win_get_buf(w)
        if b ~= ov then pb = b end
      end
    end
    if not pb then return false end
    vim.api.nvim_buf_set_lines(pb, 0, -1, false, { value })
    local cb = nil
    for _, km in ipairs(vim.api.nvim_buf_get_keymap(pb, 'n')) do
      if km.lhs == '<CR>' then cb = km.callback end
    end
    if not cb then return false end
    pcall(cb)
    return true
  end

  vim.api.nvim_win_set_cursor(0, { 2, 0 }) -- the _parent row
  vim.api.nvim_feedkeys('e', 'x', false)
  check(submit_popup('ogru'), 'object editor: inline value popup opens')
  vim.wait(2000, function()
    return table.concat(vim.api.nvim_buf_get_lines(ost.src_buf, 0, -1, false), '\n')
      :find('_parent=ogru', 1, true) ~= nil
  end, 50)
  local edited = table.concat(vim.api.nvim_buf_get_lines(ost.src_buf, 0, -1, false), '\n')
  check(edited:find('_parent=ogru', 1, true) ~= nil, 'object editor: a field value edited')

  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.api.nvim_feedkeys('r', 'x', false)
  check(submit_popup('h009'), 'object editor: inline rawcode popup opens')
  vim.wait(2000, function()
    return table.concat(vim.api.nvim_buf_get_lines(ost.src_buf, 0, -1, false), '\n')
      :find('[h009]', 1, true) ~= nil
  end, 50)
  edited = table.concat(vim.api.nvim_buf_get_lines(ost.src_buf, 0, -1, false), '\n')
  check(edited:find('[h009]', 1, true) ~= nil, 'object editor: rawcode renamed')
else
  check(false, 'object fixture built (' .. tostring(args and args[1]) .. ')')
end

if failures > 0 then
  io.write(('spec_aiobj: %d failure(s)\n'):format(failures))
  os.exit(1)
end
io.write('spec_aiobj: OK\n')
os.exit(0)
