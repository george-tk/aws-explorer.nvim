local tp = require('aws-explorer.ui.table_picker')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

T['compute_widths assigns fixed widths and expands flex column to fill space'] = function()
  local cols = {
    { id = 'name', label = 'Name' },
    { id = 'modified', label = 'Last Modified', width = 19 },
    { id = 'size', label = 'Size', width = 10, align = 'right' },
    { id = 'storage', label = 'Storage', width = 12 },
  }
  local widths = tp.compute_widths(cols, 120)
  eq(widths[2], 19)
  eq(widths[3], 10)
  eq(widths[4], 12)
  assert(widths[1] >= 60, 'flex Name column should absorb remaining width, got ' .. tostring(widths[1]))
end

T['sort_rows keeps pin_top tiers above files and sorts by numeric/string columns'] = function()
  local cols = {
    { id = 'name', label = 'Name' },
    { id = 'size', label = 'Size', width = 10, sort_key = function(r) return r.size or -1 end },
  }
  local rows = {
    { id = 'f1', kind = 'object', name = 'small.json', size = 100 },
    { id = 'd1', kind = 'prefix', name = 'zeta/' },
    { id = 'f2', kind = 'object', name = 'huge.parquet', size = 500000 },
    { id = 'd2', kind = 'prefix', name = 'alpha/' },
  }
  local function pin_top(r)
    return r.kind == 'prefix' and 1 or 2
  end

  local by_size_desc = tp.sort_rows(rows, cols, { id = 'size', desc = true }, pin_top)
  eq(by_size_desc[1].name, 'alpha/')
  eq(by_size_desc[2].name, 'zeta/')
  eq(by_size_desc[3].name, 'huge.parquet')
  eq(by_size_desc[4].name, 'small.json')

  local by_name_desc = tp.sort_rows(rows, cols, { id = 'name', desc = true }, pin_top)
  eq(by_name_desc[1].name, 'zeta/')
  eq(by_name_desc[2].name, 'alpha/')
  eq(by_name_desc[3].name, 'small.json')
  eq(by_name_desc[4].name, 'huge.parquet')
end

T['format_header renders sort direction arrow and format_row truncates cleanly'] = function()
  local cols = {
    { id = 'name', label = 'Name' },
    { id = 'size', label = 'Size', width = 10, align = 'right' },
  }
  local widths = { 20, 10 }
  local hdr = tp.format_header(cols, widths, { id = 'size', desc = true }, 's:sort · ?:keys')
  assert(hdr:find('Size ↓', 1, true) ~= nil, 'expected active sort arrow in header')
  assert(hdr:find('s:sort', 1, true) ~= nil, 'expected right hint in header')

  -- Sort arrow must survive even when column label is heavily truncated
  local long_hdr = tp.format_header(
    { { id = 'name', label = 'Very Long AWS Service Account Name Header That Exceeds Width' } },
    { 14 },
    { id = 'name', desc = false }
  )
  assert(long_hdr:find(' ↑', 1, true) ~= nil, 'sort arrow must remain visible when label is truncated')

  local chunks, text = tp.format_row(
    { name = 'very-long-filename-exceeding-twenty-chars.parquet.gz', size = '14.2 MB' },
    cols,
    widths
  )
  assert(#chunks >= 3, 'expected cell chunks + gap')
  assert(chunks[1][1]:find('…', 1, true) ~= nil, 'overlong cell should truncate with ellipsis')
  assert(text:find('14.2 MB', 1, true) ~= nil, 'searchable text should preserve cell values')
end

return T
