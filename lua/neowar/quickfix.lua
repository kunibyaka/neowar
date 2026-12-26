-- Quick fixes for AngelScript, Zinc and Lua (`:Wc3QuickFix`, `:Wc3QuickFix!`,
-- and `:Wc3Fix` on those languages): `QUERY.ACTIONS` whole-file actions
-- (unused local, empty else, useless modifier...), previewed and applied
-- individually or all at once. Whole-file `QUERY.FIX` stays JASS-only.

local util = require('neowar.util')
local server = require('neowar.server')
local protocol = require('neowar.protocol')
local pick = require('neowar.pick')

local M = {}

local Q = protocol.QUERY

local function decode_actions(answer)
  if not answer or not answer.text or answer.text == '' then return {} end
  local ok, v = pcall(vim.json.decode, answer.text)
  if not ok or type(v) ~= 'table' then return {} end
  local out = {}
  for _, a in ipairs(v) do
    if type(a) == 'table' and type(a.title) == 'string' and type(a.edits) == 'table' then
      out[#out + 1] = a
    end
  end
  return out
end

local function query_actions(buf, cb)
  local name = vim.api.nvim_buf_get_name(buf)
  local id = util.id_and_path(name)
  local n = vim.api.nvim_buf_line_count(buf)
  server.query(Q.ACTIONS, id, 0, 0, tostring(math.max(n - 1, 0)), 30000, function(answer)
    cb(decode_actions(answer))
  end)
end
M._decode_actions = decode_actions
M._query_actions = query_actions

local function action_label(a)
  return ('%s  [%s]'):format(tostring(a.title or '?'), tostring(a.name or '?'))
end

local function action_preview(a, buf)
  local lines = {
    tostring(a.title or '?'),
    '',
    'fix:   ' .. tostring(a.name or '?'),
    'file:  ' .. vim.api.nvim_buf_get_name(buf),
    ('edits: %d'):format(#(a.edits or {})),
  }
  for i, e in ipairs(a.edits or {}) do
    local sl, sc, el, ec, text = e[1], e[2], e[3], e[4], e[5]
    local shown = tostring(text or ''):gsub('\n', '\\n')
    if #shown > 80 then shown = shown:sub(1, 80) .. '…' end
    lines[#lines + 1] = ('  %d. %d:%d-%d:%d -> %s'):format(i,
      (tonumber(sl) or 0) + 1, (tonumber(sc) or 0) + 1,
      (tonumber(el) or 0) + 1, (tonumber(ec) or 0) + 1, shown)
  end
  lines[#lines + 1] = ''
  lines[#lines + 1] = 'Enter: apply this quick fix (buffer stays modified; :w saves)'
  return lines
end
M._action_label = action_label
M._action_preview = action_preview

local function apply_edits(buf, edits)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local tuples = {}
  for _, e in ipairs(edits or {}) do
    tuples[#tuples + 1] = {
      tonumber(e[1]) or 0, tonumber(e[2]) or 0,
      tonumber(e[3]) or 0, tonumber(e[4]) or 0,
      tostring(e[5] or ''),
    }
  end
  table.sort(tuples, function(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    return a[2] < b[2]
  end)
  local out = util.apply_range_edits(lines, tuples)
  local changed = not vim.deep_equal(lines, out)
  if changed then
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, out)
    vim.bo[buf].modified = true
  end
  return changed
end
M._apply_edits = apply_edits

local function apply_one(buf, a)
  if not vim.bo[buf].modifiable then
    return util.notify('WC3: buffer is not modifiable.', vim.log.levels.WARN)
  end
  local changed = apply_edits(buf, a.edits)
  if not changed then
    return util.info('WC3 QuickFix: no change.')
  end
  util.info(('WC3 QuickFix: applied %s [%s]'):format(tostring(a.title or ''), tostring(a.name or '?')))
  return true
end

-- Non-overlapping edits from a flat list, sorted by position.
local function non_overlapping(edits)
  local sorted = vim.deepcopy(edits or {})
  table.sort(sorted, function(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    if a[2] ~= b[2] then return a[2] < b[2] end
    return (a[3] or 0) < (b[3] or 0)
  end)
  local kept = {}
  local last_line, last_col = -1, -1
  for _, e in ipairs(sorted) do
    local sl, sc, el, ec = tonumber(e[1]) or 0, tonumber(e[2]) or 0,
      tonumber(e[3]) or 0, tonumber(e[4]) or 0
    local starts_after = sl > last_line or (sl == last_line and sc >= last_col)
    if starts_after then
      kept[#kept + 1] = e
      last_line, last_col = el, ec
    end
  end
  return kept
end

local function apply_all(buf, cb)
  local passes, total_actions = 0, 0
  local last_sig = {}
  local function step()
    passes = passes + 1
    if passes > 50 then
      util.info(('WC3 QuickFix: stopped after %d fixes (more remain).'):format(total_actions))
      return cb and cb(total_actions)
    end
    query_actions(buf, function(actions)
      if #actions == 0 then
        if total_actions == 0 then
          util.info('WC3: no quick fixes in this file.')
        else
          util.info(('WC3 QuickFix: applied %d fix%s.'):format(total_actions,
            total_actions == 1 and '' or 'es'))
        end
        return cb and cb(total_actions)
      end
      local edits = {}
      for _, a in ipairs(actions) do
        for _, e in ipairs(a.edits or {}) do edits[#edits + 1] = e end
      end
      local keep = non_overlapping(edits)
      if #keep == 0 then
        return util.info('WC3 QuickFix: no applicable non-overlapping edits.')
      end
      local sig = vim.json.encode(keep)
      if last_sig[sig] then
        return util.info(('WC3 QuickFix: stopped at %d fix%s.'):format(total_actions,
          total_actions == 1 and '' or 'es'))
      end
      last_sig[sig] = true
      local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      local changed = apply_edits(buf, keep)
      if not changed then
        return util.info('WC3 QuickFix: nothing changed.')
      end
      total_actions = total_actions + math.min(#actions, #keep)
      local after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      if vim.deep_equal(before, after) then
        return util.info(('WC3 QuickFix: applied %d fix%s.'):format(total_actions,
          total_actions == 1 and '' or 'es'))
      end
      step()
    end)
  end
  step()
end

local function pick_action(buf, actions)
  pick.select(actions, {
    prompt = ('WC3 quick fixes — %s — %d'):format(util.basename(vim.api.nvim_buf_get_name(buf)), #actions),
    format_item = action_label,
    preview = function(a) return action_preview(a, buf) end,
    preview_title = 'Quick fix',
  }, function(a)
    if a then apply_one(buf, a) end
  end)
end

--- `:Wc3QuickFix [!]`: `opts.all` applies all non-overlapping fixes.
function M.open(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) then return end
  if opts.all then return apply_all(buf, opts.cb) end
  query_actions(buf, function(actions)
    if #actions == 0 then
      return util.info('WC3: no quick fixes in this file.')
    end
    pick_action(buf, actions)
  end)
end

return M
