-- AngelScript/UjAPI API reference (`:Wc3AsApi [query]`): the add-on
-- types and functions UjAPI's AngelScript engine registers (from
-- as-cpp/`wc3::register`: string, array, dictionary, table, any,
-- datetime, ref, weakref, grid, math) and UjAPI's own functions.

local util = require('neowar.util')
local pick = require('neowar.pick')

local M = {}

local function trim(s) return (s or ''):match('^%s*(.-)%s*$') end

local function lower(s) return tostring(s or ''):lower() end

local ENTRIES = {
  -- AngelScript add-ons.
  {
    name = 'string', kind = 'class', insert = 'string',
    summary = 'built-in string (scriptstdstring)',
    signature = 'string s = "text";',
    doc = {
      'AngelScript string add-on registered by UjAPI.',
      'Common methods: length(), isEmpty(), substr(start, count),',
      'findFirst/findLast/findFirstOf/findLastOf, split(delimiter),',
      'toUpper(), toLower(), insert(pos, other), erase(pos, count).',
      'Operators: +, +=, ==, !=, <, [], =; implicit int/float/bool conversions.',
    },
  },
  {
    name = 'array', kind = 'class', insert = 'array<',
    summary = 'dynamic array<T> (scriptarray)',
    signature = 'array<int> a; // array<T>',
    doc = {
      'AngelScript array<T> add-on.',
      'length(), resize(n), insertAt(i, v), insertLast(v), insertFirst(v),',
      'removeAt(i), removeLast(), removeFirst(), sortAsc(), sortDesc(),',
      'reverse(), find(v), find(start, v), isEmpty(), opIndex(i), opAssign.',
    },
  },
  {
    name = 'dictionary', kind = 'class', insert = 'dictionary',
    summary = 'string-keyed dictionary (scriptdictionary)',
    signature = 'dictionary d;',
    doc = {
      'AngelScript dictionary add-on; UjAPI also registers int/uint keys',
      'and int64 values (set/get overloads).',
      'set(key, value), get(key, out value) returns bool, exists(key),',
      'delete(key), deleteAll(), getKeys() -> array<string>@, getSize(),',
      'isEmpty(), opIndex(key).',
    },
  },
  {
    name = 'table', kind = 'class', insert = 'table',
    summary = 'UjAPI dictionary add-on with uint64 keys',
    signature = 'table t;',
    doc = {
      'UjAPI registers `table` (its scripttable add-on): a dictionary',
      'that also takes uint64 header keys; string/int/uint set/get',
      'overloads are registered alongside. Configured in as-cpp/cpp/ujapi.cpp.',
    },
  },
  {
    name = 'any', kind = 'class', insert = 'any',
    summary = 'holds a value of any type (scriptany)',
    signature = 'any@ v = any(); v.store(42);',
    doc = {
      'AngelScript any add-on: store(@in value), retrieve(@out value) bool,',
      'empty() bool, reset(), opAssign/opCast helpers.',
    },
  },
  {
    name = 'datetime', kind = 'class', insert = 'datetime',
    summary = 'date/time type (scriptdatetime)',
    signature = 'datetime dt;',
    doc = {
      'AngelScript datetime add-on (UjAPI registers it).',
      'Constructors from y/m/d h:m:s:ms, arithmetic, comparisons,',
      'getYear/getMonth/getDay/getWeekDay/getHour/getMinute/getSecond/',
      'getMillisecond/getTimeStamp, format(fmt), toString().',
    },
  },
  {
    name = 'ref', kind = 'class', insert = 'ref@',
    summary = 'strong reference wrapper',
    signature = 'ref@ r = @obj;',
    doc = {
      'Keeps the referenced object alive while the ref exists;',
      'get() returns the handle. Use `weakref@` for a non-owning one.',
    },
  },
  {
    name = 'weakref', kind = 'class', insert = 'weakref@',
    summary = 'weak reference wrapper',
    signature = 'weakref@ w = weakref(obj);',
    doc = {
      'Does not keep the referenced object alive; get() returns null',
      'once the object is destroyed.',
    },
  },
  {
    name = 'grid', kind = 'class', insert = 'grid<',
    summary = '2D grid<T> (scriptgrid)',
    signature = 'grid<int> g(4, 4); // grid<T>',
    doc = {
      'AngelScript grid<T> add-on (UjAPI registers it with the generic',
      'calling convention): width(), height(), resize(w, h),',
      'opIndex(x, y), plus value-type methods.',
    },
  },
  {
    name = 'math', kind = 'namespace', insert = '',
    summary = 'math add-on functions',
    signature = 'float x = sqrt(2.0f);',
    doc = {
      'AngelScript math add-on: abs, sqrt, pow, sin/cos/tan, asin/acos/atan/atan2,',
      'log/log10/exp, floor/ceil/round, min/max/clamp/lerp/fmod, constants.',
      'UjAPI also registers its IEEE helpers and closeTo in cpp/ujapi.cpp.',
    },
  },
  {
    name = 'float', kind = 'type', insert = 'float',
    summary = '32-bit float (JASS real)',
    signature = 'float f = 1.5f;',
    doc = { 'JASS `real` is registered as `float` by as-cpp.', 'Literals: 1.5f; doubles use double.' },
  },
  {
    name = 'int', kind = 'type', insert = 'int',
    summary = '32-bit signed integer (JASS integer)',
    signature = 'int i = 42;',
    doc = { 'JASS `integer` is registered as `int`.', 'Other integer types: int8/int16/int32/int64, uint8/uint16/uint32/uint64.' },
  },
  {
    name = 'bool', kind = 'type', insert = 'bool',
    summary = 'boolean (JASS boolean)',
    signature = 'bool b = true;',
    doc = { 'JASS `boolean` is registered as `bool`.' },
  },
  {
    name = 'uint', kind = 'type', insert = 'uint',
    summary = 'unsigned 32-bit integer',
    signature = 'uint u = 0;',
    doc = { 'Unsigned types: uint, uint8, uint16, uint32, uint64.' },
  },
  {
    name = 'CallbackFunc', kind = 'funcdef', insert = 'CallbackFunc@',
    summary = 'void() callback handle',
    signature = 'funcdef void CallbackFunc();',
    doc = { 'JASS `code` maps to CallbackFunc@ (a void() callback);', 'used by GetCallbackAddress and JASS callback parameters.' },
  },
  {
    name = 'BoolexprFunc', kind = 'funcdef', insert = 'BoolexprFunc@',
    summary = 'bool() condition/filter callback',
    signature = 'funcdef bool BoolexprFunc();',
    doc = { 'JASS condition/filter `code` maps to BoolexprFunc@;', 'used by GetBoolexprAddress and Condition/Filter parameters.' },
  },
  {
    name = 'coroutine', kind = 'funcdef', insert = 'coroutine@',
    summary = 'void(dictionary@) coroutine handle',
    signature = 'funcdef void coroutine(dictionary@);',
    doc = { 'Used by createThread/createCoRoutine; yield() suspends.' },
  },
  {
    name = 'niltype', kind = 'class', insert = 'niltype',
    summary = 'type of JASS `nil`',
    signature = 'niltype n = nil;',
    doc = { 'Every handle type has `nil` (niltype) as its null/empty value;', 'handles are value types in UjAPI\'s AngelScript (int-constructible, compared with nil).' },
  },
  {
    name = 'handle', kind = 'class', insert = 'handle',
    summary = 'base handle type',
    signature = 'handle h;',
    doc = { 'Base value type for JASS handles (unit, widget, agent, ...).', 'A handle is 4-byte id-backed; converts to its parents, string and nil.' },
  },
  {
    name = 'Jass', kind = 'namespace', insert = 'Jass::',
    summary = 'namespace of JASS natives and globals',
    signature = 'Jass::CreateUnit(...)',
    doc = {
      'JASS natives, Blizzard.j functions and globals are registered in',
      '`namespace Jass` inside the script engine. In AngelScript write',
      '`Jass::KillUnit(u)`, `Jass::bj_MAX_PLAYERS`, `Jass::TriggerSleepAction(1.0)`',
      '(unless a local `using namespace Jass;` is in effect).',
      'The `[as] natives=` setting picks the JASS files whose natives/globals',
      'are registered there (default Scripts\\common.j, Scripts\\common.ai).',
    },
  },
  -- UjAPI's own functions (as-cpp/wc3.rs FUNCTIONS and STD).
  { name = 'yield', kind = 'function', insert = 'yield()', summary = 'suspend the current coroutine',
    signature = 'void yield()', doc = { 'UjAPI function: suspends the coroutine started by createThread/createCoRoutine.' } },
  { name = 'createThread', kind = 'function', insert = 'createThread(', summary = 'start a coroutine thread',
    signature = 'void createThread(coroutine@, dictionary@)', doc = { 'UjAPI: starts a coroutine; pass a `function(dictionary@)` and a dictionary.' } },
  { name = 'createCoRoutine', kind = 'function', insert = 'createCoRoutine(', summary = 'start a coroutine',
    signature = 'void createCoRoutine(coroutine@, dictionary@)', doc = { 'UjAPI: creates/runs a coroutine with a dictionary.' } },
  { name = 'print', kind = 'function', insert = 'print(', summary = 'print a string',
    signature = 'void print(const string &in)', doc = { 'UjAPI: prints a line to the game log.' } },
  { name = 'FourCC', kind = 'function', insert = 'FourCC(', summary = 'rawcode integer from four characters',
    signature = 'int FourCC(const string &in)', doc = { 'UjAPI: `FourCC("hfoo")`; JASS rawcodes can also be written as `\'hfoo\'`?', 'In as-cpp rawcode character literals (e.g. \'hfoo\') are also enabled.' } },
  { name = 'GetCallbackAddress', kind = 'function', insert = 'GetCallbackAddress(', summary = 'address of a callback',
    signature = 'int GetCallbackAddress(CallbackFunc@)', doc = { 'UjAPI: returns the callback address for a code handle.' } },
  { name = 'GetBoolexprAddress', kind = 'function', insert = 'GetBoolexprAddress(', summary = 'address of a boolexpr callback',
    signature = 'int GetBoolexprAddress(BoolexprFunc@)', doc = { 'UjAPI: returns the boolexpr callback address.' } },
  { name = 'std::sleep_ns', kind = 'function', insert = 'std::sleep_ns(', summary = 'sleep nanoseconds',
    signature = 'void sleep_ns(uint time)', doc = { 'UjAPI std:: sleep (nanoseconds).' } },
  { name = 'std::sleep_us', kind = 'function', insert = 'std::sleep_us(', summary = 'sleep microseconds',
    signature = 'void sleep_us(uint time)', doc = { 'UjAPI std:: sleep (microseconds).' } },
  { name = 'std::sleep_ms', kind = 'function', insert = 'std::sleep_ms(', summary = 'sleep milliseconds',
    signature = 'void sleep_ms(uint time)', doc = { 'UjAPI std:: sleep (milliseconds).' } },
  { name = 'std::sleep', kind = 'function', insert = 'std::sleep(', summary = 'sleep float/double seconds',
    signature = 'void sleep(float time)\nvoid sleep(double time)', doc = { 'UjAPI std:: sleep in seconds.' } },
  { name = 'std::command', kind = 'function', insert = 'std::command(', summary = 'run a console command',
    signature = 'void command(const string &in)', doc = { 'UjAPI: runs a game console command.' } },
  { name = 'std::enable_string_caching', kind = 'function', insert = 'std::enable_string_caching(', summary = 'toggle string caching',
    signature = 'void enable_string_caching(bool)', doc = { 'UjAPI: enables/disables AngelScript string caching.' } },
  { name = 'std::string::hash', kind = 'function', insert = 'std::string::hash(', summary = 'string hash (32-bit)',
    signature = 'int hash(const string &in)', doc = { 'UjAPI std::string hash helper.' } },
  { name = 'std::string::hash64', kind = 'function', insert = 'std::string::hash64(', summary = 'string hash (64-bit)',
    signature = 'int64 hash64(const string &in)', doc = { 'UjAPI std::string 64-bit hash helper.' } },
  { name = 'std::chrono::get_ns', kind = 'function', insert = 'std::chrono::get_ns()', summary = 'clock nanoseconds',
    signature = 'int64 get_ns()', doc = { 'UjAPI std::chrono clock.' } },
  { name = 'std::chrono::get_us', kind = 'function', insert = 'std::chrono::get_us()', summary = 'clock microseconds',
    signature = 'int64 get_us()', doc = { 'UjAPI std::chrono clock.' } },
  { name = 'std::chrono::get_ms', kind = 'function', insert = 'std::chrono::get_ms()', summary = 'clock milliseconds',
    signature = 'int64 get_ms()', doc = { 'UjAPI std::chrono clock.' } },
}

