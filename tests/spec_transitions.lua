-- Screen transitions: catalogue/code (real `wc3 transitions`) and the
-- picker flow with dialog stubs. Env: NEOWAR_TEST_BIN, NEOWAR_FIXTURE.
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

require('neowar').setup({ bin = bin, lazy = false, warraft_url = false })
local util = require('neowar.util')
local transitions = require('neowar.transitions')

local function finish()
  if failures > 0 then
    io.write(('spec_transitions: %d failure(s)\n'):format(failures))
    io.flush()
    os.exit(1)
  end
  io.write('spec_transitions: OK\n')
  io.flush()
  os.exit(0)
end

local input_queue, select_queue = {}, {}
local picks = {}
local notices = {}
local orig_input, orig_select, orig_notify = vim.ui.input, vim.ui.select, vim.notify
vim.ui.input = function(opts, cb)
  local v = table.remove(input_queue, 1)
  if v == nil then v = opts.default end
  cb(v)
end
vim.ui.select = function(items, opts, cb)
  picks[#picks + 1] = { opts = opts, n = #items }
  local want = table.remove(select_queue, 1)
  local function label(it)
    if opts and opts.format_item then return tostring(opts.format_item(it)) end
    if type(it) == 'table' then return tostring(it.label or it.name or '') end
    return tostring(it)
  end
  if want == nil then return cb(items[1]) end
  for _, it in ipairs(items) do
    local s = label(it)
    if s == want or s:find(want, 1, true) or s:lower():find(want:lower(), 1, true) then
      return cb(it)
    end
  end
  cb(nil)
end
vim.notify = function(msg)
  notices[#notices + 1] = tostring(msg)
end
local function noted(pat)
  for _, n in ipairs(notices) do
    if n:find(pat, 1, true) then return true end
  end
  return false
end

-- Pure helpers: defaults, value parsing, insertion indentation.
local function param(kind, default)
  return { name = 'p', kind = kind, default = default }
end
check(transitions.format_default(param('integer', { 4 })) == '4', 'default integer')
check(transitions.format_default(param('real', { 0.5 })) == '0.5', 'default real')
check(transitions.format_default(param('boolean', { 0 })) == 'false', 'default boolean')
check(transitions.format_default(param('vector', { -1, 0 })) == '-1, 0', 'default vector')
check(transitions.format_default(param('color', { 1, 0.5, 0, 1 })) == '255, 128, 0, 255',
  'default color scaled to 0..255')
local v, perr = transitions.parse_value(param('vector', {}), '1, -2')
check(perr == nil and v[1] == 1 and v[2] == -2, 'parse vector')
v, perr = transitions.parse_value(param('color', {}), '10 20 30 40')
check(perr == nil and v[4] == 40, 'parse color')
v, perr = transitions.parse_value(param('boolean', {}), 'yes')
check(perr == nil and v == true, 'parse boolean')
v, perr = transitions.parse_value(param('integer', {}), '1.5')
check(v == nil and perr ~= nil, 'parse integer refuses a fraction')
v, perr = transitions.parse_value(param('vector', {}), '1')
check(v == nil and perr ~= nil, 'parse vector refuses one number')
v, perr = transitions.parse_value(param('real', {}), '')
check(v == nil and perr == nil, 'empty means default')

-- Insertion: at the cursor, lines at the cursor line's indent.
local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(buf, fixture .. '/src/tr.j')
vim.bo[buf].filetype = 'jass'
vim.api.nvim_win_set_buf(0, buf)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
  'function f takes nothing returns nothing',
  '    ',
  'endfunction',
})
vim.api.nvim_win_set_cursor(0, { 2, 4 })
local ok = transitions.insert_code(buf, 1, 4, 'call A()\ncall B()\n')
check(ok, 'insert_code succeeds')
local lines_after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
check(lines_after[2] == '    call A()', 'insert: first line at cursor indent')
check(lines_after[3] == '    call B()', 'insert: next lines indented')
check(lines_after[4] == 'endfunction', 'insert: following line stays')
check(vim.api.nvim_win_get_cursor(0)[1] == 3, 'insert: cursor at the end of code')

