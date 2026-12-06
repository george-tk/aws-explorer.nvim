local M = {}

--- Pretty-print a Lua value or JSON string into lines using `jq` when available,
--- falling back to a pure-Lua formatter.
---@param val any
---@return string[]
function M.pretty(val)
  local encoded
  if type(val) == 'string' then
    encoded = val
  else
    local ok, res = pcall(vim.json.encode, val)
    if not ok then
      return vim.split(vim.inspect(val), '\n', { plain = true })
    end
    encoded = res
  end

  if vim.fn.executable('jq') == 1 then
    local res = vim.system({ 'jq', '.' }, { stdin = encoded, text = true }):wait()
    if res.code == 0 and res.stdout and vim.trim(res.stdout) ~= '' then
      return vim.split(vim.trim(res.stdout), '\n', { plain = true })
    end
  end

  local out, indent, in_str, esc = {}, 0, false, false
  local line = {}
  local function flush()
    table.insert(out, string.rep('  ', indent) .. table.concat(line))
    line = {}
  end
  for i = 1, #encoded do
    local ch = encoded:sub(i, i)
    if in_str then
      table.insert(line, ch)
      if esc then
        esc = false
      elseif ch == '\\' then
        esc = true
      elseif ch == '"' then
        in_str = false
      end
    else
      if ch == '"' then
        in_str = true
        table.insert(line, ch)
      elseif ch == '{' or ch == '[' then
        table.insert(line, ch)
        local nxt = encoded:sub(i + 1, i + 1)
        if nxt ~= '}' and nxt ~= ']' then
          flush()
          indent = indent + 1
        end
      elseif ch == '}' or ch == ']' then
        local prev = encoded:sub(i - 1, i - 1)
        if prev ~= '{' and prev ~= '[' then
          flush()
          indent = math.max(0, indent - 1)
        end
        table.insert(line, ch)
      elseif ch == ',' then
        table.insert(line, ch)
        flush()
      elseif ch == ':' then
        table.insert(line, ': ')
      elseif not ch:match('%s') then
        table.insert(line, ch)
      end
    end
  end
  if #line > 0 then
    flush()
  end
  return out
end

return M
