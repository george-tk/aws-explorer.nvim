local cli = require('aws-explorer.cli')
local icons = require('aws-explorer.ui.icons')

local M = {}

local BLOCKS = { '▁', '▂', '▃', '▄', '▅', '▆', '▇', '█' }

M.WINDOWS = {
  { key = '1', label = '15m', seconds = 900, period = 60 },
  { key = '2', label = '1h', seconds = 3600, period = 60 },
  { key = '3', label = '6h', seconds = 21600, period = 300 },
  { key = '4', label = '24h', seconds = 86400, period = 900 },
  { key = '5', label = '7d', seconds = 604800, period = 3600 },
}

M.STATS = { 'Average', 'Maximum', 'Minimum', 'Sum' }

---@param values number[]
---@param width? integer
---@return string
function M.sparkline(values, width)
  if type(values) ~= 'table' or #values == 0 then
    return '—'
  end
  width = width or 32

  local sampled = values
  if #values > width then
    sampled = {}
    local step = #values / width
    for i = 1, width do
      local s = math.floor((i - 1) * step) + 1
      local e = math.min(#values, math.floor(i * step))
      if e < s then
        e = s
      end
      local sum, cnt = 0, 0
      for j = s, e do
        sum = sum + values[j]
        cnt = cnt + 1
      end
      table.insert(sampled, cnt > 0 and (sum / cnt) or 0)
    end
  end

  local min_v, max_v = sampled[1], sampled[1]
  for _, v in ipairs(sampled) do
    if v < min_v then
      min_v = v
    end
    if v > max_v then
      max_v = v
    end
  end

  local out = {}
  local span = max_v - min_v
  for _, v in ipairs(sampled) do
    local idx
    if span == 0 then
      idx = max_v == 0 and 1 or 4
    else
      idx = math.floor(((v - min_v) / span) * (#BLOCKS - 1) + 0.5) + 1
      idx = math.max(1, math.min(#BLOCKS, idx))
    end
    table.insert(out, BLOCKS[idx])
  end
  return table.concat(out)
end

---@param values number[]
---@return { latest?: number, avg?: number, max?: number, min?: number, count: integer }
function M.summarize(values)
  if type(values) ~= 'table' or #values == 0 then
    return { count = 0 }
  end
  local sum, min_v, max_v = 0, values[1], values[1]
  for _, v in ipairs(values) do
    sum = sum + v
    if v < min_v then
      min_v = v
    end
    if v > max_v then
      max_v = v
    end
  end
  return {
    latest = values[#values],
    avg = sum / #values,
    max = max_v,
    min = min_v,
    count = #values,
  }
end

---@param val number|nil
---@param unit? string
---@return string
function M.format_value(val, unit)
  if val == nil then
    return '—'
  end
  if unit == 'B' then
    return icons.format_bytes(math.floor(val + 0.5))
  elseif unit == '%' then
    return string.format('%.1f%%', val)
  elseif unit == 'ms' then
    return string.format('%.1f ms', val)
  elseif unit == 's' then
    if val >= 3600 then
      return string.format('%.1fh', val / 3600)
    elseif val >= 60 then
      return string.format('%.1fm', val / 60)
    end
    return string.format('%.0fs', val)
  end
  if math.abs(val - math.floor(val)) < 0.05 then
    return string.format('%.0f', val)
  end
  return string.format('%.2f', val)
end

---@param series table[]
---@param period integer
---@param stat_override? string
---@return table[]
function M.build_queries(series, period, stat_override)
  local queries = {}
  for i, s in ipairs(series) do
    table.insert(queries, {
      Id = s.id or ('m' .. tostring(i)),
      MetricStat = {
        Metric = {
          Namespace = s.namespace,
          MetricName = s.metric,
          Dimensions = s.dimensions or {},
        },
        Period = period,
        Stat = stat_override or s.stat or 'Average',
      },
      ReturnData = true,
    })
  end
  return queries
end

local function iso_utc(epoch)
  return os.date('!%Y-%m-%dT%H:%M:%SZ', epoch)
end

---@param view table
---@return string[]
function M.render_lines(view)
  local win_cfg = M.WINDOWS[view.window_idx] or M.WINDOWS[2]
  local stat = view.stat_override or 'default'
  local auto = view.auto_refresh and 'ON (30s)' or 'OFF'
  local lines = {
    (' %s %s'):format(icons.glyphs.metrics, view.title or 'CloudWatch Metrics'),
    (' Window: %s (period %ds)  ·  Stat: %s  ·  Auto-refresh: %s'):format(
      win_cfg.label,
      win_cfg.period,
      stat,
      auto
    ),
    ' Keys: [1]15m [2]1h [3]6h [4]24h [5]7d  [s]Stat  [r]Refresh  [a]Auto  [q]Close',
    string.rep('─', 92),
  }

  if view.loading then
    table.insert(lines, ' ' .. icons.glyphs.loading .. ' Fetching CloudWatch metrics...')
    return lines
  end

  if view.error then
    table.insert(lines, ' ' .. icons.glyphs.error .. ' ' .. tostring(view.error))
    return lines
  end

  table.insert(
    lines,
    string.format(' %-24s  %-32s  %9s  %9s  %9s', 'Metric', 'Trend', 'Latest', 'Avg', 'Max')
  )
  table.insert(lines, ' ' .. string.rep('─', 90))

  for i, s in ipairs(view.series) do
    local id = s.id or ('m' .. tostring(i))
    local vals = view.results[id] or {}
    local stats = M.summarize(vals)
    local spark = M.sparkline(vals, 32)
    table.insert(
      lines,
      string.format(
        ' %-24s  %-32s  %9s  %9s  %9s',
        (s.label or s.metric):sub(1, 24),
        spark,
        M.format_value(stats.latest, s.unit),
        M.format_value(stats.avg, s.unit),
        M.format_value(stats.max, s.unit)
      )
    )
  end

  if view.updated_at then
    table.insert(lines, '')
    table.insert(lines, ' Last updated: ' .. view.updated_at)
  end

  return lines
end

---@param opts { title: string, series: table[], window_idx?: integer }
function M.open(opts)
  local ok_drawer, drawer = pcall(require, 'aws-explorer.ui.drawer')
  local win = ok_drawer and drawer.editing_window() or vim.api.nvim_get_current_win()

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = 'aws-metrics'

  vim.api.nvim_set_current_win(win)
  vim.api.nvim_win_set_buf(win, buf)

  local view = {
    title = opts.title or 'CloudWatch Metrics',
    series = opts.series or {},
    window_idx = opts.window_idx or 2,
    stat_idx = 0,
    stat_override = nil,
    auto_refresh = false,
    loading = false,
    error = nil,
    results = {},
    updated_at = nil,
  }

  local timer = nil

  local function stop_timer()
    if timer then
      pcall(timer.stop, timer)
      pcall(timer.close, timer)
      timer = nil
    end
  end

  local function paint()
    if not vim.api.nvim_buf_is_valid(buf) then
      stop_timer()
      return
    end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, M.render_lines(view))
    vim.bo[buf].modifiable = false
  end

  local function fetch()
    if not vim.api.nvim_buf_is_valid(buf) then
      stop_timer()
      return
    end
    local win_cfg = M.WINDOWS[view.window_idx] or M.WINDOWS[2]
    local now = os.time()
    local queries = M.build_queries(view.series, win_cfg.period, view.stat_override)
    view.loading = true
    view.error = nil
    paint()

    cli.run({
      'cloudwatch',
      'get-metric-data',
      '--metric-data-queries',
      vim.json.encode(queries),
      '--start-time',
      iso_utc(now - win_cfg.seconds),
      '--end-time',
      iso_utc(now),
      '--scan-by',
      'TimestampAscending',
    }, function(err, data)
      view.loading = false
      if err then
        view.error = err.message or tostring(err)
        paint()
        return
      end
      local results = {}
      for _, r in ipairs((data and data.MetricDataResults) or {}) do
        if r.Id then
          results[r.Id] = r.Values or {}
        end
      end
      view.results = results
      view.updated_at = os.date('%H:%M:%S')
      paint()
    end)
  end

  local function close()
    stop_timer()
    if vim.api.nvim_win_is_valid(win) and #vim.api.nvim_tabpage_list_wins(0) > 1 then
      vim.api.nvim_win_close(win, true)
    elseif vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end

  for idx, w in ipairs(M.WINDOWS) do
    vim.keymap.set('n', w.key, function()
      view.window_idx = idx
      fetch()
    end, { buffer = buf, silent = true, nowait = true })
  end

  vim.keymap.set('n', 's', function()
    view.stat_idx = (view.stat_idx + 1) % (#M.STATS + 1)
    view.stat_override = view.stat_idx == 0 and nil or M.STATS[view.stat_idx]
    fetch()
  end, { buffer = buf, silent = true, nowait = true })

  vim.keymap.set('n', 'r', fetch, { buffer = buf, silent = true, nowait = true })

  vim.keymap.set('n', 'a', function()
    view.auto_refresh = not view.auto_refresh
    stop_timer()
    if view.auto_refresh then
      timer = vim.uv.new_timer()
      timer:start(30000, 30000, vim.schedule_wrap(fetch))
    end
    paint()
  end, { buffer = buf, silent = true, nowait = true })

  vim.keymap.set('n', 'q', close, { buffer = buf, silent = true, nowait = true })
  vim.keymap.set('n', '<Esc>', close, { buffer = buf, silent = true, nowait = true })

  vim.api.nvim_create_autocmd('BufWipeout', {
    buffer = buf,
    once = true,
    callback = stop_timer,
  })

  fetch()
  return buf, win
end

return M
