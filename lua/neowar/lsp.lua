-- neowar as an LSP server, in-process.
--
-- Neovim's built-in LSP client starts this module through
-- `vim.lsp.start({ cmd = function(dispatchers) ... end })`: the
-- returned RPC object translates LSP (already decoded by the client)
-- to the `wc3 server` binary protocol and back. That buys the full
-- ecosystem (completion engines, Trouble, goto/hover/rename defaults)
-- for a server that speaks no LSP at all.
--
-- Position encodings: the wc3 protocol counts UTF-16 units, so the
-- shim advertises exactly that (`positionEncodings = { 'utf-16' }`)
-- and Neovim converts buffer offsets for us. Diagnostics are *pushed*
-- (`textDocument/publishDiagnostics`) as `File` messages arrive —
-- including for project files never opened — exactly as the VS Code
-- extension applies them. Semantic tokens are served from the last
-- `File` for the document, with a short wait for the version being
-- edits-shaped, and refreshed by `workspace/semanticTokens/refresh`
-- when a newer `File` lands.

local protocol = require('neowar.protocol')
local server = require('neowar.server')
local util = require('neowar.util')
local lang = require('neowar.lang')
local manifest = require('neowar.manifest')
local events = require('neowar.events')

local pick = require('neowar.pick')

local M = {}

local Q = protocol.QUERY

local FADED = {
  ['unused-local'] = true, ['unused-assignment'] = true,
  ['unused-function'] = true, ['unused-global'] = true,
}

-- LSP SymbolKind numbers.
local SYMBOL_KIND = {
  function_ = 12, native = 12, global = 13, constant = 14, ['local'] = 13,
  parameter = 13, type = 5, library = 3, struct = 23, interface = 11,
  module = 2, method = 6, field = 8, namespace = 3, class = 5,
  enum = 10, ['enum member'] = 22, frame = 19, key = 20,
}
SYMBOL_KIND['function'] = 12

local COMPLETION_KIND = {
  function_ = 3, native = 3, method = 2, global = 6, constant = 12,
  ['local'] = 6, parameter = 6, type = 7, library = 9, struct = 7,
  interface = 8, module = 9, field = 5, namespace = 9, class = 7,
  enum = 13, ['enum member'] = 13,
}
COMPLETION_KIND['function'] = 3

local state = {
  dispatchers = nil,
  initialized = false,
  docs = {}, -- uri -> {id, path, lang, version, bufnr}
  by_id = {}, -- id -> uri
  pending_close = {}, -- id -> uv_timer
  buffered_files = {}, -- id -> msg (before initialized)
  refresh_timers = {}, -- uri -> uv_timer (semantic refresh debounce)
  folding_attempts = {}, -- uri@version -> count
  allsettings_hints = {}, -- uri -> {{line=, label=}}
  cancelled = {}, -- rpc tokens cancelled by the client
}

M._state = state

local function respond(cb, err, result)
  vim.schedule(function() cb(err, result) end)
end

local function lsp_range(r)
  return {
    start = { line = r[1], character = r[2] },
    ['end'] = { line = r[3], character = r[4] },
  }
end

local function to_location(l)
  return { uri = util.uri_of(l.id), range = lsp_range(l.range) }
end

local function symbol_kind(kind)
  return SYMBOL_KIND[kind] or 13
end

local function doc_of(uri)
  return state.docs[uri]
end

local function target(uri, pos)
  local doc = doc_of(uri)
  local id = doc and doc.id or util.id_and_path(uri)
  _ = id
  local real_id = doc and doc.id or (util.id_and_path(uri))
  return real_id, pos.line or 0, pos.character or 0
end

local function query(kind, uri, pos, text, timeout_ms, cb)
  local id, line, character = target(uri, pos)
  server.query(kind, id, line, character, text or '', timeout_ms, cb)
end

local function err_reply(msg)
  return { code = -32803, message = msg }
end

-- ------------------------------------------------------------ trees

local function range_contains(a, b) -- a, b: {sl,sc,el,ec}
  if b[1] < a[1] then return false end
  if b[1] == a[1] and b[2] < a[2] then return false end
  if b[3] > a[3] then return false end
  if b[3] == a[3] and b[4] > a[4] then return false end
  return true
end

local function range_union(a, b)
  local sl, sc, el, ec
  if a[1] < b[1] or (a[1] == b[1] and a[2] <= b[2]) then sl, sc = a[1], a[2] else sl, sc = b[1], b[2] end
  if a[3] > b[3] or (a[3] == b[3] and a[4] >= b[4]) then el, ec = a[3], a[4] else el, ec = b[3], b[4] end
  return { sl, sc, el, ec }
end

local function cmp_range(a, b)
  if a[1] ~= b[1] then return a[1] - b[1] end
  if a[2] ~= b[2] then return a[2] - b[2] end
  if a[3] ~= b[3] then return b[3] - a[3] end
  return b[4] - a[4]
end

