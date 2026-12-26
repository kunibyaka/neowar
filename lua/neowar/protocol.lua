-- The binary wire protocol between neowar and `wc3 server`.
--
-- A port of `extension/protocol.js` (the JS twin of
-- `server/src/protocol.rs` in WarRaft/wc3-rs; keep the three in step).
--
-- Every message is one frame: `u32 body length (LE) | u8 kind | body`.
-- Fields are little-endian; a string is a `u32` byte length plus UTF-8;
-- a list is a `u32` count plus its items; a range is four `u32`
-- (start line, start character, end line, end character, 0-based,
-- UTF-16 units, as the server counts them).
--
-- LuaJIT has no `string.pack`, so integers are packed by hand below.
-- Lua numbers are doubles: exact for every value this protocol carries
-- (lengths, versions, u64 file sizes well below 2^53).

local M = {}

M.KIND = {
  INIT = 1,
  OPEN = 2,
  EDIT = 3,
  LANG = 4,
  CLOSE = 5,
  QUERY = 6,
  FS = 7,
  TEXTURE = 8,
  OBJECTS = 9,
  CONVERT = 10,
  ICONS = 11,
  DECLARATIONS = 12,
  KEEP_TILES = 13,
  FILE = 128,
  LEGEND = 129,
  ANSWER = 130,
  FS_ANSWER = 131,
  TEXTURE_ANSWER = 132,
  OBJECTS_ANSWER = 133,
  STATUS = 134,
  CONVERTED = 135,
  ICONS_ANSWER = 136,
  WANTED = 137,
  TILES_LOST = 138,
}

--- Query kinds (`index::QueryKind` on the Rust side).
M.QUERY = {
  DEFINITION = 0,
  REFERENCES = 1,
  HOVER = 2,
  DOCUMENT_SYMBOLS = 3,
  WORKSPACE_SYMBOLS = 4,
  PREPARE_RENAME = 5,
  RENAME = 6,
  CONTENT = 7,
  PATH_COMPLETION = 8,
  PATH_LINKS = 9,
  SLK_TABLE = 10,
  SLK_SET_CELL = 11,
  INLAY_HINTS = 12,
  COLORS = 13,
  TXT2_HTML = 14,
  TRIGGER_VIEW = 15,
  TRIGGER_EDIT = 16,
  TRIGGER_EXTRACT = 17,
  TRIGGER_CHOICES = 18,
  TRIGGER_CATALOG = 19,
  TRIGGER_ICONS = 20,
  TRIGGER_JASS = 21,
  TRIGGER_LUA = 22,
  TRIGGER_ANGELSCRIPT = 23,
  COMPLETION = 24,
  FORMAT = 25,
  OBJECT_NAMES = 26,
  AI_CONDITION = 27,
  FIX = 28,
  FOLDING = 29,
  SIGNATURE_HELP = 30,
  ACTIONS = 31,
  LOADED = 255,
}

--- Operations of `ClientMsg::Fs`, in wire order.
M.FS_OP = {
  STAT = 0,
  READ_DIR = 1,
  READ = 2,
  WRITE = 3,
  DELETE = 4,
  RENAME = 5,
  CREATE_DIR = 6,
  INFO = 7,
  RESTORE_NAMES = 8,
  EXTRACT = 9,
}

M.FS_FLAG = { CREATE = 1, OVERWRITE = 2, RECURSIVE = 4, DEEP = 8, DRY = 16 }

M.OBJECTS_OP = { TO_TEXT = 0, TO_BYTES = 1 }

--- Symbol kinds, in wire order (`parser_rs::SymbolKind`).
M.SYMBOL_KINDS = {
  'function', 'native', 'global', 'constant', 'local', 'parameter', 'type',
  'library', 'struct', 'interface', 'module', 'method', 'field',
  'namespace', 'class', 'enum', 'enum member', 'frame', 'key',
}

-- ---------------------------------------------------------------- Writer

