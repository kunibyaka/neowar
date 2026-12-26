-- Pure protocol roundtrips (no server process).
local protocol = require('neowar.protocol')

local failures = 0
local function check(cond, msg)
  if not cond then
    failures = failures + 1
    io.write('FAIL: ' .. msg .. '\n')
  end
end

-- Writer/Reader primitives.
local w = protocol.writer()
w:u8(255):u32(0x01020304):i32(-2):u32(4294967295):string('héllo'):bytes('a\0b'):range({ 1, 2, 3, 4 })
local r = protocol.reader(table.concat(w.parts))
check(r:u8() == 255, 'u8 roundtrip')
check(r:u32() == 0x01020304, 'u32 roundtrip')
check(r:i32() == -2, 'i32 negative roundtrip')
check(r:u32() == 4294967295, 'u32 max roundtrip')
check(r:string() == 'héllo', 'string roundtrip')
check(r:bytes() == 'a\0b', 'bytes with NUL roundtrip')
local range = r:range()
check(range[1] == 1 and range[2] == 2 and range[3] == 3 and range[4] == 4, 'range roundtrip')

-- Frame layout: u32 body length (LE) | u8 kind | body.
local frame = protocol.encode.init({ '/a', '/bb' })
local len = protocol.frame_body_length(frame, 1)
check(len == #frame - 5, 'frame_body_length')
check(frame:byte(5) == protocol.KIND.INIT, 'init kind byte')
local body = frame:sub(6)
local rd = protocol.reader(body)
check(rd:list_count() == 2, 'init roots count')
check(rd:string() == '/a' and rd:string() == '/bb', 'init roots')

-- Query frame fields in wire order.
local q = protocol.encode.query(42, protocol.QUERY.HOVER, '/x.j', 3, 5, 'txt')
check(q:byte(5) == protocol.KIND.QUERY, 'query kind')
local qr = protocol.reader(q:sub(6))
check(qr:u32() == 42, 'query request id')
check(qr:u8() == protocol.QUERY.HOVER, 'query kind value')
check(qr:string() == '/x.j', 'query id')
check(qr:u32() == 3 and qr:u32() == 5, 'query pos')
check(qr:string() == 'txt', 'query text')

-- Decode a hand-built File answer (server -> editor), the shape the
-- integration spec then sees from the real server.
local function w_str(s) return protocol.writer():string(s) end
local fw = protocol.writer()
fw:string('/p/src/demo.j'):i32(3)
fw:list_count(1)
fw:u8(0):range({ 1, 2, 1, 9 }):string('boom'):string('some-rule')
fw:string('Fix it'):list_count(1)
fw:range({ 1, 2, 1, 3 }):string('x')
fw:list_count(1)
fw:string('/p/other.j'):range({ 0, 0, 0, 4 }):string('related!')
fw:list_count(5)
local toks = { 0, 0, 7, 17, 0 }
for _, t in ipairs(toks) do fw:u32(t) end
fw:u8(1)
local msg = protocol.decode(protocol.KIND.FILE, table.concat(fw.parts))
check(msg ~= nil and msg.kind == 'file', 'file decode kind')
check(msg.id == '/p/src/demo.j' and msg.version == 3, 'file id/version')
check(#msg.diagnostics == 1, 'file diagnostics count')
local d = msg.diagnostics[1]
check(d.severity == 0 and d.message == 'boom' and d.rule == 'some-rule', 'diagnostic fields')
check(d.fix ~= nil and d.fix.title == 'Fix it' and d.fix.edits[1].text == 'x', 'diagnostic fix')
check(d.related[1].message == 'related!' and d.related[1].id == '/p/other.j', 'diagnostic related')
check(#msg.tokens == 5 and msg.tokens[4] == 17, 'file tokens')
check(msg.generated == true, 'file generated flag')

-- Answer decode with a block range.
local aw = protocol.writer()
aw:u32(7):string('hover text'):list_count(1)
aw:string('/p/a.j'):range({ 0, 1, 0, 5 }):string('Foo'):string('ns'):u8(16)
aw:u8(1):range({ 0, 0, 9, 0 })
local ans = protocol.decode(protocol.KIND.ANSWER, table.concat(aw.parts))
check(ans.request == 7 and ans.text == 'hover text', 'answer head')
check(ans.locations[1].kind == 'enum member', 'answer symbol kind map')
check(ans.locations[1].block[3] == 9, 'answer block range')

-- manifest unvalue/set (the Lua-pattern rewrite of the JS regex).
local manifest = require('neowar.manifest')
check(manifest.unvalue('"C:/Games/Warcraft III"') == 'C:/Games/Warcraft III', 'unvalue quoted path')
check(manifest.unvalue('src') == 'src', 'unvalue bare')
check(manifest.unvalue('"unterminated') == '"unterminated', 'unvalue unterminated kept')
check(manifest.unvalue('"a" "b"') == '"a" "b"', 'unvalue two strings kept')
check(manifest.unvalue('"line\\nbreak"') == 'line\nbreak', 'unvalue escape')
check(manifest.value('a b') == '"a b"', 'value quotes spaces')
local bni = '[code]\nsources=src\n\n[map]\nroot=root\n'
local builds = manifest.builds_of('[build]\nname=debug\n\n[build]\nout=x\n')
check(#builds == 2 and builds[1].name == 'debug' and builds[2].name == '', 'manifest builds')
local with_sources = manifest.set(bni, 'code', 'sources', { 'src', manifest.value('triggers') })
check(with_sources:find('sources=src,') == nil and with_sources:find('sources=triggers', 1, true) ~= nil,
  'manifest set appends')

-- Convert: quality is a u8, the longest side a u32 (`Convert` in
-- protocol.rs; a `u8` there desynced every later field).
local cv = protocol.encode.convert(11, 'a.png', 'blp', 90, 1024, 'img')
check(cv:byte(5) == protocol.KIND.CONVERT, 'convert kind')
local cvr = protocol.reader(cv:sub(6))
check(cvr:u32() == 11 and cvr:string() == 'a.png' and cvr:string() == 'blp'
  and cvr:u8() == 90 and cvr:u32() == 1024 and cvr:bytes() == 'img', 'convert fields')

-- Tiles lost and kept, the kind numbers and field orders of protocol.rs
-- (138: root, table, tiles; 13: request, root).
check(protocol.KIND.KEEP_TILES == 13, 'keep tiles kind 13')
check(protocol.KIND.TILES_LOST == 138, 'tiles lost kind 138')
local kt = protocol.encode.keep_tiles(7, '/p')
check(kt:byte(5) == 13, 'keep tiles frame kind')
local ktr = protocol.reader(kt:sub(6))
check(ktr:u32() == 7 and ktr:string() == '/p', 'keep tiles fields')
local tw = protocol.writer()
tw:string('/p'):string('/p/map/TerrainArt/Terrain.slk')
tw:list_count(2):string('Oaby=0,0,1'):string('Ldrt=1,0,0')
local tl = protocol.decode(protocol.KIND.TILES_LOST, table.concat(tw.parts))
check(tl ~= nil and tl.kind == 'tiles_lost', 'tiles lost decode kind')
check(tl.root == '/p' and tl.table == '/p/map/TerrainArt/Terrain.slk', 'tiles lost root/table')
check(#tl.tiles == 2 and tl.tiles[1] == 'Oaby=0,0,1' and tl.tiles[2] == 'Ldrt=1,0,0', 'tiles lost tiles')

-- Unknown kind decodes to nil (skipped, never fatal).
check(protocol.decode(200, 'anything') == nil, 'unknown kind skipped')

if failures > 0 then
  io.write(('spec_protocol: %d failure(s)\n'):format(failures))
  io.flush()
  os.exit(1)
end
io.write('spec_protocol: OK\n')
io.flush()
os.exit(0)