M.ENTRIES = ENTRIES

local function haystack(it)
  local parts = { it.name or '', it.kind or '', it.summary or '', it.signature or '', it.insert or '' }
  for _, l in ipairs(it.doc or {}) do parts[#parts + 1] = l end
  return lower(table.concat(parts, '\n'))
end

--- Entries matching every word of `query` (case-insensitive).
function M.search(query)
  local terms = {}
  for w in lower(trim(query)):gmatch('%S+') do terms[#terms + 1] = w end
  if #terms == 0 then return vim.deepcopy(ENTRIES) end
  local out = {}
  for _, it in ipairs(ENTRIES) do
    local hay = haystack(it)
    local ok = true
    for _, w in ipairs(terms) do
      if not hay:find(w, 1, true) then ok = false break end
    end
    if ok then out[#out + 1] = vim.deepcopy(it) end
  end
  return out
end

local function item_label(it)
  local kind = ('%-8s'):format(tostring(it.kind or '?'))
  local s = kind .. ' ' .. tostring(it.name or '?')
  if it.summary and it.summary ~= '' then s = s .. '  —  ' .. it.summary end
  return s
end

local function item_preview(it)
  local lines = {
    tostring(it.name or '?') .. '  —  ' .. tostring(it.kind or '?'),
    '',
    'name:    ' .. tostring(it.name or '?'),
    'kind:    ' .. tostring(it.kind or '?'),
  }
  if it.summary and it.summary ~= '' then lines[#lines + 1] = 'summary: ' .. it.summary end
  if it.signature and it.signature ~= '' then
    lines[#lines + 1] = ''
    lines[#lines + 1] = 'signature / usage:'
    for _, l in ipairs(vim.split(it.signature, '\n', { plain = true })) do
      lines[#lines + 1] = '  ' .. l
    end
  end
  if it.doc and #it.doc > 0 then
    lines[#lines + 1] = ''
    for _, l in ipairs(it.doc) do lines[#lines + 1] = tostring(l) end
  end
  lines[#lines + 1] = ''
  if it.insert and it.insert ~= '' then
    lines[#lines + 1] = 'Enter: insert ' .. it.insert .. ' at the cursor'
  else
    lines[#lines + 1] = 'Enter: (reference only)'
  end
  return lines
end

--- `:Wc3AsApi [query]`.
function M.open(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local query = trim(table.concat(args or {}, ' '))
  local items = M.search(query)
  if #items == 0 then
    return util.info(('WC3: no AngelScript API entries match %s.'):format(vim.inspect(query)))
  end
  pick.select(items, {
    prompt = ('WC3 AngelScript/UjAPI API — %d%s'):format(#items,
      query ~= '' and (' matching ' .. query) or ''),
    format_item = item_label,
    preview = item_preview,
    preview_title = 'AngelScript API',
  }, function(it)
    if not it then return end
    if it.insert and it.insert ~= '' then
      require('neowar.catalog').insert_text(it.insert, {
        message = 'WC3: inserted ' .. it.insert,
      })
    else
      util.info('WC3: ' .. tostring(it.name or '?') .. ' (reference only)')
    end
  end)
end

M._item_label = item_label
M._item_preview = item_preview

return M
