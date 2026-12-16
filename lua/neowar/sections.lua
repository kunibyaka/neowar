-- Sections of a BNI-shaped text form: `[header]` lines and the
-- `key=value` lines under each. The server's text forms of binary files
-- (object data, AI editor data, triggers, ...) are all one list of such
-- sections, so the TUI editors over them share this one reading.
--
-- Lines are 1-based (buffer lines as Neovim counts them); a section
-- runs from its header to the line before the next header.

local M = {}

--- Parse `lines` (a list of strings) into sections:
--- `{ header=, index= (nth of its header, from 0), start=, finish=,
---    fields = { {key=, value=, line=, raw=} } }`.
function M.parse(lines)
  local sections = {}
  local counts = {}
  local cur = nil
  for i, line in ipairs(lines) do
    local header = line:match('^%[([^%[%]]+)%]%s*$')
    if header then
      local n = counts[header] or 0
      counts[header] = n + 1
      cur = {
        header = header, index = n, start = i, finish = i, fields = {},
      }
      sections[#sections + 1] = cur
    elseif cur then
      cur.finish = i
      local key, value = line:match('^([%w_%.%-]+)%s*=%s*(.-)%s*$')
      if key then
        cur.fields[#cur.fields + 1] = {
          key = key, value = value, line = i, raw = line,
        }
      end
    end
  end
  return sections
end

--- The field `key` of a section (the last one, as BNI reads it), or nil.
function M.field(section, key)
  local found = nil
  for _, f in ipairs(section.fields or {}) do
    if f.key == key then found = f end
  end
  return found
end

--- The section at 1-based line `line`, or nil.
function M.at(sections, line)
  for _, s in ipairs(sections) do
    if line >= s.start and line <= s.finish then return s end
  end
  return nil
end

--- Lines of a section as text (no trailing newline).
function M.text(lines, section)
  local out = {}
  for i = section.start, math.min(section.finish, #lines) do
    out[#out + 1] = lines[i]
  end
  return table.concat(out, '\n')
end

return M
