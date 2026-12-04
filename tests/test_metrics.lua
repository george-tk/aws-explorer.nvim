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

return T
