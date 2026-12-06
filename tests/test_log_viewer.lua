local lv = require('aws-explorer.ui.log_viewer')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

T['parse_lines auto-detects JSON/NDJSON and promotes standard + top extra columns'] = function()
  local parsed = lv.parse_lines({
    '{"timestamp":"2026-12-06T21:40:01Z","level":"INFO","service":"orders","orderId":"ord-1","message":"Created"}',
    '{"timestamp":"2026-12-06T21:40:31Z","level":"ERROR","service":"orders","orderId":"ord-2","message":"Timeout"}',
  })
  eq(parsed.format, 'json')
  eq(#parsed.rows, 2)
  eq(parsed.rows[1].level, 'INFO')
  eq(parsed.rows[2].level, 'ERROR')
  eq(parsed.rows[2].fields.orderId, 'ord-2')

  local col_ids = {}
  for _, c in ipairs(parsed.columns) do
    table.insert(col_ids, c.id)
  end
  assert(vim.tbl_contains(col_ids, 'timestamp'))
  assert(vim.tbl_contains(col_ids, 'level'))
  assert(vim.tbl_contains(col_ids, 'source'))
  assert(vim.tbl_contains(col_ids, 'field:orderId'))
  assert(vim.tbl_contains(col_ids, 'message'))
end

T['parse_lines auto-detects logfmt key=value with quoted strings'] = function()
  local parsed = lv.parse_lines({
    'ts=2026-12-06T21:40:10Z level=warn svc=checkout status=429 msg="rate limit near threshold"',
    'ts=2026-12-06T21:41:10Z level=error svc=checkout status=502 msg="upstream unavailable"',
  })
  eq(parsed.format, 'logfmt')
  eq(#parsed.rows, 2)
  eq(parsed.rows[1].level, 'WARN')
  eq(parsed.rows[1].source, 'checkout')
  eq(parsed.rows[1].message, 'rate limit near threshold')
  eq(parsed.rows[2].fields.status, '502')
end

T['parse_lines parses semi-structured text logs and preserves unstructured lines'] = function()
  local parsed = lv.parse_lines({
    '2026-12-06T21:40:20Z INFO [nginx] GET /api/orders 200',
    '2026-12-06T21:41:20Z ERROR [nginx] 502 Bad Gateway',
    'plain unstructured stacktrace line',
  })
  eq(parsed.format, 'text')
  eq(#parsed.rows, 3)
  eq(parsed.rows[1].source, 'nginx')
  eq(parsed.rows[2].level, 'ERROR')
  eq(parsed.rows[3].message, 'plain unstructured stacktrace line')
end

T['filter_rows and render support level filtering, search, and table/raw/json views'] = function()
  local parsed = lv.parse_lines({
    '2026-12-06T21:40:01Z INFO [api] ok',
    '2026-12-06T21:40:02Z WARN [api] slow ord-99',
    '2026-12-06T21:40:03Z ERROR [api] failed ord-99',
  })
  eq(#lv.filter_rows(parsed.rows, 1, ''), 3) -- ALL
  eq(#lv.filter_rows(parsed.rows, 2, ''), 1) -- ERROR
  eq(#lv.filter_rows(parsed.rows, 3, ''), 2) -- WARN+
  eq(#lv.filter_rows(parsed.rows, 1, 'ord-99'), 2)

  local lines, spans, row_map = lv.render({
    title = 'Logs · /ecs/api',
    view_mode = 'table',
    level_idx = 1,
    filter_query = '',
    parsed = parsed,
    filtered_rows = parsed.rows,
  }, 100)
  assert(#lines >= 9)
  assert(#spans >= 4)
  assert(next(row_map) ~= nil, 'expected line->row mapping for <CR> inspection')
end

return T
