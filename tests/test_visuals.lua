local card = require('aws-explorer.ui.card')
local drawer = require('aws-explorer.ui.drawer')
local metrics = require('aws-explorer.ui.metrics')
local lv = require('aws-explorer.ui.log_viewer')
local s3 = require('aws-explorer.services.s3')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

T['drawer.env_badge_hl classifies prod, nonprod, staging, dev, and local accurately'] = function()
  local hl_prod, tag_prod = drawer.env_badge_hl({ profile = 'acme-prod-admin' })
  eq(hl_prod, 'AwsExplorerEnvProd')
  eq(tag_prod, 'PROD')

  local hl_nonprod, tag_nonprod = drawer.env_badge_hl({ profile = 'acme-nonprod' })
  eq(hl_nonprod, 'AwsExplorerEnvStaging')
  eq(tag_nonprod, 'STG')

  local hl_dev, tag_dev = drawer.env_badge_hl({ profile = 'sandbox-dev' })
  eq(hl_dev, 'AwsExplorerEnvDev')
  eq(tag_dev, 'DEV')

  local hl_local, tag_local = drawer.env_badge_hl({ endpoint_url = 'http://localhost:4566' })
  eq(hl_local, 'AwsExplorerEnvDev')
  eq(tag_local, 'LOCAL')
end

T['card.highlight_spans highlights keys, status badges, section headers, and keybind chips'] = function()
  local spans = card.highlight_spans({
    'State:         ● running',
    'Alarm:         ● ALARM',
    'Tags:',
    'Keys: [l/M] Live Metrics  [s] SSM Shell',
  })
  local hls = {}
  for _, sp in ipairs(spans) do
    hls[sp.hl] = true
  end
  assert(hls.AwsCardKey, 'expected AwsCardKey')
  assert(hls.AwsCardOk, 'expected AwsCardOk for ● running')
  assert(hls.AwsCardErr, 'expected AwsCardErr for ● ALARM')
  assert(hls.AwsCardSection, 'expected AwsCardSection for Tags:')
  assert(hls.AwsCardChip, 'expected AwsCardChip for [l/M]')
end

T['metrics gauge_bar and Braille threshold line render cleanly'] = function()
  eq(metrics.gauge_bar(50, 10), '[█████░░░░░]')
  eq(metrics.gauge_bar(100, 5), '[█████]')

  local lines = metrics.braille_chart({ 10, 20, 30 }, {
    width = 40,
    height = 5,
    threshold = 70,
    unit = '%',
    min = 0,
  })
  local joined = table.concat(lines, '\n')
  assert(joined:find('┄', 1, true) ~= nil, 'expected horizontal threshold line ┄')
end

T['log_viewer.build_histogram counts error/warn spikes and s3.format_size_bar scales proportionally'] = function()
  local parsed = lv.parse_lines({
    '2026-12-07T15:01:01Z INFO [api] ok',
    '2026-12-07T15:01:02Z WARN [api] slow',
    '2026-12-07T15:01:03Z ERROR [api] failed',
  })
  local hist = lv.build_histogram(parsed.rows, 10)
  assert(hist ~= nil)
  eq(hist.err_count, 1)
  eq(hist.warn_count, 1)
  assert(hist.text:find('Activity:', 1, true) ~= nil)

  local full = s3.format_size_bar(1024 * 1024, 1024 * 1024)
  local half = s3.format_size_bar(512 * 1024, 1024 * 1024)
  assert(full:find('█████', 1, true) ~= nil, 'max sibling should render full 5-block bar')
  assert(half:find('█', 1, true) ~= nil and half:find('░', 1, true) ~= nil, 'half sibling should render partial bar')
end

return T
