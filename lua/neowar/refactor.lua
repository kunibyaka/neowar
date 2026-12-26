-- Refactorings and block auto-closing over `QUERY.CONTENT`, the same
-- queries as `registerRefactors` / `registerCloseBlocks` in the VS Code
-- extension (and `server/src/refactor.rs`, `index.rs` here).
--
-- Move to File, Extract to Function, Extract to Local and Inline work
-- only on JASS (vJASS) files; the server gives the new texts of every
-- file they change, and this module applies them to loaded buffers or
-- writes them to disk. The editor's code actions and the `:Wc3Refactor*`
-- commands share these entry points.

local protocol = require('neowar.protocol')
local server = require('neowar.server')
local util = require('neowar.util')

local pick = require('neowar.pick')

local M = {}

local Q = protocol.QUERY
local FIX_TIMEOUT = 300000 -- mirrors `FIX_TIMEOUT_MS` in extension.js
local CLOSE_LANGS = { jass = true, vjass = true, zinc = true, lua = true, angelscript = true }

local function cfg()
  return require('neowar.config').get()
end

--- `vim.json.decode` gives JSON null as `vim.NIL` (truthy userdata);
--- drop those so `or` defaults and `if` checks behave as expected.
local function clean(v)
  if type(v) ~= 'table' then return v end
  local out = {}
  for k, item in pairs(v) do
    if item ~= vim.NIL then out[k] = clean(item) end
  end
  return out
end

local function decode(answer)
  if not answer or not answer.text or answer.text == '' then return nil end
  local ok, v = pcall(vim.json.decode, answer.text)
  if ok and type(v) == 'table' then return clean(v) end
  return nil
end

--- Ask `QUERY.CONTENT` synchronously (main loop only; `server.wait_for`
--- pumps uv timers and scheduled callbacks).
function M.content(id, line, character, text, timeout_ms)
  local timeout = timeout_ms or cfg().query_timeout_ms
  local answer = server.wait_for(function(cb)
    server.query(Q.CONTENT, id, line, character, text, timeout, cb)
  end, timeout + 1000)
  return decode(answer and answer[1])
end

local function content_async(id, line, character, text, cb, timeout_ms)
  server.query(Q.CONTENT, id, line, character, text, timeout_ms or cfg().query_timeout_ms,
    function(answer) cb(decode(answer)) end)
end

--- Async `QUERY.CONTENT` (never blocks the editor; stubbable in tests).
function M.content_async(id, line, character, text, cb, timeout_ms)
  return content_async(id, line, character, text, cb, timeout_ms)
end

local function warn(prefix, v)
  local reason = (type(v) == 'table' and v.error) or 'the language server did not answer'
  util.notify(prefix .. ': ' .. tostring(reason), vim.log.levels.WARN)
end

local function valid_name(name)
  return type(name) == 'string' and name:match('^[A-Za-z][A-Za-z0-9_]*$') ~= nil
end