--- A file's outline as a tree of blocks (`blockTree` in extension.js).
local function block_tree(list)
  local roots = {}
  local open = {}
  local items = {}
  for _, l in ipairs(list) do
    local range = l.block and range_union(l.block, l.range) or l.range
    items[#items + 1] = {
      name = l.name, detail = l.container, kind = symbol_kind(l.kind),
      range = lsp_range(range), selectionRange = lsp_range(l.range),
      _r = range,
    }
  end
  table.sort(items, function(a, b) return cmp_range(a._r, b._r) < 0 end)
  for _, s in ipairs(items) do
    while #open > 0 and not range_contains(open[#open]._r, s._r) do
      open[#open] = nil
    end
    s._r = nil
    if #open > 0 then
      local parent = open[#open]
      parent.children = parent.children or {}
      parent.children[#parent.children + 1] = s
    else
      roots[#roots + 1] = s
    end
    open[#open + 1] = s
  end
  return roots
end

--- A frame file's outline as a tree (`frameTree` in extension.js).
local function frame_tree(list)
  local roots = {}
  local seen = {} -- {{name=, node=}}
  local function find_parent(container)
    for i = #seen, 1, -1 do
      if seen[i].name == container then return seen[i].node end
    end
    return nil
  end
  for _, l in ipairs(list) do
    local node = {
      name = l.name, detail = '', kind = symbol_kind(l.kind),
      range = lsp_range(l.range), selectionRange = lsp_range(l.range),
      _r = l.range,
    }
    local parent = nil
    if l.container and l.container ~= '' then
      parent = find_parent(l.container)
      if not parent then
        parent = {
          name = l.container, detail = '', kind = 3,
          range = lsp_range(l.range), selectionRange = lsp_range(l.range),
          _r = l.range, children = {},
        }
        seen[#seen + 1] = { name = l.container, node = parent }
        roots[#roots + 1] = parent
      end
    end
    node._r = nil
    if parent then
      parent.children = parent.children or {}
      parent.children[#parent.children + 1] = node
      local pr = parent.range
      local union = range_union(
        { pr.start.line, pr.start.character, pr['end'].line, pr['end'].character },
        l.range)
      parent.range = lsp_range(union)
    else
      roots[#roots + 1] = node
    end
    seen[#seen + 1] = { name = l.name, node = node }
  end
  return roots
end

-- ------------------------------------------------------------ diagnostics

--- Buffer scheme of the All Settings view (`:Wc3AllSettings`).
M.ALLSETTINGS_SCHEME = 'wc3allsettings://'

local function publish(msg)
  local d = state.dispatchers
  if not d or not d.notification then return end
  local uri = util.uri_of(msg.id)
  local diagnostics = {}
  local suppress = uri:sub(1, #M.ALLSETTINGS_SCHEME) == M.ALLSETTINGS_SCHEME
  if not suppress then
    for _, diag in ipairs(msg.diagnostics) do
      local item = {
        range = lsp_range(diag.range),
        message = diag.message,
        severity = diag.severity == 0 and 1 or 2,
        source = 'wc3',
      }
      if diag.rule ~= '' then item.code = diag.rule end
      if FADED[diag.rule] then item.tags = { 1 } end -- Unnecessary
      if diag.fix then item.data = { fix = diag.fix } end
      if #diag.related > 0 then
        item.relatedInformation = {}
        for _, r in ipairs(diag.related) do
          item.relatedInformation[#item.relatedInformation + 1] = {
            location = { uri = util.uri_of(r.id), range = lsp_range(r.range) },
            message = r.message,
          }
        end
      end
      diagnostics[#diagnostics + 1] = item
    end
  end
  d.notification('textDocument/publishDiagnostics', { uri = uri, diagnostics = diagnostics })
end

local function request_refresh(method, uri)
  local d = state.dispatchers
  if not d or not d.server_request then return end
  -- Tests/older clients may not have the handler; pcall it.
  pcall(d.server_request, method, vim.NIL)
end

local function schedule_refresh(uri, method, ms)
  local key = uri .. '|' .. method
  local old = state.refresh_timers[key]
  if old then pcall(function() old:stop() end); pcall(function() old:close() end) end
  local timer = vim.uv.new_timer()
  state.refresh_timers[key] = timer
  timer:start(ms or 200, 0, function()
    if state.refresh_timers[key] == timer then state.refresh_timers[key] = nil end
    pcall(function() timer:close() end)
    vim.schedule(function() request_refresh(method, uri) end)
  end)
end

-- Optional extra listener for server File pushes (the decoded
-- message), set by commands' external-change watch build.
M.on_file_hook = nil

local function on_file(msg)
  if M.on_file_hook then pcall(M.on_file_hook, msg) end
  events.emit(events.FILE, {
    id = msg.id,
    path = select(2, util.id_and_path(msg.id)),
    version = msg.version,
    diagnostics = msg.diagnostics,
    generated = msg.generated,
  })
  if not state.initialized then
    state.buffered_files[msg.id] = msg
    return
  end
  publish(msg)
  local uri = state.by_id[msg.id]
  if uri and server.state.tracked[msg.id] ~= nil then
    schedule_refresh(uri, 'workspace/semanticTokens/refresh', 200)
    schedule_refresh(uri, 'workspace/inlayHint/refresh', 500)
  end
end

local function flush_files()
  if not state.initialized then return end
  for id, msg in pairs(state.buffered_files) do
    state.buffered_files[id] = nil
    publish(msg)
    _ = id
  end
end

-- ------------------------------------------------------------ roots

local function roots()
  local cfg = require('neowar.config').get()
  if cfg.roots then return cfg.roots end
  return { vim.uv.cwd() }
end
M.roots = roots

function M.refresh_roots()
  if state.initialized and server.is_running() then
    server.send_roots(roots())
    server.loaded(function() end)
  end
end

-- ------------------------------------------------------------ handlers

local H = {}

local do_initialize

function H.initialize(_, cb)
  if not server.is_running() then
    local ok, reason = server.ensure()
    if not ok then
      util.error('neowar: ' .. (reason or 'cannot start wc3 server'))
    end
  end
  -- The Legend is the server's first frame; give it a moment to land
  -- so the advertised token types are the server's, not empty.
  if server.is_running() and not server.state.legend then
    local started = vim.uv.hrtime()
    local function wait_legend()
      if server.state.legend or vim.uv.hrtime() - started > 2000 * 1e6 then
        return do_initialize(cb)
      end
      vim.defer_fn(wait_legend, 25)
    end
    return wait_legend()
  end
  return do_initialize(cb)
end

do_initialize = function(cb)
  respond(cb, nil, {
    capabilities = {
      textDocumentSync = {
        openClose = true,
        change = 2, -- Incremental
        save = { includeText = false },
      },
      positionEncodings = { 'utf-16' },
      hoverProvider = true,
      definitionProvider = true,
      referencesProvider = true,
      documentHighlightProvider = true,
      documentSymbolProvider = true,
      workspaceSymbolProvider = true,
      completionProvider = {
        triggerCharacters = { '"', "'", '/', '\\', '=', '.' },
        resolveProvider = true,
      },
      signatureHelpProvider = {
        triggerCharacters = { '(', ',' },
        retriggerCharacters = { ')' },
      },
      renameProvider = { prepareProvider = true },
      documentFormattingProvider = true,
      documentRangeFormattingProvider = true,
      foldingRangeProvider = true,
      inlayHintProvider = {},
      documentColorProvider = true,
      colorPresentationProvider = true,
      codeActionProvider = {
        codeActionKinds = {
          'quickfix', 'refactor', 'refactor.move', 'refactor.move.file',
          'refactor.extract', 'refactor.extract.function',
          'refactor.extract.local', 'refactor.inline',
        },
      },
      codeLensProvider = { resolveProvider = false },
      documentLinkProvider = { resolveProvider = false },
      semanticTokensProvider = {
        legend = {
          tokenTypes = (server.state.legend and server.state.legend.types) or {},
          tokenModifiers = (server.state.legend and server.state.legend.modifiers) or {},
        },
        full = true,
      },
    },
    serverInfo = { name = 'neowar (wc3 server)', version = '0.1.0' },
  })
end

local function notify_initialized()
  state.initialized = true
  server.send_roots(roots())
  server.loaded(function() end)
  local declarations = require('neowar.declarations')
  declarations.start()
  -- server.on_wanted is wired in M.start() / commands setup; make sure.
  server.on_wanted = server.on_wanted or function(names) declarations.wanted(names) end
  flush_files()
end

local function on_open(params)
  local td = params.textDocument
  local id, path = util.id_and_path(td.uri)
  local doc = {
    id = id, path = path, lang = lang.lang_of(td.languageId),
    version = td.version, bufnr = vim.uri_to_bufnr(td.uri),
  }
  state.docs[td.uri] = doc
  state.by_id[id] = td.uri
  local timer = state.pending_close[id]
  if timer then
    timer:stop(); timer:close()
    state.pending_close[id] = nil
    -- A language change (close+open in one go): one `lang` message.
    local prev = server.state.tracked[id]
    if prev and prev ~= doc.lang then
      server.lang_doc(id, doc.lang)
    end
    return
  end
  server.open_doc(id, path, doc.lang, td.version, params.textDocument.text or '')
end

local function on_change(params)
  local uri = params.textDocument.uri
  local doc = doc_of(uri)
  if not doc then return end
  local changes = {}
  for _, c in ipairs(params.contentChanges or {}) do
    if c.range then
      changes[#changes + 1] = {
        range = {
          c.range.start.line, c.range.start.character,
          c.range['end'].line, c.range['end'].character,
        },
        text = c.text,
      }
    else
      -- Full sync fallback (should not happen: we advertise incremental).
      local buf = doc.bufnr
      local n = buf and vim.api.nvim_buf_line_count(buf) or 0
      changes[#changes + 1] = { range = { 0, 0, n, 0 }, text = c.text }
    end
  end
  doc.version = params.textDocument.version
  server.edit_doc(doc.id, doc.version, changes)
end

local function on_close(params)
  local uri = params.textDocument.uri
  local doc = doc_of(uri)
  if not doc then return end
  state.docs[uri] = nil
  local id = doc.id
  local timer = vim.uv.new_timer()
  state.pending_close[id] = { timer = timer, uri = uri, doc = doc }
  local entry = state.pending_close[id]
  timer:start(10, 0, function()
    pcall(function() timer:close() end)
    vim.schedule(function()
      if state.pending_close[id] == entry then
        state.pending_close[id] = nil
        server.close_doc(id)
        if state.by_id[id] == uri then state.by_id[id] = nil end
      end
    end)
  end)
end

-- Fix pending-close bookkeeping: on_open checks the entry shape.
local _on_open_orig = on_open
on_open = function(params)
  local td = params.textDocument
  local id = util.id_and_path(td.uri)
  local entry = state.pending_close[id]
  if entry and type(entry) == 'table' and entry.timer then
    pcall(function() entry.timer:stop() end); pcall(function() entry.timer:close() end)
    state.pending_close[id] = nil
    local doc = {
      id = id, path = select(2, util.id_and_path(td.uri)),
      lang = lang.lang_of(td.languageId), version = td.version,
      bufnr = vim.uri_to_bufnr(td.uri),
    }
    state.docs[td.uri] = doc
    state.by_id[id] = td.uri
    local prev = server.state.tracked[id]
    if prev and prev ~= doc.lang then server.lang_doc(id, doc.lang) end
    return
  end
  _on_open_orig(params)
end

local function hover_again(params, cb)
  query(Q.HOVER, params.textDocument.uri, params.position, '', nil, function(answer)
    if not answer or not answer.text or answer.text == '' then
      return respond(cb, nil, vim.NIL)
    end
    respond(cb, nil, { contents = { kind = 'markdown', value = answer.text } })
  end)
end

H['textDocument/hover'] = function(params, cb)
  query(Q.HOVER, params.textDocument.uri, params.position, '', nil, function(answer)
    local declarations = require('neowar.declarations')
    if declarations.busy() then
      -- It wanted the game's declarations: asked for, then asked again
      -- (3 s at most), as in the extension.
      local done = false
      local function finish()
        if done then return end
        done = true
        hover_again(params, cb)
      end
      local timer = vim.uv.new_timer()
      timer:start(3000, 0, function()
        pcall(function() timer:close() end)
        vim.schedule(finish)
      end)
      declarations.when_idle(finish)
      if not answer or not answer.text or answer.text == '' then return end
      -- We have an answer already; still wait briefly for the docs so
      -- the first hover of a native carries its post. Fall through is
      -- not wanted: the timer/`when_idle` finishes exactly once.
      return
    end
    if not answer or not answer.text or answer.text == '' then
      return respond(cb, nil, vim.NIL)
    end
    respond(cb, nil, { contents = { kind = 'markdown', value = answer.text } })
  end)
end

H['textDocument/definition'] = function(params, cb)
  query(Q.DEFINITION, params.textDocument.uri, params.position, '', nil, function(answer)
    local out = {}
    for _, l in ipairs(answer and answer.locations or {}) do
      out[#out + 1] = to_location(l)
    end
    respond(cb, nil, out)
  end)
end

H['textDocument/references'] = function(params, cb)
  local uri = params.textDocument.uri
  query(Q.REFERENCES, uri, params.position, '', nil, function(answer)
    local found = {}
    for _, l in ipairs(answer and answer.locations or {}) do found[#found + 1] = to_location(l) end
    if params.context and params.context.includeDeclaration == false then
      query(Q.DEFINITION, uri, params.position, '', nil, function(defs)
        local decls = {}
        for _, l in ipairs(defs and defs.locations or {}) do
          local loc = to_location(l)
          decls[loc.uri .. ':' .. loc.range.start.line .. ':' .. loc.range.start.character] = true
        end
        local out = {}
        for _, loc in ipairs(found) do
          local key = loc.uri .. ':' .. loc.range.start.line .. ':' .. loc.range.start.character
          if not decls[key] then out[#out + 1] = loc end
        end
        respond(cb, nil, out)
      end)
    else
      respond(cb, nil, found)
    end
  end)
end

H['textDocument/documentHighlight'] = function(params, cb)
  local uri = params.textDocument.uri
  query(Q.REFERENCES, uri, params.position, '', nil, function(answer)
    local here = {}
    for _, l in ipairs(answer and answer.locations or {}) do
      local loc = to_location(l)
      if loc.uri == uri then here[#here + 1] = loc end
    end
    if #here == 0 then return respond(cb, nil, {}) end
    query(Q.DEFINITION, uri, params.position, '', nil, function(defs)
      local decls = {}
      for _, l in ipairs(defs and defs.locations or {}) do
        local loc = to_location(l)
        decls[loc.uri .. ':' .. loc.range.start.line .. ':' .. loc.range.start.character] = true
      end
      local doc = doc_of(uri)
      local lines = doc and doc.bufnr and vim.api.nvim_buf_get_lines(doc.bufnr, 0, -1, false) or {}
      local out = {}
      for _, loc in ipairs(here) do
        local after = (lines[loc.range['end'].line + 1] or ''):sub(loc.range['end'].character + 1)
        local is_set = after:match('^%s*(%[[^%]]*%]%s*)?[-+*/]?=(?!=)') ~= nil
        local declared = decls[loc.uri .. ':' .. loc.range.start.line .. ':' .. loc.range.start.character]
        out[#out + 1] = {
          range = loc.range,
          kind = (declared or is_set) and 2 or 1, -- Write / Read
        }
      end
      respond(cb, nil, out)
    end)
  end)
end

H['textDocument/prepareRename'] = function(params, cb)
  query(Q.PREPARE_RENAME, params.textDocument.uri, params.position, '', nil, function(answer)
    if not answer or #answer.locations == 0 then
      return respond(cb, err_reply("There's no symbol here to rename."), nil)
    end
    local first = answer.locations[1]
    respond(cb, nil, { range = lsp_range(first.range), placeholder = first.name })
  end)
end

H['textDocument/rename'] = function(params, cb)
  local doc = doc_of(params.textDocument.uri)
  local id, line, character = target(params.textDocument.uri, params.position)
  _ = doc
  server.query(Q.RENAME, id, line, character, params.newName, nil, function(answer)
    if not answer then
      return respond(cb, err_reply('WC3: the language server did not answer.'), nil)
    end
    if answer.text and answer.text ~= '' then
      return respond(cb, err_reply(answer.text), nil)
    end
    local locations = answer.locations or {}
    local cfg = require('neowar.config').get()
    local function apply(list)
      local changes = {}
      for _, l in ipairs(list) do
        local loc = to_location(l)
        changes[loc.uri] = changes[loc.uri] or {}
        table.insert(changes[loc.uri], { range = loc.range, newText = params.newName })
      end
      respond(cb, nil, { changes = changes })
    end
    if cfg.rename_warn_in_maps then
      local inside, maps = 0, {}
      local outside = {}
      for _, l in ipairs(locations) do
        local loc = to_location(l)
        if loc.uri:sub(1, 10) == 'wc3map:///' then
          inside = inside + 1
          local m = util.map_of(loc.uri:sub(10))
          if m then maps[m] = util.basename(m) end
        else
          outside[#outside + 1] = l
        end
      end
      if inside > 0 then
        local names = {}
        for _, n in pairs(maps) do names[#names + 1] = n end
        pick.select(
          { 'Rename (rewrites the map)', 'Rename outside maps', 'Cancel' },
          { prompt = ('Renaming changes %d of %d places inside %s'):format(
            inside, #locations, table.concat(names, ', ')) },
          function(choice)
            if choice == 'Rename (rewrites the map)' then apply(locations)
            elseif choice == 'Rename outside maps' then apply(outside)
            else respond(cb, nil, { changes = {} }) end
          end)
        return
      end
    end
    apply(locations)
  end)
end

local OUTLINE_TIMEOUT = 120000

H['textDocument/documentSymbol'] = function(params, cb)
  local uri = params.textDocument.uri
  local ft = vim.bo[vim.uri_to_bufnr(uri)].filetype
  query(Q.DOCUMENT_SYMBOLS, uri, { line = 0, character = 0 }, '', OUTLINE_TIMEOUT, function(answer)
    local list = answer and answer.locations or {}
    if ft == 'fdf' then return respond(cb, nil, frame_tree(list)) end
    respond(cb, nil, block_tree(list))
  end)
end

H['workspace/symbol'] = function(params, cb)
  server.query(Q.WORKSPACE_SYMBOLS, '', 0, 0, params.query or '', nil, function(answer)
    local out = {}
    for _, l in ipairs(answer and answer.locations or {}) do
      out[#out + 1] = {
        name = l.name, kind = symbol_kind(l.kind),
        location = to_location(l), container = l.container,
      }
    end
    respond(cb, nil, out)
  end)
end

local function completion_items(answer, params)
  local items = {}
  if not answer then return items end
  if answer.text == 'names' then
    for _, l in ipairs(answer.locations or {}) do
      if not l.id or l.id == '' then
        items[#items + 1] = { label = l.name, kind = 14 } -- Keyword
      else
        local item = {
          label = l.name,
          detail = l.container,
          kind = COMPLETION_KIND[l.kind] or 1,
          data = { declaration = { id = l.id, line = l.range[1], character = l.range[2] } },
        }
        if l.container and l.container ~= '' then
          item.filterText = l.name .. ' ' .. (l.id:match('[^/\\]*$') or '')
        end
        items[#items + 1] = item
      end
    end
    return items
  end
  for _, l in ipairs(answer.locations or {}) do
    local object = l.kind == 'constant'
    local item
    if object then
      item = {
        label = l.name, detail = l.container, kind = 12, -- Value
        filterText = l.name .. ' ' .. l.container,
      }
    elseif l.kind == 'key' then
      item = {
        label = l.name, kind = 21, -- Constant
        detail = l.kind .. ' · ' .. l.container,
      }
    else
      item = {
        label = l.name, kind = 7, -- Class
        detail = l.kind .. ' · ' .. l.container,
      }
    end
    item.textEdit = { range = lsp_range(l.range), newText = l.name }
    items[#items + 1] = item
  end
  _ = params
  return items
end

H['textDocument/completion'] = function(params, cb)
  local uri = params.textDocument.uri
  local doc = doc_of(uri)
  local base = doc and util.basename(doc.path or '')
  local ft = doc and doc.lang
  if ft == 'bni' and base == 'wc3.bni' then
    query(Q.PATH_COMPLETION, uri, params.position, '', nil, function(answer)
      local items = {}
      for _, l in ipairs(answer and answer.locations or {}) do
        local folder = l.container == 'folder'
        local item = {
          label = l.name,
          kind = folder and 19 or 17, -- Folder / File (CompletionItemKind)
          detail = l.id,
          textEdit = {
            range = lsp_range(l.range),
            newText = folder and (l.name .. '/') or l.name,
          },
        }
        items[#items + 1] = item
      end
      respond(cb, nil, items)
    end)
    return
  end
  query(Q.COMPLETION, uri, params.position, '', nil, function(answer)
    respond(cb, nil, completion_items(answer, params))
  end)
end

H['completionItem/resolve'] = function(params, cb)
  local decl = params.data and params.data.declaration
  if not decl then return respond(cb, nil, params) end
  server.query(Q.HOVER, decl.id, decl.line, decl.character, '', nil, function(answer)
    if answer and answer.text and answer.text ~= '' then
      params.documentation = { kind = 'markdown', value = answer.text }
    end
    respond(cb, nil, params)
  end)
end

H['textDocument/signatureHelp'] = function(params, cb)
  query(Q.SIGNATURE_HELP, params.textDocument.uri, params.position, '', nil, function(answer)
    if not answer or not answer.text or answer.text == '' then
      return respond(cb, nil, vim.NIL)
    end
    local ok, s = pcall(vim.json.decode, answer.text)
    if not ok or type(s) ~= 'table' then return respond(cb, nil, vim.NIL) end
    local parameters = {}
    for i, p in ipairs(s.params or {}) do
      parameters[#parameters + 1] = {
        label = p,
        documentation = (s.paramDocs and s.paramDocs[i] ~= '')
          and { kind = 'markdown', value = s.paramDocs[i] } or vim.NIL,
      }
    end
    respond(cb, nil, {
      signatures = { {
        label = s.label,
        documentation = s.doc and s.doc ~= ''
          and { kind = 'markdown', value = s.doc } or vim.NIL,
        parameters = parameters,
      } },
      activeSignature = 0,
      activeParameter = s.active or 0,
    })
  end)
end

local function format_range(uri, first, last, options, cb)
  local unit = options.insertSpaces and string.rep(' ', math.max(1, options.tabSize or 4)) or '\t'
  local id = target(uri, { line = first, character = 0 })
  server.query(Q.FORMAT, id, first, last, unit, nil, function(answer)
    local edits = {}
    for _, l in ipairs(answer and answer.locations or {}) do
      local loc = to_location(l)
      if loc.uri == uri then
        edits[#edits + 1] = { range = loc.range, newText = l.name }
      end
    end
    respond(cb, nil, edits)
  end)
end

H['textDocument/formatting'] = function(params, cb)
  local doc = doc_of(params.textDocument.uri)
  local n = (doc and doc.bufnr and vim.api.nvim_buf_line_count(doc.bufnr)) or 0
  format_range(params.textDocument.uri, 0, math.max(n - 1, 0), params.options or {}, cb)
end

H['textDocument/rangeFormatting'] = function(params, cb)
  local r = params.range
  -- A selection ending at a line's start doesn't take that line.
  local last = r['end'].character == 0 and r['end'].line > r.start.line
    and (r['end'].line - 1) or r['end'].line
  format_range(params.textDocument.uri, r.start.line, last, params.options or {}, cb)
end

H['textDocument/foldingRange'] = function(params, cb)
  local uri = params.textDocument.uri
  query(Q.FOLDING, uri, { line = 0, character = 0 }, '', nil, function(answer)
    if not answer then
      local doc = doc_of(uri)
      local key = uri .. '@' .. (doc and doc.version or 0)
      local tries = state.folding_attempts[key] or 0
      if tries < 5 then
        state.folding_attempts[key] = tries + 1
        vim.defer_fn(function() request_refresh('workspace/foldingRange/refresh', uri) end, 1000)
      end
      return respond(cb, nil, {})
    end
    local out = {}
    for line in (answer.text or ''):gmatch('[^\n]+') do
      local a, b = line:match('^(%d+)%s+(%d+)')
      if a then out[#out + 1] = { startLine = tonumber(a), endLine = tonumber(b) } end
    end
    respond(cb, nil, out)
  end)
end

H['textDocument/inlayHint'] = function(params, cb)
  local uri = params.textDocument.uri
  if uri:sub(1, #M.ALLSETTINGS_SCHEME) == M.ALLSETTINGS_SCHEME then
    local hints = state.allsettings_hints[uri] or {}
    local doc = doc_of(uri)
    local lines = (doc and doc.bufnr and vim.api.nvim_buf_is_loaded(doc.bufnr))
      and vim.api.nvim_buf_get_lines(doc.bufnr, 0, -1, false) or {}
    local out = {}
    for _, h in ipairs(hints) do
      if h.line >= params.range.start.line and h.line <= params.range['end'].line
        and lines[h.line + 1] then
        out[#out + 1] = {
          position = { line = h.line, character = #lines[h.line + 1] },
          label = h.label, paddingLeft = true, kind = 2,
        }
      end
    end
    return respond(cb, nil, out)
  end
  local first = params.range.start.line
  local last = params.range['end'].line
  local id = target(uri, params.position or params.range.start)
  -- The server reads the range as pos.line=first, pos.character=last.
  server.query(Q.INLAY_HINTS, id, first, last, '', nil, function(answer)
    local out = {}
    if answer and answer.text and answer.text ~= '' then
      local ok, list = pcall(vim.json.decode, answer.text)
      if ok and type(list) == 'table' then
        for _, h in ipairs(list) do
          -- [line, character, label]
          out[#out + 1] = {
            position = { line = h[1], character = h[2] },
            label = h[3], paddingLeft = true, kind = 2,
          }
        end
      end
    end
    respond(cb, nil, out)
  end)
end

H['textDocument/documentColor'] = function(params, cb)
  query(Q.COLORS, params.textDocument.uri, { line = 0, character = 0 }, '', nil, function(answer)
    local out = {}
    if answer and answer.text and answer.text ~= '' then
      local ok, list = pcall(vim.json.decode, answer.text)
      if ok and type(list) == 'table' then
        for _, c in ipairs(list) do
          out[#out + 1] = {
            range = lsp_range({ c[1], c[2], c[3], c[4] }),
            color = { red = c[5] / 255, green = c[6] / 255, blue = c[7] / 255, alpha = c[8] / 255 },
          }
        end
      end
    end
    respond(cb, nil, out)
  end)
end

H['textDocument/colorPresentation'] = function(params, cb)
  local uri = params.textDocument and params.textDocument.uri
  local doc = uri and doc_of(uri)
  local text = ''
  if params.range and doc and doc.bufnr then
    local lines = vim.api.nvim_buf_get_lines(doc.bufnr, params.range.start.line,
      params.range['end'].line + 1, false)
    text = table.concat(lines, '\n')
    local sc, ec = params.range.start.character, params.range['end'].character
    if #lines == 1 then
      text = text:sub(sc + 1, ec)
    end
  end
  local color = params.color
  local function byte(v) return math.floor(math.min(math.max(v, 0), 1) * 255 + 0.5) end
  local label
  if text:sub(1, 1) == '|' then
    -- A color code in a text: `|cAARRGGBB`, written as it was.
    local function hex(v) return string.format('%02x', byte(v)) end
    local body = hex(color.alpha) .. hex(color.red) .. hex(color.green) .. hex(color.blue)
    if text:sub(3):match('[A-F]') then body = body:upper() end
    label = text:sub(1, 2) .. body
  else
    local parts = 0
    for _ in text:gmatch(',') do parts = parts + 1 end
    parts = parts + 1
    local bytes = { byte(color.red), byte(color.green), byte(color.blue), byte(color.alpha) }
    local n = parts >= 4 and 4 or 3
    local chosen = {}
    for i = 1, n do chosen[#chosen + 1] = tostring(bytes[i]) end
    label = table.concat(chosen, ', ')
  end
  respond(cb, nil, { {
    label = label,
    textEdit = { range = params.range, newText = label },
  } })
end

H['textDocument/codeAction'] = function(params, cb)
  local uri = params.textDocument.uri
  local doc = doc_of(uri)
  local only = params.context and params.context.only
  local wants = function(kind)
    if not only or #only == 0 then return true end
    for _, k in ipairs(only) do
      if type(k) == 'string' and (kind == k or vim.startswith(kind, k .. '.')
        or vim.startswith(k, kind .. '.')) then
        return true
      end
    end
    return false
  end
  local out = {}
  local from_diagnostics = {}
  if wants('quickfix') then
    for _, diag in ipairs((params.context and params.context.diagnostics) or {}) do
      local fix = diag.data and diag.data.fix
      if not fix then
        -- Ours by range and message (the server's stored diagnostics).
        local id = doc and doc.id
        local stored = id and server.state.diagnostics[id] or {}
        for _, sd in ipairs(stored) do
          if sd.fix and sd.range[1] == diag.range.start.line
            and sd.range[3] == diag.range['end'].line
            and sd.message == diag.message then
            fix = sd.fix
            break
          end
        end
      end
      if fix then
        local changes = {}
        for _, e in ipairs(fix.edits or {}) do
          changes[uri] = changes[uri] or {}
          changes[uri][#changes[uri] + 1] = { range = lsp_range(e.range), newText = e.text }
        end
        from_diagnostics[#from_diagnostics + 1] = {
          title = fix.title, kind = 'quickfix', edit = { changes = changes },
          diagnostics = { diag }, isPreferred = true,
        }
      end
    end
  end
  local ft = doc and doc.lang
  local code_langs = { jass = true, zinc = true, lua = true, angelscript = true }
  if not code_langs[ft] or not doc or doc.path == '' then
    return respond(cb, nil, from_diagnostics)
  end
  local function finish()
    for _, a in ipairs(from_diagnostics) do out[#out + 1] = a end
    if ft == 'jass' and (#out > 0) then
      out[#out + 1] = {
        title = 'Fix the whole file (WC3 Fix)', kind = 'quickfix',
        command = { title = 'WC3 Fix', command = 'neowar.fix', arguments = { uri } },
      }
    end
    respond(cb, nil, out)
  end
  if not wants('quickfix') then
    if not wants('refactor') then return respond(cb, nil, out) end
    return require('neowar.refactor').code_actions(params, doc, function(actions)
      for _, a in ipairs(actions) do out[#out + 1] = a end
      respond(cb, nil, out)
    end)
  end
  local range = params.range or { start = { line = 0 } }
  local id = doc.id
  server.query(Q.ACTIONS, id, range.start.line, 0, tostring(range['end'].line), nil, function(answer)
    local found = {}
    if answer and answer.text and answer.text ~= '' then
      local ok, decoded = pcall(vim.json.decode, answer.text)
      if ok and type(decoded) == 'table' then found = decoded end
    end
    local seen = {}
    for _, a in ipairs(from_diagnostics) do
      local sig = {}
      for _, e in ipairs(a.edit.changes[uri] or {}) do
        sig[#sig + 1] = { e.range.start.line, e.range.start.character,
          e.range['end'].line, e.range['end'].character, e.newText }
      end
      seen[vim.json.encode(sig)] = true
    end
    for _, action in ipairs(found) do
      local edits = {}
      local sig = {}
      for _, e in ipairs(action.edits or {}) do
        edits[#edits + 1] = {
          range = lsp_range({ e[1], e[2], e[3], e[4] }), newText = e[5],
        }
        sig[#sig + 1] = { e[1], e[2], e[3], e[4], e[5] }
      end
      if not seen[vim.json.encode(sig)] then
        out[#out + 1] = {
          title = action.title, kind = 'quickfix',
          edit = { changes = { [uri] = edits } },
        }
      end
    end
    local function with_refactors()
      if wants('refactor') then
        require('neowar.refactor').code_actions(params, doc, function(actions)
          for _, a in ipairs(actions) do out[#out + 1] = a end
          finish()
        end)
      else
        finish()
      end
    end
    with_refactors()
  end)
end

H['textDocument/codeLens'] = function(params, cb)
  local uri = params.textDocument.uri
  local doc = doc_of(uri)
  local out = {}
  if doc and doc.path ~= '' and util.basename(doc.path) == 'wc3.bni' and doc.bufnr
    and vim.api.nvim_buf_is_loaded(doc.bufnr) then
    local text = table.concat(vim.api.nvim_buf_get_lines(doc.bufnr, 0, -1, false), '\n')
    for _, b in ipairs(manifest.builds_of(text)) do
      out[#out + 1] = {
        range = { start = { line = b.line, character = 0 }, ['end'] = { line = b.line, character = 0 } },
        command = {
          title = b.name ~= '' and ('▶ Build ' .. b.name) or '▶ Build (default)',
          command = 'neowar.build',
          arguments = { uri, b.name },
        },
      }
    end
  end
  if doc and server.state.generated[doc.id] then
    table.insert(out, 1, {
      range = { start = { line = 0, character = 0 }, ['end'] = { line = 0, character = 0 } },
      command = {
        title = '⚙ generated by a build — the next build makes it anew',
        command = 'neowar.generatedInfo',
        arguments = { uri },
      },
    })
  end
  respond(cb, nil, out)
end

H['textDocument/documentLink'] = function(params, cb)
  local uri = params.textDocument.uri
  local doc = doc_of(uri)
  local is_manifest = doc and util.basename(doc.path or '') == 'wc3.bni'
  query(Q.PATH_LINKS, uri, { line = 0, character = 0 }, '', nil, function(answer)
    local out = {}
    for _, l in ipairs(answer and answer.locations or {}) do
      if l.container == 'url' then
        out[#out + 1] = { range = lsp_range(l.range), target = l.name }
      elseif l.container:sub(1, 7) == 'object:' then
        -- Object-editor links need the visual editor (phase 2): skip.
      elseif is_manifest then
        out[#out + 1] = {
          range = lsp_range(l.range),
          target = l.id:sub(1, 1) == '/' and vim.uri_from_fname(l.id) or l.id,
        }
      else
        out[#out + 1] = { range = lsp_range(l.range), target = util.uri_of(l.id) }
      end
    end
    respond(cb, nil, out)
  end)
end

H['textDocument/semanticTokens/full'] = function(params, cb)
  local uri = params.textDocument.uri
  local doc = doc_of(uri)
  local id = doc and doc.id or util.id_and_path(uri)
  local expected = doc and doc.version
  local function current()
    local t = server.state.tokens[id]
    return t
  end
  local started = vim.uv.hrtime()
  local function attempt()
    local t = current()
    if t and (expected == nil or t.version >= expected) then
      return respond(cb, nil, { data = t.data })
    end
    if vim.uv.hrtime() - started > 1000 * 1e6 then
      return respond(cb, nil, { data = t and t.data or {} })
    end
    vim.defer_fn(attempt, 25)
  end
  attempt()
end

-- ------------------------------------------------------------ rpc plumbing

local function handle_notification(method, params)
  if method == 'initialized' then
    notify_initialized()
  elseif method == 'textDocument/didOpen' then
    on_open(params)
  elseif method == 'textDocument/didChange' then
    on_change(params)
  elseif method == 'textDocument/didClose' then
    on_close(params)
  elseif method == 'textDocument/didSave' then
    -- Nothing: the server watches the disk; paired .wtg/.wct saving
    -- is objects.lua's BufWriteCmd.
  elseif method == '$/cancelRequest' then
    if params and params.id then state.cancelled[params.id] = true end
  elseif method == 'exit' then
    server.stop()
  elseif method == 'workspace/didChangeConfiguration' then
    -- Nothing server-side to reconfigure (wc3.bni is the config).
  end
end

local function handle_request(method, params, callback)
  local handler = H[method]
  if handler then
    handler(params or {}, callback)
  elseif method == 'shutdown' then
    callback(nil, vim.NIL)
  else
    callback(err_reply('neowar: method not supported: ' .. tostring(method)), nil)
  end
end

--- The in-process RPC object Neovim's LSP client drives.
function M.cmd(dispatchers)
  state.dispatchers = dispatchers
  local seq = 0
  local closing = false
  return {
    request = function(method, params, callback, _notify_reply)
      seq = seq + 1
      local token = seq
      local answered = false
      handle_request(method, params, function(err, result)
        if answered then return end
        answered = true
        if state.cancelled[token] then
          state.cancelled[token] = nil
          return
        end
        callback(err, result, token)
      end)
      return true, token
    end,
    notify = function(method, params)
      if closing and method ~= 'exit' then return false end
      handle_notification(method, params)
      return true
    end,
    is_closing = function() return closing end,
    terminate = function()
      closing = true
      server.stop()
    end,
  }
end

--- Commands Neovim executes for us (`workspace/executeCommand`):
--- code lenses' commands. Registered on the client in `init.lua`.
M.client_commands = {
  ['neowar.build'] = {
    execute = function(args)
      local name = args.arguments and args.arguments[2]
      require('neowar.commands').build(nil, name ~= '' and name or nil)
    end,
  },
  ['neowar.fix'] = {
    execute = function(args)
      require('neowar.commands').fix(args.arguments and args.arguments[1])
    end,
  },
  ['neowar.refactor'] = {
    execute = function(args)
      require('neowar.refactor').execute(args.arguments)
    end,
  },
  ['neowar.generatedInfo'] = {
    execute = function()
      util.info('This script is what a build made (World Editor, JassHelper '
        .. "or this project's build): it is read as strict JASS, the game's, "
        .. 'with nothing of the project\'s, and the next build writes it '
        .. 'anew. Edit it at your own risk (a hotfix); the change is lost '
        .. 'on the next build.')
    end,
  },
}

--- Inlay hints of an All Settings view (from `wc3 settings`' `full`),
--- shown at their lines' ends by the inlayHint handler above.
function M.set_allsettings_hints(uri, hints)
  state.allsettings_hints[uri] = hints or {}
end

--- Wire the server's pushes into this shim. Called from setup().
function M.wire()
  server.on_file = on_file
  server.on_legend = function()
    -- A legend arriving late: capabilities were already sent with the
    -- legend of the moment; semantic tokens are decoded against the
    -- legend the client has, so a restart is needed to pick a new one
    -- up. The legend never changes in practice (one list per server).
    request_refresh('workspace/semanticTokens/refresh', nil)
  end
  server.on_wanted = function(names)
    require('neowar.declarations').wanted(names)
  end
  server.on_tiles_lost = function(msg)
    require('neowar.tiles').lost(msg)
  end
  server.on_exit = function()
    state.initialized = false
    state.docs = {}
    state.by_id = {}
    -- Clear published diagnostics (the client drops its client on
    -- stop; if it restarts us, fresh File messages republish).
    if state.dispatchers and state.dispatchers.notification then
      for uri in pairs(state.docs) do
        state.dispatchers.notification('textDocument/publishDiagnostics',
          { uri = uri, diagnostics = {} })
      end
    end
  end
end

--- Attach `bufnr` if needed and wait until the server tracks its
--- document (its `didOpen` has been sent). Commands that query the
--- server directly (SLK table, trigger view, extract) call this so a
--- just-opened file is known before the first question.
function M.ensure_attached(bufnr)
  local uri = vim.uri_from_bufnr(bufnr)
  local id = util.id_and_path(uri)
  if server.state.tracked[id] ~= nil then return true end
  M.start_client(bufnr)
  return vim.wait(5000, function()
    return server.state.tracked[id] ~= nil
  end, 25, false)
end

--- Start (or attach a buffer to) the single neowar LSP client.
function M.start_client(bufnr)
  if not server.is_running() then
    local ok, reason = server.ensure()
    if not ok then
      util.error('neowar: ' .. (reason or 'cannot start wc3 server'))
      return nil
    end
  end
  local cfg = require('neowar.config').get()
  local root = nil
  local name = vim.api.nvim_buf_get_name(bufnr)
  local _, path = util.id_and_path(name)
  if path and path ~= '' then
    local m = util.manifest_of(path)
    root = m and util.dirname(m) or nil
  end
  root = root or vim.uv.cwd()
  _ = cfg
  local client_id = vim.lsp.start({
    name = 'neowar',
    cmd = M.cmd,
    root_dir = root,
    commands = M.client_commands,
    reuse_client = function(client, _buf)
      return client.name == 'neowar'
    end,
    on_attach = function(client, buf)
      require('neowar.refactor').on_attach(buf)
      vim.api.nvim_exec_autocmds('User', {
        pattern = 'NeowarAttach',
        data = { client_id = client.id, bufnr = buf },
      })
    end,
  }, { bufnr = bufnr })
  return client_id
end

return M
