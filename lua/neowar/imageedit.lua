-- Interactive image editing (`:Wc3ImageEdit [file] [--to=out.png] [--quality=N]`):
-- builds an operation list (trim, square, power of two, rotate, flip,
-- resize, crop) and runs `wc3 tool image_edit` on Apply.

local util = require('neowar.util')
local pick = require('neowar.pick')
local agent = require('neowar.agent')

local M = {}

local IMAGE_EXTS = {
  blp = true, dds = true, tga = true, png = true, jpg = true, jpeg = true,
}

local function trim(s)
  return (s or ''):match('^%s*(.-)%s*$')
end

local function abs(path)
  path = vim.fn.expand(path)
  if path:sub(1, 1) ~= '/' and not path:match('^%a:') then
    path = util.join(vim.uv.cwd(), path)
  end
  return vim.fs.normalize(path)
end

local function split_commas(s)
  local out = {}
  for p in (tostring(s or '') .. ','):gmatch('([^,]*),') do
    p = trim(p)
    if p ~= '' then out[#out + 1] = p end
  end
  return out
end

local function parse_args(args)
  if type(args) == 'string' then args = vim.split(args, '%s+') end
  local opts = { quality = 90 }
  for _, t in ipairs(args or {}) do
    local v = t:match('^%-%-to=(.+)$')
    if v then
      opts.to = v
    else
      v = t:match('^%-%-quality=(%d+)$')
      if v then
        opts.quality = math.max(1, math.min(100, tonumber(v)))
      else
        v = t:match('^%-%-from=(.+)$')
        if v then
          opts.from = v
        elseif t ~= '' and not opts.from then
          opts.from = t
        end
      end
    end
  end
  return opts
end
M._parse_args = parse_args

local function parse_resize(text)
  text = trim(text)
  if text == '' then return nil end
  local w, h = text:match('^(%d+)%s*[xX%*]%s*(%d+)$')
  if w then
    w, h = tonumber(w), tonumber(h)
    if w and h and w > 0 and h > 0 then
      return { op = 'resize', width = w, height = h }
    end
    return nil
  end
  w = tonumber(text:match('^(%d+)$'))
  if w and w > 0 then return { op = 'resize', width = w } end
  return nil
end
M._parse_resize = parse_resize

local function parse_crop(text)
  local parts = split_commas(text)
  if #parts ~= 4 then return nil end
  local n = {}
  for i = 1, 4 do
    n[i] = tonumber(parts[i])
    if not n[i] then return nil end
  end
  return { op = 'crop', x = n[1], y = n[2], width = n[3], height = n[4] }
end
M._parse_crop = parse_crop

local function default_out(src)
  local dir = util.dirname(src)
  local base = util.basename(src)
  local ext = util.ext_of(src)
  local stem = ext ~= '' and base:sub(1, #base - #ext - 1) or base
  local out_ext = (ext == 'jpeg') and 'jpg' or (ext ~= '' and ext or 'png')
  return util.join(dir, stem .. '_edit.' .. out_ext)
end
M._default_out = default_out

local function describe_op(op)
  if op.op == 'trim' then return 'trim edges' end
  if op.op == 'square' then return 'square canvas' end
  if op.op == 'pow2' then return 'resize to power of two' end
  if op.op == 'rotate' then return ('rotate %d° clockwise'):format((tonumber(op.turns) or 1) * 90) end
  if op.op == 'flip' then return 'flip ' .. (op.axis == 'y' and 'vertically' or 'horizontally') end
  if op.op == 'resize' then
    if op.width and op.height then return ('resize to %dx%d'):format(op.width, op.height) end
    return 'resize width ' .. tostring(op.width)
  end
  if op.op == 'crop' then
    return ('crop %d,%d %dx%d'):format(op.x or 0, op.y or 0, op.width or 0, op.height or 0)
  end
  return tostring(op.op or '?')
end
M._describe_op = describe_op

local function menu_items(ops)
  local items = {
    { key = 'apply', label = 'Apply and save…', detail = 'Run image_edit with the operations above' },
  }
  if #ops > 0 then
    items[#items + 1] = { key = 'undo', label = 'Undo last operation', detail = describe_op(ops[#ops]) }
    items[#items + 1] = { key = 'clear', label = 'Clear all operations', detail = #ops .. ' operation(s)' }
  end
  local list = {
    { key = 'trim', label = 'Trim', detail = 'cut clear/background edges off' },
    { key = 'square', label = 'Square', detail = 'pad to a square canvas' },
    { key = 'pow2', label = 'Power of two', detail = 'resize each side to the nearest power of two' },
    { key = 'rotate90', label = 'Rotate 90° clockwise', detail = 'rotate 90 degrees' },
    { key = 'rotate180', label = 'Rotate 180°', detail = 'rotate half a turn' },
    { key = 'rotate270', label = 'Rotate 270° clockwise', detail = 'rotate 270 degrees' },
    { key = 'flipx', label = 'Flip horizontally', detail = 'left to right' },
    { key = 'flipy', label = 'Flip vertically', detail = 'upside down' },
    { key = 'resize', label = 'Resize…', detail = 'new width and/or height' },
    { key = 'crop', label = 'Crop…', detail = 'x,y,width,height' },
    { key = 'cancel', label = 'Cancel', detail = 'close without saving' },
  }
  for _, it in ipairs(list) do items[#items + 1] = it end
  return items
end

local function run_edit(src, out, ops, quality, cb)
  local args = { from = src, path = out, ops = ops, quality = quality }
  agent.call_tool('image_edit', args, { cwd = util.dirname(src) }, function(res, err)
    if err then
      util.error('WC3: image edit: ' .. tostring(err))
      if cb then cb(false) end
      return
    end
    local msg
    if type(res) == 'string' then
      msg = res
    elseif type(res) == 'table' then
      msg = type(res.text) == 'string' and res.text or vim.inspect(res)
    else
      msg = tostring(res)
    end
    msg = trim(msg)
    util.info('WC3: ' .. (msg ~= '' and msg or ('edited ' .. out)))
    if cb then cb(true) end
  end)
end

--- Drive one image edit session.
function M.open(args)
  local opts = parse_args(args)
  local src
  if opts.from and opts.from ~= '' then
    src = abs(opts.from)
  else
    local name = vim.api.nvim_buf_get_name(0)
    local _, path = util.id_and_path(name)
    if path ~= '' and IMAGE_EXTS[util.ext_of(path)] then src = path end
  end
  if not src then
    return util.notify('WC3: open an image (BLP/DDS/TGA/PNG/JPEG) or pass a file: :Wc3ImageEdit <file>.',
      vim.log.levels.WARN)
  end
  local st = vim.uv.fs_stat(src)
  if not st or st.type ~= 'file' then
    return util.error('WC3: image edit: cannot read ' .. src)
  end
  if not IMAGE_EXTS[util.ext_of(src)] then
    return util.notify('WC3: image edit expects BLP/DDS/TGA/PNG/JPEG (got ' .. src .. ').',
      vim.log.levels.WARN)
  end
  local ops = {}
  local out_default = opts.to and abs(opts.to) or default_out(src)
  local function apply()
    local function finish(out)
      if not out or trim(out) == '' then return end
      out = abs(out)
      run_edit(src, out, vim.deepcopy(ops), opts.quality)
    end
    if opts.to and opts.to ~= '' then
      finish(opts.to)
    else
      vim.ui.input({ prompt = 'Save edited image to: ', default = out_default }, finish)
    end
  end
  local function open_menu()
    local items = menu_items(ops)
    local op_list = {}
    for _, op in ipairs(ops) do op_list[#op_list + 1] = describe_op(op) end
    local prompt = ('WC3 image edit %s%s'):format(util.basename(src),
      #op_list > 0 and (' — ' .. table.concat(op_list, ', ')) or ' — no operations yet')
    pick.select(items, {
      prompt = prompt,
      format_item = function(it) return it.label end,
      preview = function(it)
        local lines = {
          'source: ' .. src,
          'output: ' .. out_default,
          'quality: ' .. tostring(opts.quality),
          '',
          'operations (' .. #ops .. '):',
        }
        if #ops == 0 then
          lines[#lines + 1] = '  (none yet)'
        else
          for i, op in ipairs(ops) do
            lines[#lines + 1] = ('  %d. %s'):format(i, describe_op(op))
          end
        end
        lines[#lines + 1] = ''
        lines[#lines + 1] = it.label .. (it.detail and it.detail ~= '' and (' — ' .. it.detail) or '')
        if it.key == 'apply' then
          lines[#lines + 1] = ''
          lines[#lines + 1] = 'Enter: choose the output file and run image_edit'
        end
        return lines
      end,
      preview_title = 'Image edit',
    }, function(choice)
      if not choice then return end
      local key = choice.key
      if key == 'cancel' then
        return
      elseif key == 'apply' then
        return apply()
      elseif key == 'undo' then
        ops[#ops] = nil
        return open_menu()
      elseif key == 'clear' then
        ops = {}
        return open_menu()
      elseif key == 'trim' or key == 'square' or key == 'pow2' then
        ops[#ops + 1] = { op = key }
        return open_menu()
      elseif key == 'rotate90' then
        ops[#ops + 1] = { op = 'rotate', turns = 1 }
        return open_menu()
      elseif key == 'rotate180' then
        ops[#ops + 1] = { op = 'rotate', turns = 2 }
        return open_menu()
      elseif key == 'rotate270' then
        ops[#ops + 1] = { op = 'rotate', turns = 3 }
        return open_menu()
      elseif key == 'flipx' or key == 'flipy' then
        ops[#ops + 1] = { op = 'flip', axis = key == 'flipx' and 'x' or 'y' }
        return open_menu()
      elseif key == 'resize' then
        return vim.ui.input({ prompt = 'Resize: width or widthxheight (e.g. 64 or 64x64): ' }, function(v)
          if not v or trim(v) == '' then return open_menu() end
          local op = parse_resize(v)
          if not op then
            util.notify('WC3: resize expects WIDTH or WIDTHxHEIGHT', vim.log.levels.WARN)
            return open_menu()
          end
          ops[#ops + 1] = op
          open_menu()
        end)
      elseif key == 'crop' then
        return vim.ui.input({ prompt = 'Crop: x,y,width,height: ' }, function(v)
          if not v or trim(v) == '' then return open_menu() end
          local op = parse_crop(v)
          if not op then
            util.notify('WC3: crop expects x,y,width,height (four numbers)', vim.log.levels.WARN)
            return open_menu()
          end
          ops[#ops + 1] = op
          open_menu()
        end)
      end
    end)
  end
  open_menu()
end

M._menu_items = menu_items

return M