local Writer = {}
Writer.__index = Writer

function M.writer()
  return setmetatable({ parts = {} }, Writer)
end

local function u32le(v)
  v = v % 4294967296
  return string.char(
    v % 256,
    math.floor(v / 256) % 256,
    math.floor(v / 65536) % 256,
    math.floor(v / 16777216) % 256
  )
end

function Writer:u8(v)
  self.parts[#self.parts + 1] = string.char(v % 256)
  return self
end

function Writer:u32(v)
  self.parts[#self.parts + 1] = u32le(v)
  return self
end

function Writer:i32(v)
  if v < 0 then v = v + 4294967296 end
  self.parts[#self.parts + 1] = u32le(v)
  return self
end

function Writer:u64(v)
  local lo = v % 4294967296
  local hi = math.floor(v / 4294967296)
  self.parts[#self.parts + 1] = u32le(lo) .. u32le(hi)
  return self
end

function Writer:string(s)
  s = s or ''
  self.parts[#self.parts + 1] = u32le(#s) .. s
  return self
end

function Writer:bytes(b)
  b = b or ''
  self.parts[#self.parts + 1] = u32le(#b) .. b
  return self
end

--- @param r integer[] {startLine, startChar, endLine, endChar}
function Writer:range(r)
  self.parts[#self.parts + 1] = u32le(r[1]) .. u32le(r[2]) .. u32le(r[3]) .. u32le(r[4])
  return self
end

function Writer:list_count(n)
  self.parts[#self.parts + 1] = u32le(n)
  return self
end

function Writer:frame(kind)
  local body = table.concat(self.parts)
  self.parts = {}
  return u32le(#body) .. string.char(kind) .. body
end

-- ---------------------------------------------------------------- Reader

local Reader = {}
Reader.__index = Reader

--- @param body string the frame body (without the 5-byte header)
function M.reader(body)
  return setmetatable({ buf = body, at = 1 }, Reader)
end

function Reader:need(n)
  if self.at + n - 1 > #self.buf then
    error('wc3 protocol: frame shorter than its fields', 2)
  end
end

function Reader:u8()
  self:need(1)
  local v = self.buf:byte(self.at)
  self.at = self.at + 1
  return v
end

function Reader:u32()
  self:need(4)
  local b1, b2, b3, b4 = self.buf:byte(self.at, self.at + 3)
  self.at = self.at + 4
  return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

function Reader:i32()
  local v = self:u32()
  if v >= 2147483648 then v = v - 4294967296 end
  return v
end

function Reader:u64()
  local lo = self:u32()
  local hi = self:u32()
  return lo + hi * 4294967296
end

function Reader:string()
  local n = self:u32()
  self:need(n)
  local s = self.buf:sub(self.at, self.at + n - 1)
  self.at = self.at + n
  return s
end

function Reader:bytes()
  return self:string()
end

function Reader:range()
  return { self:u32(), self:u32(), self:u32(), self:u32() }
end

function Reader:list_count()
  return self:u32()
end

-- ---------------------------------------------------------------- Encoders
-- Editor -> server. Each returns a whole frame.

M.encode = {}

--- @param roots string[]
function M.encode.init(roots)
  local w = M.writer()
  w:list_count(#roots)
  for _, r in ipairs(roots) do w:string(r) end
  return w:frame(M.KIND.INIT)
end

--- @param id string @param path string @param lang string
--- @param version integer @param text string
function M.encode.open(id, path, lang, version, text)
  local w = M.writer()
  w:string(id):string(path):string(lang):i32(version):string(text)
  return w:frame(M.KIND.OPEN)
end

--- @param changes {range: integer[], text: string}[]
function M.encode.edit(id, version, changes)
  local w = M.writer()
  w:string(id):i32(version):list_count(#changes)
  for _, c in ipairs(changes) do
    w:range(c.range):string(c.text)
  end
  return w:frame(M.KIND.EDIT)
end

function M.encode.lang(id, lang)
  local w = M.writer()
  w:string(id):string(lang)
  return w:frame(M.KIND.LANG)
end

function M.encode.close(id)
  local w = M.writer()
  w:string(id)
  return w:frame(M.KIND.CLOSE)
end

--- @param request integer @param kind integer @param id string
--- @param line integer @param character integer @param text string
function M.encode.query(request, kind, id, line, character, text)
  local w = M.writer()
  w:u32(request):u8(kind):string(id):u32(line):u32(character):string(text or '')
  return w:frame(M.KIND.QUERY)
end

--- @param request integer @param op integer @param path string
--- @param to string @param flags integer @param data string
function M.encode.fs(request, op, path, to, flags, data)
  local w = M.writer()
  w:u32(request):u8(op):string(path):string(to or ''):u8(flags or 0):bytes(data or '')
  return w:frame(M.KIND.FS)
end

function M.encode.texture(request, name, data)
  local w = M.writer()
  w:u32(request):string(name):bytes(data)
  return w:frame(M.KIND.TEXTURE)
end

--- Object data to convert: bytes -> text (op 0) or text -> bytes (op 1).
function M.encode.objects(request, op, name, data)
  local w = M.writer()
  w:u32(request):u8(op):string(name):bytes(data)
  return w:frame(M.KIND.OBJECTS)
end

function M.encode.convert(request, name, to, quality, side, data)
  local w = M.writer()
  w:u32(request):string(name):string(to):u8(quality):u32(side):bytes(data)
  return w:frame(M.KIND.CONVERT)
end

function M.encode.icons(request, name, settings, data)
  local w = M.writer()
  w:u32(request):string(name):string(settings or ''):bytes(data)
  return w:frame(M.KIND.ICONS)
end

function M.encode.declarations(site, json)
  local w = M.writer()
  w:string(site):string(json)
  return w:frame(M.KIND.DECLARATIONS)
end

--- `TilesLost` answered yes: the lost tiles' pathing into the project's
--- `tiles.bni` in `root`; answered by `Converted` with no data.
function M.encode.keep_tiles(request, root)
  local w = M.writer()
  w:u32(request):string(root)
  return w:frame(M.KIND.KEEP_TILES)
end

-- ---------------------------------------------------------------- Decoders
-- Server -> editor. `kind` is the frame kind byte, `body` its body.

--- @return table|nil decoded message, nil for a kind neowar does not read
function M.decode(kind, body)
  local r = M.reader(body)
  if kind == M.KIND.FILE then
    local id = r:string()
    local version = r:i32()
    local diagnostics = {}
    for _ = 1, r:list_count() do
      local severity = r:u8() -- 0 error, 1 warning (as vscode.DiagnosticSeverity)
      local range = r:range()
      local message = r:string()
      local rule = r:string()
      local fix_title = r:string()
      local fix = nil
      local edits = {}
      for _ = 1, r:list_count() do
        edits[#edits + 1] = { range = r:range(), text = r:string() }
      end
      if fix_title ~= '' then fix = { title = fix_title, edits = edits } end
      local related = {}
      for _ = 1, r:list_count() do
        local rid = r:string()
        local rrange = r:range()
        local rmessage = r:string()
        related[#related + 1] = { id = rid, range = rrange, message = rmessage }
      end
      diagnostics[#diagnostics + 1] = {
        severity = severity, range = range, message = message, rule = rule,
        fix = fix, related = related,
      }
    end
    local tokens = {}
    for _ = 1, r:list_count() do tokens[#tokens + 1] = r:u32() end
    local generated = r:u8() ~= 0
    return {
      kind = 'file', id = id, version = version, diagnostics = diagnostics,
      tokens = tokens, generated = generated,
    }
  elseif kind == M.KIND.LEGEND then
    local types = {}
    for _ = 1, r:list_count() do types[#types + 1] = r:string() end
    local modifiers = {}
    for _ = 1, r:list_count() do modifiers[#modifiers + 1] = r:string() end
    return { kind = 'legend', types = types, modifiers = modifiers }
  elseif kind == M.KIND.ANSWER then
    local request = r:u32()
    local text = r:string()
    local locations = {}
    for _ = 1, r:list_count() do
      local id = r:string()
      local range = r:range()
      local name = r:string()
      local container = r:string()
      local kind_code = r:u8()
      local block = nil
      if r:u8() ~= 0 then block = r:range() end
      locations[#locations + 1] = {
        id = id, range = range, name = name, container = container,
        kind = M.SYMBOL_KINDS[kind_code + 1] or 'variable', block = block,
      }
    end
    return { kind = 'answer', request = request, text = text, locations = locations }
  elseif kind == M.KIND.FS_ANSWER then
    local request = r:u32()
    local error_code = r:u8()
    local error_message = r:string()
    local stat = nil
    local stat_kind = r:u8()
    local size = r:u64()
    local mtime = r:u64()
    local readonly = r:u8() ~= 0
    local note = r:string()
    if stat_kind ~= 0 then
      stat = { kind = stat_kind, size = size, mtime = mtime, readonly = readonly, note = note }
    end
    local entries = {}
    for _ = 1, r:list_count() do
      local name = r:string()
      local ekind = r:u8() -- 1 file, 2 dir
      entries[#entries + 1] = { name = name, kind = ekind }
    end
    local data = r:bytes()
    return {
      kind = 'fs', request = request, error = error_code ~= 0 and error_code or nil,
      error_message = error_message, stat = stat, entries = entries, data = data,
    }
  elseif kind == M.KIND.TEXTURE_ANSWER then
    local request = r:u32()
    local error = r:string()
    local version = r:string()
    local encoding = r:string()
    local alpha_bits = r:u8()
    local width = r:u32()
    local height = r:u32()
    local mips = {}
    for _ = 1, r:list_count() do
      local mw, mh = r:u32(), r:u32()
      local merr = r:string()
      local rgba = r:bytes()
      mips[#mips + 1] = { width = mw, height = mh, error = merr, rgba = rgba }
    end
    local cells = r:bytes()
    local flags = {}
    for _ = 1, r:list_count() do
      local bit = r:u8()
      flags[#flags + 1] = { bit = bit, name = r:string() }
    end
    return {
      kind = 'texture', request = request, error = error, version = version,
      encoding = encoding, alpha_bits = alpha_bits, width = width, height = height,
      mips = mips, cells = cells, flags = flags,
    }
  elseif kind == M.KIND.OBJECTS_ANSWER then
    return { kind = 'objects', request = r:u32(), error = r:string(), data = r:bytes() }
  elseif kind == M.KIND.CONVERTED then
    return { kind = 'converted', request = r:u32(), error = r:string(), data = r:bytes() }
  elseif kind == M.KIND.ICONS_ANSWER then
    return { kind = 'icons', request = r:u32(), json = r:string() }
  elseif kind == M.KIND.WANTED then
    local names = {}
    for _ = 1, r:list_count() do names[#names + 1] = r:string() end
    return { kind = 'wanted', names = names }
  elseif kind == M.KIND.TILES_LOST then
    local root = r:string()
    local table_path = r:string()
    local tiles = {}
    for _ = 1, r:list_count() do tiles[#tiles + 1] = r:string() end
    return { kind = 'tiles_lost', root = root, table = table_path, tiles = tiles }
  elseif kind == M.KIND.STATUS then
    local steps = {}
    for _ = 1, r:list_count() do steps[#steps + 1] = r:string() end
    return { kind = 'status', steps = steps }
  end
  return nil
end

--- The `u32` at bytes 1..4 of a frame header (body length, little-endian).
function M.frame_body_length(buf, at)
  local b1, b2, b3, b4 = buf:byte(at, at + 3)
  if not b1 then return nil end
  return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

return M
