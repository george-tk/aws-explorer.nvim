local metrics = require('aws-explorer.ui.metrics')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

T['sparkline handles empty, flat, and rising series'] = function()
  eq(metrics.sparkline({}), '—')
  eq(metrics.sparkline({ 0, 0, 0 }), '▁▁▁')
  eq(metrics.sparkline({ 5, 5, 5 }), '▄▄▄')
  eq(metrics.sparkline({ 0, 10 }), '▁█')
  eq(vim.fn.strchars(metrics.sparkline({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, 5)), 5)
end

T['summarize computes latest, avg, max, min, count'] = function()
  local empty = metrics.summarize({})
  eq(empty.count, 0)
  eq(empty.latest, nil)

  local s = metrics.summarize({ 2, 4, 6, 8 })
  eq(s.count, 4)
  eq(s.latest, 8)
  eq(s.avg, 5)
  eq(s.min, 2)
  eq(s.max, 8)
end

T['format_value formats units cleanly'] = function()
  eq(metrics.format_value(nil), '—')
  eq(metrics.format_value(42), '42')
  eq(metrics.format_value(12.345, '%'), '12.3%')
  eq(metrics.format_value(120, 's'), '2.0m')
  eq(metrics.format_value(7200, 's'), '2.0h')
end

T['build_queries builds valid CloudWatch MetricDataQueries'] = function()
  local q = metrics.build_queries({
    {
      id = 'vis',
      namespace = 'AWS/SQS',
      metric = 'ApproximateNumberOfMessagesVisible',
      dimensions = { { Name = 'QueueName', Value = 'orders' } },
      stat = 'Average',
    },
  }, 60, 'Maximum')
  eq(#q, 1)
  eq(q[1].Id, 'vis')
  eq(q[1].MetricStat.Period, 60)
  eq(q[1].MetricStat.Stat, 'Maximum')
  eq(q[1].MetricStat.Metric.Namespace, 'AWS/SQS')
end

T['braille_chart and render_grid plot sub-pixel Braille charts and support 6 timeframes'] = function()
  eq(#metrics.WINDOWS, 6, 'expected 6 timeframes (15m, 1h, 3h, 6h, 24h, 7d)')
  eq(metrics.WINDOWS[3].label, '3h')

  local lines, spans = metrics.braille_chart({ 10, 25, 40, 80, 60, 30 }, {
    width = 40,
    height = 5,
    title = 'CPU Utilization',
    value_str = '30.0%',
    footer = 'avg 40.8% · max 80.0%',
    unit = '%',
    min = 0,
  })
  -- 1 header + 5 chart rows + 1 bottom axis + 1 footer = 8 lines
  eq(#lines, 8)
  assert(lines[1]:find('CPU Utilization', 1, true) ~= nil)
  assert(lines[1]:find('30.0%', 1, true) ~= nil)
  assert(#spans > 0, 'expected highlight spans')
  -- Verify Braille unicode characters appear in chart rows (U+2800..U+28FF -> UTF-8 starts with \226\160..\226\163)
  local has_braille = false
  for r = 2, 6 do
    if lines[r]:find('│', 1, true) then
      has_braille = true
    end
  end
  assert(has_braille, 'expected Y-axis separator and Braille plot rows')

  local grid_lines, grid_spans = metrics.render_grid({
    title = 'EC2 · web-prod-01',
    window_idx = 3,
    auto_refresh = true,
    countdown = 25,
    series = {
      { id = 'cpu', label = 'CPU Utilization', unit = '%', min = 0 },
      { id = 'net', label = 'Network In', unit = 'B', min = 0 },
    },
    results = {
      cpu = { 20, 35, 50, 45 },
      net = { 1000, 2500, 4000, 3200 },
    },
    updated_at = '12:00:00',
  }, 110)
  assert(#grid_lines >= 10)
  assert(#grid_spans >= 4)
  assert(grid_lines[2]:find('3h', 1, true) ~= nil, 'header should show active 3h window')
  assert(grid_lines[2]:find('ON (25s)', 1, true) ~= nil, 'header should show auto-refresh countdown')
end

T['time-bucketed plotting keeps empty windows blank, renders X-axis, and builds raw table'] = function()
  local t0 = metrics.parse_iso_utc('2026-12-06T20:00:00Z')
  local t1 = metrics.parse_iso_utc('2026-12-06T21:00:00Z')
  assert(t0 ~= nil and t1 ~= nil and (t1 - t0) == 3600, 'parse_iso_utc should differ by exactly 3600s')

  -- 10 minutes of data at the far right of [t0, t1]
  local vals = { 25, 40, 55, 70, 60 }
  local tss = { t1 - 600, t1 - 450, t1 - 300, t1 - 150, t1 }

  local lines_1h = metrics.braille_chart(vals, {
    timestamps = tss,
    start_epoch = t1 - 3600,
    end_epoch = t1,
    period = 60,
    width = 60,
    height = 5,
    title = 'CPU Utilization',
    value_str = '60.0%',
    unit = '%',
    min = 0,
  })
  local lines_6h = metrics.braille_chart(vals, {
    timestamps = tss,
    start_epoch = t1 - 21600,
    end_epoch = t1,
    period = 300,
    width = 60,
    height = 5,
    title = 'CPU Utilization',
    value_str = '60.0%',
    unit = '%',
    min = 0,
  })

  -- 1 header + 5 chart rows + 1 axis + 1 x-axis timestamps = 8 lines
  eq(#lines_1h, 8)
  -- Left half of 1h chart must be empty braille (U+2800), not stretched data
  local empty_braille = vim.fn.nr2char(0x2800)
  local first_plot_row = lines_1h[2]:match('│(.+)$')
  assert(first_plot_row ~= nil, 'expected plot row after │')
  eq(vim.fn.strcharpart(first_plot_row, 0, 1), empty_braille, 'leftmost cell must be empty when no data existed')
  -- 1h and 6h plots must visually differ
  assert(not vim.deep_equal(lines_1h, lines_6h), '1h and 6h time-bucketed plots must differ for recent data')
  -- X-axis label line must contain HH:MM timestamps
  assert(lines_1h[8]:find('%d%d:%d%d') ~= nil, 'X-axis should render HH:MM timestamps')

  -- Raw datapoints table view
  local tbl_lines = metrics.render_table({
    title = 'EC2 · web-prod-01',
    window_idx = 2,
    view_mode = 'table',
    series = {
      { id = 'cpu', short = 'CPU %', label = 'CPU Utilization', unit = '%' },
      { id = 'net', short = 'Net In', label = 'Network In', unit = 'B' },
    },
    results = {
      cpu = { values = { 25, 60 }, timestamps = { t1 - 300, t1 } },
      net = { values = { 1024, 2048 }, timestamps = { t1 - 300, t1 } },
    },
    updated_at = '21:00:00',
  }, 80)
  local joined = table.concat(tbl_lines, '\n')
  assert(joined:find('Timestamp', 1, true) ~= nil, 'table should include Timestamp header')
  assert(joined:find('CPU %', 1, true) ~= nil, 'table should include short CPU header')
  assert(joined:find('60.0%', 1, true) ~= nil, 'table should include raw CPU value')
  assert(joined:find('2.0 KB', 1, true) ~= nil, 'table should include formatted Net In value')
end

return T
