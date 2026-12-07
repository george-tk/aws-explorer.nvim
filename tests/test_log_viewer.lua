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
  for _, c in ipairs(parsed.field_columns) do
    table.insert(col_ids, c.id)
  end
  assert(vim.tbl_contains(col_ids, 'timestamp'))
  assert(vim.tbl_contains(col_ids, 'level'))
  assert(vim.tbl_contains(col_ids, 'field:orderId'))
  assert(vim.tbl_contains(col_ids, 'message'))
end

T['parse_lines unwraps stringified/embedded JSON bodies and flattens nested fields'] = function()
  local parsed = lv.parse_lines({
    '{"timestamp":"2026-12-07T15:01:02Z","level":"INFO","body":"{\\"orderId\\":\\"ord-1\\",\\"user\\":{\\"id\\":42},\\"status\\":\\"PAID\\"}"}',
    '2026-12-07T15:01:05Z ERROR [orders] {"orderId":"ord-2","user":{"id":99},"status":"FAILED","reason":"timeout"}',
  })
  eq(parsed.format, 'json')
  eq(#parsed.rows, 2)
  eq(parsed.rows[1].fields.orderId, 'ord-1')
  eq(parsed.rows[1].fields['user.id'], '42')
  eq(parsed.rows[2].fields.reason, 'timeout')
  eq(parsed.rows[2].level, 'ERROR')

  -- Combined fields view renders union columns with em-dash for missing optional field
  local lines = lv.render({
    title = 'Logs',
    view_mode = 'fields',
    level_idx = 1,
    filter_query = '',
    parsed = parsed,
    filtered_rows = parsed.rows,
  }, 120)
  local joined = table.concat(lines, '\n')
  assert(joined:find('orderId', 1, true) ~= nil)
  assert(joined:find('reason', 1, true) ~= nil)
  assert(joined:find('—', 1, true) ~= nil, 'missing optional field should render as em-dash')
end

T['parse_lines auto-detects pipe and quoted CSV delimiters and exports RFC-4180 CSV'] = function()
  local pipe_parsed = lv.parse_lines({
    '2026-12-07 15:01:02|INFO|billing|Invoice settled',
    '2026-12-07 15:01:05|ERROR|billing|Stripe timeout',
    '2026-12-07 15:01:09|WARN|billing|Retry 1',
  })
  eq(pipe_parsed.format, 'pipe')
  eq(#pipe_parsed.rows, 3)
  eq(pipe_parsed.rows[1].timestamp, '2026-12-07 15:01:02')
  eq(pipe_parsed.rows[2].level, 'ERROR')
  eq(pipe_parsed.rows[2].fields['Col 3'], 'billing')
  eq(pipe_parsed.rows[2].message, 'Stripe timeout')

  local csv_parsed = lv.parse_lines({
    '2026-12-07 15:01:02,INFO,"hello, world"',
    '2026-12-07 15:01:05,ERROR,"failed, ""hard"""',
    '2026-12-07 15:01:09,WARN,"ok, done"',
  })
  eq(csv_parsed.format, 'csv')
  eq(csv_parsed.rows[1].message, 'hello, world')
  eq(csv_parsed.rows[2].message, 'failed, "hard"')

  local csv_out = lv.to_csv(csv_parsed.field_columns, csv_parsed.rows)
  eq(#csv_out, 4) -- header + 3 rows
  assert(csv_out[1]:find('Timestamp,Level,Message', 1, true) ~= nil)
  assert(csv_out[2]:find('"hello, world"', 1, true) ~= nil, 'CSV export must quote fields containing commas')
  assert(csv_out[3]:find('"failed, ""hard"""', 1, true) ~= nil, 'CSV export must escape double quotes')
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