-- The real catalogue and code generator.
local cat, cerr = nil, nil
transitions.fetch_catalogue(function(list, e) cat, cerr = list, e end)
vim.wait(15000, function() return cat ~= nil or cerr ~= nil end, 25, false)
check(cat ~= nil and #cat > 100 and cerr == nil,
  'catalogue fetched (' .. (#cat or 0) .. ' transitions)')
local acc = nil
for _, t in ipairs(cat or {}) do
  if t.name == 'Accordion' then acc = t break end
end
check(acc ~= nil and #acc.params >= 2, 'Accordion in the catalogue')
local code, code_err = nil, nil
transitions.code({
  name = 'Accordion', seconds = 2.5, language = 'jass',
  params = { pleats = 7, direction = { 0, 1 } },
}, function(text, e) code, code_err = text, e end)
vim.wait(15000, function() return code ~= nil or code_err ~= nil end, 25, false)
check(code ~= nil, 'code generated')
check(code and code:find('call ScreenTransitionName("Accordion")', 1, true) ~= nil,
  'code names the transition')
check(code and code:find('ScreenTransitionTime(2.5)', 1, true) ~= nil, 'code sets time')
check(code and code:find('ScreenTransitionRealParam("pleats", 7)', 1, true) ~= nil,
  'code sets the integer parameter')
check(code and code:find('ScreenTransitionVectorParam("direction", 0, 1)', 1, true) ~= nil,
  'code sets the vector parameter')
local zcode, zerr = nil, nil
transitions.code({ name = 'Accordion', language = 'zinc' }, function(text, e) zcode, zerr = text, e end)
vim.wait(15000, function() return zcode ~= nil or zerr ~= nil end, 25, false)
check(zcode and zcode:find('ScreenFreeze();', 1, true) ~= nil
  and zcode:find('ScreenTransitionName("Accordion");', 1, true) ~= nil,
  'Zinc script generated')
local bad, bad_err = nil, nil
transitions.code({ name = 'NoSuchTransition', language = 'jass' }, function(t, e) bad, bad_err = t, e end)
vim.wait(15000, function() return bad ~= nil or bad_err ~= nil end, 25, false)
check(bad == nil and bad_err ~= nil and bad_err:find('no transition', 1, true) ~= nil,
  'unknown transition refused')

-- Menu flow: set parameters/time, then insert JASS at the cursor.
vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
  'function f takes nothing returns nothing',
  '    ',
  'endfunction',
})
vim.api.nvim_win_set_cursor(0, { 2, 4 })
select_queue = { 'pleats', 'time', 'Insert script (jass)' }
input_queue = { '7', '2.5' }
picks, notices = {}, {}
transitions.open({ name = 'Accordion', language = 'jass', buf = buf, catalogue = cat })
vim.wait(15000, function()
  local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  return text:find('ScreenTransitionStart()', 1, true) ~= nil
end, 25, false)
local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
check(text:find('ScreenTransitionTime(2.5)', 1, true) ~= nil, 'menu: time set')
check(text:find('ScreenTransitionRealParam("pleats", 7)', 1, true) ~= nil, 'menu: param set')
check(text:find('    call ScreenFreeze()', 1, true) ~= nil, 'menu: code inserted at indent')
check(noted('inserted the Accordion transition'), 'menu: insertion reported')

-- Menu flow: Zinc language inferred from a Zinc buffer, vector prompt.
local zbuf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(zbuf, fixture .. '/src/tr.zn')
vim.bo[zbuf].filetype = 'zinc'
vim.api.nvim_win_set_buf(0, zbuf)
vim.api.nvim_buf_set_lines(zbuf, 0, -1, false, { 'function f() {', '    ', '}' })
vim.api.nvim_win_set_cursor(0, { 2, 4 })
select_queue = { 'direction', 'Insert script (zinc)' }
input_queue = { '0, 1' }
picks = {}
transitions.open({ name = 'Accordion', buf = zbuf, catalogue = cat })
vim.wait(15000, function()
  local t = table.concat(vim.api.nvim_buf_get_lines(zbuf, 0, -1, false), '\n')
  return t:find('ScreenTransitionStart();', 1, true) ~= nil
end, 25, false)
local ztext = table.concat(vim.api.nvim_buf_get_lines(zbuf, 0, -1, false), '\n')
check(ztext:find('ScreenFreeze();', 1, true) ~= nil, 'zinc buffer: Zinc script')
check(ztext:find('ScreenTransitionVectorParam("direction", 0, 1);', 1, true) ~= nil,
  'zinc buffer: vector parameter')

-- Catalogue picker (no name): choose Accordion from the list.
vim.api.nvim_win_set_buf(0, buf)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '', '' })
vim.api.nvim_win_set_cursor(0, { 1, 0 })
select_queue = { 'Accordion', 'Insert script (jass)' }
input_queue = {}
picks = {}
transitions.open({ buf = buf, catalogue = cat })
vim.wait(15000, function()
  local t = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  return t:find('ScreenTransitionStart()', 1, true) ~= nil
end, 25, false)
check(#picks == 2, 'catalogue picker then action menu')
check(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  :find('ScreenTransitionName("Accordion")', 1, true) ~= nil, 'catalogue pick inserts script')

-- Kept state: the last chosen transition, its time and parameters are
-- remembered; reopening the transition starts from them (no prompting).
local kept_file = vim.fn.stdpath('state') .. '/neowar/transitions.json'
local kept = transitions.kept()
check(kept.name == 'Accordion', 'kept: the transition name')
check(kept.seconds == 2.5, 'kept: the time')
check(type(kept.set) == 'table' and type(kept.set.Accordion) == 'table'
  and kept.set.Accordion.pleats == 7, 'kept: the parameters')
check(util.read_file(kept_file) ~= nil, 'kept: written to state')

-- Preview lines name the transition, description, parameters and ranges.
local pv = table.concat(transitions.preview(acc, nil), '\n')
check(pv:find('Accordion', 1, true) ~= nil and pv:find('Parameters (', 1, true) ~= nil,
  'preview: name and parameters')
check(pv:find('pleats — integer, default 4 [1..12]', 1, true) ~= nil,
  'preview: integer parameter with default and range')
check(pv:find('direction — vector, default -1, 0', 1, true) ~= nil,
  'preview: vector parameter')

-- :Wc3TransitionsLast reopens the kept transition with kept settings.
vim.api.nvim_win_set_buf(0, buf)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '', '' })
vim.api.nvim_win_set_cursor(0, { 1, 0 })
select_queue = { 'Insert script (jass)' }
input_queue = {}
picks = {}
transitions.last({ language = 'jass' })
vim.wait(15000, function()
  local t = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
  return t:find('ScreenTransitionStart()', 1, true) ~= nil
end, 25, false)
local last_text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
check(last_text:find('ScreenTransitionTime(2.5)', 1, true) ~= nil,
  'last: kept time used')
check(last_text:find('ScreenTransitionRealParam("pleats", 7)', 1, true) ~= nil,
  'last: kept parameters used')
check(#picks == 1, 'last: goes straight to the action menu')

-- Clear kept state; :Wc3TransitionsLast with none says so.
os.remove(kept_file)
notices = {}
transitions.last({})
check(noted('no transition used yet'), 'last: nothing kept is reported')

-- Bad language and unknown name are reported.
notices = {}
transitions.open({ name = 'Accordion', language = 'lua', buf = buf, catalogue = cat })
check(noted('language is jass or zinc'), 'bad language refused')
transitions.open({ name = 'NoSuchTransition', buf = buf, catalogue = cat })
check(noted('no transition "NoSuchTransition"'), 'unknown name reported')

vim.ui.input, vim.ui.select, vim.notify = orig_input, orig_select, orig_notify
finish()