local function rel(path, root)
  if root and path:sub(1, #root) == root and path:sub(#root + 1, #root + 1) == '/' then
    return path:sub(#root + 2)
  end
  return path
end

--- Put the server's new full text into a loaded buffer (left unsaved,
--- as the extension's WorkspaceEdit does), or write it to disk.
function M.set_text(path, text, buf_hint)
  if not path or type(text) ~= 'string' then return end
  local buf = nil
  if buf_hint and vim.api.nvim_buf_is_valid(buf_hint)
    and vim.api.nvim_buf_get_name(buf_hint) == path then
    buf = buf_hint
  else
    local found = util.buf_for_file(path)
    if found ~= -1 and vim.api.nvim_buf_is_loaded(found) then buf = found end
  end
  local lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
  if lines[#lines] == '' then lines[#lines] = nil end
  if buf then
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modified = true
  else
    util.write_file(path, text)
  end
  return buf
end

local function cursor_at(buf, line, name, from_end)
  if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_win_is_valid(0) then return end
  local text = vim.api.nvim_buf_get_lines(buf, line, line + 1, false)[1] or ''
  local found = nil
  if from_end then
    local i = 1
    while true do
      local s, e = text:find(name, i, true)
      if not s then break end
      found = s
      i = e + 1
    end
  else
    found = text:find(name, 1, true)
  end
  local col = found and (found - 1) or 0
  local win = vim.fn.bufwinid(buf)
  if win ~= -1 then vim.api.nvim_set_current_win(win) end
  pcall(vim.api.nvim_win_set_cursor, 0, { line + 1, col })
end

-- ------------------------------------------------------------ LSP actions

local function wants(only, kind)
  if not only or #only == 0 then return true end
  for _, k in ipairs(only) do
    if type(k) == 'string' and (kind == k or vim.startswith(kind, k .. '.')) then
      return true
    end
  end
  return false
end

local function action_for(task, v, uri)
  local args = { uri, task.which }
  for _, extra in ipairs(task.args or {}) do args[#args + 1] = extra end
  local action = {
    title = task.title,
    kind = task.kind,
    command = { title = task.title, command = 'neowar.refactor', arguments = args },
  }
  if not v or v.error then
    action.disabled = { reason = (v and v.error) or 'the language server did not answer' }
  end
  return action
end

--- The refactor code actions for `params` (LSP `textDocument/codeAction`).
--- Calls `cb(actions)` once every needed probe has answered.
function M.code_actions(params, doc, cb)
  if not doc or doc.lang ~= 'jass' or doc.path == '' then
    cb({})
    return
  end
  local range = params.range or { start = { line = 0, character = 0 }, ['end'] = { line = 0, character = 0 } }
  local only = params.context and params.context.only
  local empty = range.start.line == range['end'].line
    and range.start.character == range['end'].character
  local last = range['end'].line
  if range['end'].character == 0 and last > range.start.line then last = last - 1 end
  last = math.max(range.start.line, last)

  local tasks = {}
  if wants(only, 'refactor.move.file') then
    tasks[#tasks + 1] = {
      which = 'move', kind = 'refactor.move.file', title = 'Move to File…',
      line = range.start.line, character = 0, text = 'movable',
      args = { range.start.line },
    }
  end
  if not empty and wants(only, 'refactor.extract.function') then
    tasks[#tasks + 1] = {
      which = 'extract_function', kind = 'refactor.extract.function',
      title = 'Extract to Function…', line = range.start.line, character = 0,
      text = tostring(last), args = { range.start.line, last },
    }
  end
  if not empty and wants(only, 'refactor.extract.local') then
    tasks[#tasks + 1] = {
      which = 'extract_local', kind = 'refactor.extract.local',
      title = 'Extract to Local…', line = range.start.line,
      character = range.start.character,
      text = ('extractable local\n%d %d'):format(range['end'].line, range['end'].character),
      args = {
        { line = range.start.line, character = range.start.character },
        range['end'].line, range['end'].character,
      },
    }
  end
  if range.start.line == range['end'].line and wants(only, 'refactor.inline') then
    tasks[#tasks + 1] = {
      which = 'inline', kind = 'refactor.inline', title = 'Inline',
      line = range.start.line, character = range.start.character,
      text = 'inlinable',
      args = { { line = range.start.line, character = range.start.character } },
    }
  end
  if #tasks == 0 then
    cb({})
    return
  end
  local uri = params.textDocument.uri
  local id = doc.id
  local results, pending = {}, #tasks
  for i, task in ipairs(tasks) do
    content_async(id, task.line, task.character, task.text, function(v)
      if task.which == 'move' and v and v.name then
        task.title = "Move '" .. v.name .. "' to File…"
        task.args[2] = v.name
      elseif task.which == 'inline' and v and v.name then
        if v.kind == 'local' then task.title = "Inline Local '" .. v.name .. "'"
        elseif v.kind == 'call' then task.title = "Inline Call of '" .. v.name .. "'"
        elseif v.kind == 'function' then task.title = "Inline All Calls of '" .. v.name .. "'" end
      end
      results[i] = action_for(task, v, uri)
      pending = pending - 1
      if pending == 0 then cb(results) end
    end)
  end
end

--- Run an LSP code action's command: `arguments = {uri, which, ...}`.
function M.execute(args)
  if type(args) ~= 'table' then return end
  local uri, which = args[1], args[2]
  local bufnr = uri and vim.uri_to_bufnr(uri) or vim.api.nvim_get_current_buf()
  if which == 'move' then
    return M.move_to_file({ buf = bufnr, line = args[3], name = args[4] })
  elseif which == 'extract_function' then
    return M.extract_function({ buf = bufnr, first = args[3], last = args[4], name = args[5] })
  elseif which == 'extract_local' then
    local pos = args[3] or {}
    return M.extract_local({
      buf = bufnr,
      start = { line = pos.line or 0, character = pos.character or 0 },
      ['end'] = { line = args[4] or 0, character = args[5] or 0 },
      name = args[6],
    })
  elseif which == 'inline' then
    local pos = args[3] or {}
    return M.inline({ buf = bufnr, position = pos })
  end
end

-- ------------------------------------------------------------ Refactorings

--- `:Wc3RefactorMove [name] [file]`: move a top-level declaration to
--- another file of the project's code.
function M.move_to_file(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) then return end
  local id = util.id_and_path(vim.api.nvim_buf_get_name(buf))
  local line = opts.line or math.max(0, vim.api.nvim_win_get_cursor(0)[1] - 1)
  local name = opts.name
  if not name then
    local v = M.content(id, line, 0, 'movable')
    if not v or not v.name then return warn('Move to File', v) end
    name = v.name
  end
  local function finish(to)
    if not to or to == '' then return end
    local v = M.content(id, 0, 0, 'move\n' .. name .. '\n' .. to, FIX_TIMEOUT)
    if not v then return warn('Move to File', v) end
    if v.error then return warn('Move to File', v) end
    M.set_text(v.from, v.from_text, buf)
    M.set_text(v.to, v.to_text)
    util.info(('WC3: Move to File: moved %s (%s lines) to %s')
      :format(name, tostring(v.lines or 0), rel(v.to, v.root)))
  end
  if opts.to then
    finish(opts.to)
    return
  end
  local t = M.content(id, 0, 0, 'move targets') or {}
  local root = t.root or util.dirname(id)
  local items = {}
  for _, f in ipairs(t.files or {}) do
    items[#items + 1] = { label = rel(f, root), path = f }
  end
  items[#items + 1] = { label = 'New file…', new = true }
  items[#items + 1] = { label = 'Choose a file…', choose = true }
  pick.select(items, {
    prompt = "Move '" .. name .. "' to File",
    format_item = function(it) return it.label end,
    preview = function(it)
      if not it.path then return { it.label } end
      local text = util.read_file(it.path) or ''
      local lines = vim.split(text:gsub('\r\n', '\n'), '\n', { plain = true })
      if #lines > 200 then
        local keep = vim.list_slice(lines, 1, 200)
        keep[#keep + 1] = ('… (%d more lines)'):format(#lines - 200)
        lines = keep
      end
      return lines
    end,
    preview_title = 'Target file',
  }, function(choice)
    if not choice then return end
    if choice.new then
      vim.ui.input({
        prompt = "Move '" .. name .. "' to a new file",
        default = util.join(util.dirname(id), name .. '.j'),
        completion = 'file',
      }, finish)
    elseif choice.choose then
      vim.ui.input({
        prompt = "Move '" .. name .. "' to",
        default = root,
        completion = 'file',
      }, finish)
    else
      finish(choice.path)
    end
  end)
end

--- `:Wc3RefactorExtractFunction`: selected lines → a new function above.
function M.extract_function(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) then return end
  local id = util.id_and_path(vim.api.nvim_buf_get_name(buf))
  local first, last = opts.first, opts.last
  if first == nil then
    first = vim.fn.line("'<") - 1
    last = vim.fn.line("'>") - 1
  end
  if not first or not last or last < first then
    return util.notify('WC3: Extract to Function: select the lines first.', vim.log.levels.WARN)
  end
  local function finish(name)
    if not valid_name(name) then
      vim.ui.input({
        prompt = 'Extract to Function: the new function name',
        default = opts.name or '',
      }, function(v)
        if valid_name(v) then finish(v) end
      end)
      return
    end
    local v = M.content(id, first, 0, ('extract\n%d\n%s'):format(last, name), FIX_TIMEOUT)
    if not v then return warn('Extract to Function', v) end
    if v.error then return warn('Extract to Function', v) end
    local target = M.set_text(id, v.text, buf) or buf
    cursor_at(target, v.line or 0, name)
    util.info("WC3: Extract to Function: '" .. name .. "'")
  end
  if opts.name and valid_name(opts.name) then
    finish(opts.name)
    return
  end
  local probe = M.content(id, first, 0, 'extractable\n' .. last)
  if not probe or probe.error then return warn('Extract to Function', probe) end
  local takes = probe.params and #probe.params > 0
    and ('takes ' .. table.concat(probe.params, ', ')) or 'takes nothing'
  vim.ui.input({
    prompt = ('Extract to Function: name (%s, returns %s)')
      :format(takes, probe.returns or 'nothing'),
    default = probe.name or '',
  }, function(name)
    if valid_name(name) then finish(name) end
  end)
end

--- 0-based UTF-16 column of a 1-based byte column on `line`.
local function utf16_col(buf, line, byte_col)
  local text = vim.api.nvim_buf_get_lines(buf, line, line + 1, false)[1] or ''
  return vim.str_utfindex(text, 'utf-8', byte_col, true)
end

--- `:Wc3RefactorExtractLocal`: selected expression → a local above.
function M.extract_local(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) then return end
  local id = util.id_and_path(vim.api.nvim_buf_get_name(buf))
  local start, stop = opts.start, opts['end']
  if not start then
    local line = vim.fn.line("'<") - 1
    start = { line = line, character = utf16_col(buf, line, vim.fn.col("'<") - 1) }
  end
  if not stop then
    local line = vim.fn.line("'>") - 1
    -- `'>` is 1-based inclusive; as a 0-based byte offset it is the
    -- exclusive end the query wants.
    stop = { line = line, character = utf16_col(buf, line, vim.fn.col("'>")) }
  end
  local q = ('extractable local\n%d %d'):format(stop.line, stop.character)
  local function finish(name)
    if not valid_name(name) then
      vim.ui.input({
        prompt = 'Extract to Local: the local name',
        default = opts.name or '',
      }, function(v)
        if valid_name(v) then finish(v) end
      end)
      return
    end
    local v = M.content(id, start.line, start.character,
      ('extract local\n%d %d\n%s'):format(stop.line, stop.character, name), FIX_TIMEOUT)
    if not v then return warn('Extract to Local', v) end
    if v.error then return warn('Extract to Local', v) end
    local target = M.set_text(id, v.text, buf) or buf
    cursor_at(target, v.line or 0, name, true)
    util.info("WC3: Extract to Local: '" .. name .. "'")
  end
  if opts.name and valid_name(opts.name) then
    finish(opts.name)
    return
  end
  local probe = M.content(id, start.line, start.character, q)
  if not probe or probe.error then return warn('Extract to Local', probe) end
  vim.ui.input({
    prompt = 'Extract to Local: the local name (' .. tostring(probe.type or '?') .. ')',
    default = probe.name or '',
  }, function(name)
    if valid_name(name) then finish(name) end
  end)
end

--- `:Wc3RefactorInline`: inline a local, a call or all calls of a function.
function M.inline(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) then return end
  local id = util.id_and_path(vim.api.nvim_buf_get_name(buf))
  local pos = opts.position or { line = vim.api.nvim_win_get_cursor(0)[1] - 1,
    character = vim.api.nvim_win_get_cursor(0)[2] }
  local v = M.content(id, pos.line, pos.character, 'inline', FIX_TIMEOUT)
  if not v then return warn('Inline', v) end
  if v.error then return warn('Inline', v) end
  for _, f in ipairs(v.files or {}) do
    M.set_text(f.path, f.text, f.path == id and buf or nil)
  end
  local msg = ('WC3: Inline: %s inlined'):format(tostring(v.count or 0))
  if type(v.kept) == 'table' and #v.kept > 0 then
    msg = msg .. (' (%s kept)'):format(table.concat(v.kept, '; '))
  end
  if not v.removed then msg = msg .. ("; '" .. tostring(v.name) .. "' stays") end
  util.info(msg)
  return v
end

-- ------------------------------------------------------------ Close blocks
--
-- As `registerCloseBlocks` in extension.js: watch Enter in insert mode,
-- let it insert its newline (and any indent/auto-pair plugin act) first,
-- then ask the server (`close`) for the opener on the line the cursor
-- left and add what it lacks (a missing `then`/`do`, the closer). The
-- languages have no Neovim indent script, so the inside of an opener is
-- indented one unit here too (whether its closer is new or already
-- below; an auto-pair's `{` Enter gets its inside and `}` indented). No
-- `<CR>` mapping: a plain Enter and other plugins' Enter mappings stay
-- exactly as they are.

local pending = {} -- buf -> {id, line, col, count, opener} at Enter

local INDENT_LANGS = { jass = true, vjass = true, zinc = true, angelscript = true }

--- Whether the line opens a block whose contents are indented under it:
--- the languages have no Neovim indent script, so Enter after such a line
--- would otherwise stay at the opener's indent (even when its closer is
--- already written further down).
local function opens_block(line)
  local t = (line or ''):match('^%s*(.-)%s*$') or ''
  if t == '' then return false end
  if t:sub(1, 3) == '//!' then return t:match('^//!%s*textmacro') ~= nil end
  if t:sub(1, 2) == '//' then return false end
  if t:match('then$') or t == 'else' or t == 'loop' or t == 'globals' then
    return true
  end
  local mods = {
    private = true, public = true, protected = true, static = true,
    const = true, constant = true, shared = true,
  }
  local body = t
  while true do
    local word, rest = body:match('^(%a+)%s+(.*)$')
    if not word or not mods[word] then break end
    body = rest
  end
  if body:match('^function%s') or body:match('^method%s') or body:match('^operator%s')
    or body:match('^struct%s') or body:match('^library%s') or body:match('^scope%s')
    or body:match('^module%s') or body:match('^interface%s') then
    return true
  end
  if t:match('{[ \t]*$') then return true end
  if not t:match('[;}]$')
    and (t:match('^if%s*%(') or t:match('^else%s+if%s*%(') or t:match('^for%s*%(')
      or t:match('^while%s*%(') or t:match('^switch%s*%(')) then
    return true
  end
  return false
end
M.opens_block = opens_block

--- A line that may open a block (also the incomplete `if x` that the
--- server's `close` turns into `if x then`): only these ask the server,
--- so Enter anywhere else never waits on it.
local function potential_opener(line)
  if opens_block(line) then return true end
  local mods = {
    private = true, public = true, protected = true, static = true,
    const = true, constant = true, shared = true,
  }
  local body = (line or ''):match('^%s*(.-)%s*$') or ''
  while true do
    local word, rest = body:match('^(%a+)%s+(.*)$')
    if not word or not mods[word] then break end
    body = rest
  end
  local first = body:match('^(%a+)') or ''
  return first == 'if' or first == 'elseif' or first == 'else' or first == 'for'
    or first == 'while' or first == 'switch' or first == 'loop' or first == 'do'
    or first == 'repeat' or first == 'function' or first == 'method'
    or first == 'struct' or first == 'library' or first == 'scope'
    or first == 'module' or first == 'interface' or first == 'class'
    or first == 'namespace' or first == 'globals'
end

local function indent_unit(buf)
  local sw = vim.bo[buf].shiftwidth
  if not sw or sw == 0 then sw = vim.bo[buf].tabstop or 4 end
  return vim.bo[buf].expandtab and string.rep(' ', sw) or '\t'
end

local function set_indent(buf, row, text, cursor_here)
  vim.api.nvim_buf_set_lines(buf, row, row + 1, false, { text })
  if cursor_here then
    local win = vim.fn.bufwinid(buf)
    if win ~= -1 then
      local cur = vim.api.nvim_win_get_cursor(win)
      if cur[1] - 1 == row then
        pcall(vim.api.nvim_win_set_cursor, win, { row + 1, #text })
      end
    end
  end
end

--- Remember the cursor's line when Enter is pressed in insert mode.
--- `buf` may be given instead of the key, for callers/tests.
function M.record_enter(buf)
  if not cfg().close_blocks then return end
  buf = buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  if not CLOSE_LANGS[vim.bo[buf].filetype] then return end
  if vim.fn.pumvisible() ~= 0 then return end
  local win = -1
  if vim.api.nvim_get_current_buf() == buf then
    win = 0
  else
    win = vim.fn.bufwinid(buf)
    if win == -1 then return end
  end
  local pos = vim.api.nvim_win_get_cursor(win)
  local line, col = pos[1] - 1, pos[2]
  local opener = vim.api.nvim_buf_get_lines(buf, line, line + 1, false)[1] or ''
  local id = util.id_and_path(vim.api.nvim_buf_get_name(buf))
  if id == '' or server.state.tracked[id] == nil then return end
  pending[buf] = {
    id = id, line = line, col = col, opener = opener,
    count = vim.api.nvim_buf_line_count(buf),
  }
end

--- After the newline landed (`TextChangedI`): if the Enter gave a blank
--- line after its line, add the missing insert and/or closer there, and
--- indent what the languages have no indent script for.
function M.complete_enter(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local p = pending[buf]
  if not p then return end
  pending[buf] = nil
  if not cfg().close_blocks then return end
  if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local grew = #lines - p.count
  if grew <= 0 then return end
  if not lines[p.line + 1] or lines[p.line + 1] ~= p.opener:sub(1, p.col) then return end
  local ft = vim.bo[buf].filetype
  local can_indent = INDENT_LANGS[ft] == true
  local unit = indent_unit(buf)
  if not vim.bo[buf].modifiable then return end
  -- An auto-pair's Enter (`{` between its braces expands to `{`, a line,
  -- `}` in some plugins): keep its split, indent the inside one unit and
  -- the closer at the opener's indent.
  if grew ~= 1 and grew ~= 2 then return end
  if grew == 2 then
    if not can_indent then return end
    local opener_now = lines[p.line + 1]
    local inner = lines[p.line + 2]
    local close_line = lines[p.line + 3]
    if not inner or not inner:match('^[ \t]*$') or not close_line then return end
    if not opener_now:match('{[ \t]*$') then return end
    local trimmed = close_line:match('^%s*(.-)$') or ''
    if trimmed:sub(1, 1) ~= '}' then return end
    local base = opener_now:match('^[ \t]*') or ''
    local indent = base .. unit
    local win = vim.fn.bufwinid(buf)
    if inner ~= indent then
      vim.api.nvim_buf_set_lines(buf, p.line + 1, p.line + 2, false, { indent })
    end
    local fixed_close = base .. trimmed
    if close_line ~= fixed_close then
      vim.api.nvim_buf_set_lines(buf, p.line + 2, p.line + 3, false, { fixed_close })
    end
    if win ~= -1 then
      local cur = vim.api.nvim_win_get_cursor(win)
      if cur[1] - 1 == p.line + 1 and cur[2] == #inner then
        pcall(vim.api.nvim_win_set_cursor, win, { p.line + 2, #indent })
      end
    end
    return
  end
  -- grew == 1: one new line; it has to be blank (Enter at end / tail of
  -- spaces, not a split in the middle of code).
  if grew ~= 1 then return end
  local new_line = lines[p.line + 2]
  if not new_line or not new_line:match('^[ \t]*$') then return end
  local opener_now = lines[p.line + 1]
  local opens = can_indent and opens_block(opener_now)
  -- Lines that cannot open anything (calls, locals, closers, blanks…)
  -- never wait on the server: their Enter is done here.
  if can_indent and not opens and not potential_opener(opener_now) then return end
  local base = opener_now:match('^[ \t]*') or ''
  local indent = base .. unit
  if opens and new_line ~= indent then
    set_indent(buf, p.line + 1, indent, true)
  end
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  local id, line0 = p.id, p.line
  -- The `close` query is async: a slow server never freezes Enter. If the
  -- user typed or moved before its answer, the buffer's tick changed and
  -- nothing is touched.
  M.content_async(id, line0, 0, 'close', function(v)
    if type(v) ~= 'table' then return end
    if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
      return
    end
    if vim.api.nvim_buf_get_changedtick(buf) ~= tick then return end
    local ls = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    if ls[line0 + 1] ~= opener_now then return end
    local nl = ls[line0 + 2]
    if not nl or not nl:match('^[ \t]*$') then return end
    local patched = opener_now
    if type(v.insert) == 'string' and v.insert ~= '' and type(v.at) == 'number' then
      local ok, byte = pcall(vim.str_byteindex, opener_now, 'utf-8', v.at, false)
      if ok then
        patched = opener_now:sub(1, byte) .. v.insert .. opener_now:sub(byte + 1)
      end
    end
    local closer = type(v.closer) == 'string' and v.closer or ''
    if patched == opener_now and closer == '' then return end
    if not vim.bo[buf].modifiable then return end
    local win = vim.fn.bufwinid(buf)
    if win ~= -1 then
      local cur = vim.api.nvim_win_get_cursor(win)
      if cur[1] - 1 ~= line0 + 1 then return end
    end
    local base2 = patched:match('^[ \t]*') or ''
    local indent2 = base2 .. unit
    local opens2 = can_indent and opens_block(patched)
    if patched ~= opener_now then
      vim.api.nvim_buf_set_lines(buf, line0, line0 + 1, false, { patched })
    end
    if closer == '' then
      if opens2 and nl ~= indent2 then
        set_indent(buf, line0 + 1, indent2, true)
      end
      return
    end
    -- The new line is the row line0 + 1 (0-based): put the inner indent
    -- there and the closer at the opener's indent under it, cursor inside.
    vim.api.nvim_buf_set_lines(buf, line0 + 1, line0 + 2, false, { indent2, base2 .. closer })
    if win ~= -1 then
      pcall(vim.api.nvim_win_set_cursor, win, { line0 + 2, #indent2 })
    end
  end, 5000)
end

--- Hooks installed once on the first attach (when `close_blocks` is on).
function M.install()
  if M._installed or not cfg().close_blocks then return end
  M._installed = true
  vim.on_key(function(key, typed)
    if key ~= '\r' and typed ~= '\r' then return end
    local mode = vim.api.nvim_get_mode().mode
    if mode:sub(1, 1) ~= 'i' then return end
    pcall(M.record_enter)
  end)
  local group = vim.api.nvim_create_augroup('neowar_close_blocks', { clear = true })
  vim.api.nvim_create_autocmd('TextChangedI', {
    group = group,
    callback = function()
      pcall(M.complete_enter, vim.api.nvim_get_current_buf())
    end,
  })
  vim.api.nvim_create_autocmd('InsertLeave', {
    group = group,
    callback = function(a)
      -- Deferred so a TextChangedI still in flight sees an Enter just typed.
      vim.schedule(function()
        if pending[a.buf] then pending[a.buf] = nil end
      end)
    end,
  })
  vim.api.nvim_create_autocmd({ 'BufLeave', 'BufWipeout' }, {
    group = group,
    callback = function(a)
      pending[a.buf] = nil
    end,
  })
end

--- First attach: install the hooks. (No buffer-local `<CR>` mapping is
--- set: normal Enter, indentation and auto-pair plugins are untouched.)
function M.on_attach(_buf)
  M.install()
end

return M
