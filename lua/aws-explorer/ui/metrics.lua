local cli = require('aws-explorer.cli')
local icons = require('aws-explorer.ui.icons')

local M = {}

local NS = vim.api.nvim_create_namespace('aws_explorer_metrics')
local BLOCKS = { '▁', '▂', '▃', '▄', '▅', '▆', '▇', '█' }
local BRAILLE_BASE = 0x2800
local LEFT_DOT = { 1, 2, 4, 64 }
local RIGHT_DOT = { 8, 16, 32, 128 }

M.WINDOWS = {
  { key = '1', label = '15m', seconds = 900, period = 60 },
  { key = '2', label = '1h', seconds = 3600, period = 60 },
  { key = '3', label = '3h', seconds = 10800, period = 300 },
  { key = '4', label = '6h', seconds = 21600, period = 300 },
  { key = '5', label = '24h', seconds = 86400, period = 900 },
  { key = '6', label = '7d', seconds = 604800, period = 3600 },
}

M.STATS = { 'Average', 'Maximum', 'Minimum', 'Sum' }
M.VIEWS = { 'charts', 'summary', 'table' }

local function setup_highlights()
  local links = {
    AwsMetricsTitle = 'Title',
    AwsMetricsHeader = 'Comment',
    AwsMetricsAxis = 'Comment',
    AwsMetricsOk = 'DiagnosticOk',
    AwsMetricsWarn = 'DiagnosticWarn',
    AwsMetricsErr = 'DiagnosticError',
    AwsMetricsInfo = 'DiagnosticInfo',
    AwsMetricsValue = 'Number',
  }
  for name, target in pairs(links) do
    vim.api.nvim_set_hl(0, name, { link = target, default = true })
  end
end

--- Parse an ISO-8601 UTC timestamp string (or numeric epoch) into UTC epoch seconds.
---@param ts string|number|nil
---@return integer|nil
function M.parse_iso_utc(ts)
  if type(ts) == 'number' then
    return math.floor(ts)
  end
  if type(ts) ~= 'string' or ts == '' then
    return nil
  end
  local y, m, d, H, Min, S = ts:match('^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)')
  if not y then
    return nil
  end
  -- Compute UTC epoch via os.time delta so local timezone/DST never skews it
  local now = os.time()
  local local_t = os.date('*t', now)
  local utc_t = os.date('!*t', now)
  local tz_offset = os.difftime(os.time(local_t), os.time(utc_t))
  local raw = os.time({
    year = tonumber(y),
    month = tonumber(m),
    day = tonumber(d),
    hour = tonumber(H),
    min = tonumber(Min),
    sec = tonumber(S),
    isdst = false,
  })
  return math.floor(raw + tz_offset)
end

local function format_x_tick(epoch, window_seconds)
  if not epoch then
    return ''
  end
  if (window_seconds or 3600) >= 604800 then
    return os.date('%m-%d', epoch)
  end
  return os.date('%H:%M', epoch)
end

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

local function format_y_axis(v, unit)
  local s
  if unit == 'B' then
    if v >= 1024 * 1024 * 1024 then
      s = string.format('%.1f GB', v / (1024 * 1024 * 1024))
    elseif v >= 1024 * 1024 then
      s = string.format('%.1f MB', v / (1024 * 1024))
    elseif v >= 1024 then
      s = string.format('%.0f KB', v / 1024)
    else
      s = string.format('%.0f B', v)
    end
  elseif unit == '%' then
    s = v >= 100 and '100%' or string.format('%.1f%%', v)
  elseif v >= 10000 then
    s = string.format('%.1fk', v / 1000)
  elseif v >= 100 then
    s = tostring(math.floor(v + 0.5))
  elseif v >= 10 then
    s = string.format('%.1f', v)
  else
    s = string.format('%.2f', v)
  end
  if #s > 7 then
    s = s:sub(1, 7)
  end
  return string.format('%7s', s)
end

local function pick_series_hl(series, stats)
  if series.hl then
    return series.hl
  end
  local latest = stats and stats.latest
  if latest == nil then
    return 'AwsMetricsAxis'
  end
  if series.warn_above or series.err_above then
    if series.err_above and latest >= series.err_above then
      return 'AwsMetricsErr'
    end
    if series.warn_above and latest >= series.warn_above then
      return 'AwsMetricsWarn'
    end
    return 'AwsMetricsOk'
  end
  if series.unit == '%' then
    if latest >= 85 then
      return 'AwsMetricsErr'
    elseif latest >= 70 then
      return 'AwsMetricsWarn'
    end
    return 'AwsMetricsOk'
  end
  return 'AwsMetricsInfo'
end

local function set_braille_dot(grid, cc, abs_dot, col_dots, height)
  local cr = math.floor(abs_dot / 4)
  local dr = abs_dot % 4
  if cr >= 0 and cr < height then
    local bit = col_dots[dr + 1]
    if math.floor(grid[cc][cr] / bit) % 2 == 0 then
      grid[cc][cr] = grid[cc][cr] + bit
    end
  end
end

local function build_x_axis_labels(axis_w, chart_cols, start_epoch, end_epoch)
  if not (start_epoch and end_epoch and end_epoch > start_epoch) then
    return nil
  end
  local span = end_epoch - start_epoch
  local tick_count = chart_cols >= 44 and 5 or 3
  local buf = {}
  for i = 1, chart_cols do
    buf[i] = ' '
  end

  for i = 0, tick_count - 1 do
    local frac = i / (tick_count - 1)
    local epoch = math.floor(start_epoch + span * frac + 0.5)
    local lbl = format_x_tick(epoch, span)
    local pos
    if i == 0 then
      pos = 1
    elseif i == tick_count - 1 then
      pos = math.max(1, chart_cols - #lbl + 1)
    else
      pos = math.floor(frac * (chart_cols - 1)) + 1 - math.floor(#lbl / 2)
      pos = math.max(1, math.min(chart_cols - #lbl + 1, pos))
    end
    for c = 1, #lbl do
      local idx = pos + c - 1
      if idx >= 1 and idx <= chart_cols then
        buf[idx] = lbl:sub(c, c)
      end
    end
  end

  return string.rep(' ', axis_w + 1) .. table.concat(buf)
end

--- Render a compact horizontal percentage gauge bar like `[███████░░░]`.
---@param pct number|nil
---@param width? integer
---@return string
function M.gauge_bar(pct, width)
  if type(pct) ~= 'number' then
    return ''
  end
  width = width or 10
  local clamped = math.max(0, math.min(100, pct))
  local filled = math.floor((clamped / 100) * width + 0.5)
  return '[' .. string.rep('█', filled) .. string.rep('░', width - filled) .. ']'
end

--- Render a high-resolution Unicode Braille (2x4 sub-pixel) line chart.
--- When `opts.timestamps`, `opts.start_epoch`, and `opts.end_epoch` are provided,
--- datapoints are plotted at their true horizontal time position (leaving empty windows blank).
---@param values number[]
---@param opts? { timestamps?: integer[], start_epoch?: integer, end_epoch?: integer, period?: integer, width?: integer, height?: integer, title?: string, value_str?: string, footer?: string, unit?: string, min?: number, max?: number, hl?: string }
---@return string[] lines
---@return table[] spans
function M.braille_chart(values, opts)
  opts = opts or {}
  values = type(values) == 'table' and values or {}
  local width = math.max(28, opts.width or 72)
  local height = math.max(3, opts.height or 5)
  local hl = opts.hl or 'AwsMetricsOk'
  local sep = '│'
  local axis_w = 7
  local chart_cols = math.max(12, width - axis_w - 1)
  local data_width = chart_cols * 2

  -- Min / max scaling
  local min_v, max_v = opts.min, opts.max
  if not min_v or not max_v then
    local lo, hi = math.huge, -math.huge
    for _, v in ipairs(values) do
      if v < lo then
        lo = v
      end
      if v > hi then
        hi = v
      end
    end
    if lo == math.huge then
      lo, hi = 0, 1
    end
    if not min_v then
      min_v = math.min(0, lo)
    end
    if not max_v then
      max_v = hi
    end
  end
  if type(opts.threshold) == 'number' and opts.threshold > max_v then
    max_v = opts.threshold
  end
  if max_v <= min_v then
    local eps = math.max(math.abs(min_v) * 0.1, 1)
    max_v = min_v + eps
  end
  local range = max_v - min_v
  local dot_h = height * 4

  local function val_to_dot(v)
    local norm = math.max(0, math.min(1, (v - min_v) / range))
    return math.floor((1 - norm) * (dot_h - 1) + 0.5)
  end

  local thresh_row = nil
  if type(opts.threshold) == 'number' and opts.threshold >= min_v and opts.threshold <= max_v then
    thresh_row = math.floor(val_to_dot(opts.threshold) / 4)
  end

  local grid = {}
  for c = 1, chart_cols do
    grid[c] = {}
    for r = 0, height - 1 do
      grid[c][r] = 0
    end
  end

  local has_data = #values > 0
  local use_time_axis = has_data
    and type(opts.timestamps) == 'table'
    and #opts.timestamps == #values
    and opts.start_epoch
    and opts.end_epoch
    and opts.end_epoch > opts.start_epoch

  if use_time_axis then
    -- Plot datapoints strictly at their true time bucket inside [start_epoch, end_epoch]
    local start_e, end_e = opts.start_epoch, opts.end_epoch
    local span = end_e - start_e
    local max_gap = math.max((opts.period or 60) * 3, span / data_width * 2.5)

    -- Collect and sort (ts, val) pairs
    local pts = {}
    for i = 1, #values do
      local ts = opts.timestamps[i]
      if ts and ts >= start_e and ts <= end_e then
        table.insert(pts, { ts = ts, val = values[i] })
      end
    end
    table.sort(pts, function(a, b)
      return a.ts < b.ts
    end)

    -- Average collisions in the same sub-column, preserving exact timestamps
    local buckets = {}
    for _, pt in ipairs(pts) do
      local dc = math.floor(((pt.ts - start_e) / span) * (data_width - 1) + 0.5) + 1
      dc = math.max(1, math.min(data_width, dc))
      local b = buckets[dc]
      if not b then
        buckets[dc] = { sum = pt.val, cnt = 1, ts = pt.ts }
      else
        b.sum = b.sum + pt.val
        b.cnt = b.cnt + 1
        b.ts = pt.ts
      end
    end

    local cols = vim.tbl_keys(buckets)
    table.sort(cols)

    local prev_dc, prev_dot, prev_ts = nil, nil, nil
    for _, dc in ipairs(cols) do
      local b = buckets[dc]
      local dot = val_to_dot(b.sum / b.cnt)
      local cc = math.ceil(dc / 2)
      local col_dots = (dc % 2 == 1) and LEFT_DOT or RIGHT_DOT
      set_braille_dot(grid, cc, dot, col_dots, height)

      -- Connect consecutive points only if within contiguous sampling gap
      if prev_dc and (b.ts - prev_ts) <= max_gap then
        local steps = math.max(1, dc - prev_dc)
        for s = 0, steps do
          local interp_dc = prev_dc + s
          local frac = s / steps
          local interp_dot = math.floor(prev_dot + (dot - prev_dot) * frac + 0.5)
          local icc = math.ceil(interp_dc / 2)
          local icol = (interp_dc % 2 == 1) and LEFT_DOT or RIGHT_DOT
          if s > 0 then
            local p_frac = (s - 1) / steps
            local p_dot = math.floor(prev_dot + (dot - prev_dot) * p_frac + 0.5)
            for d = math.min(p_dot, interp_dot), math.max(p_dot, interp_dot) do
              set_braille_dot(grid, icc, d, icol, height)
            end
          else
            set_braille_dot(grid, icc, interp_dot, icol, height)
          end
        end
      end
      prev_dc, prev_dot, prev_ts = dc, dot, b.ts
    end
  elseif has_data then
    -- Fallback index-based plotting when no timestamps are supplied
    local sampled = {}
    if #values == 1 then
      for i = 1, data_width do
        sampled[i] = values[1]
      end
    elseif #values < data_width then
      for i = 1, data_width do
        local pos = ((i - 1) / (data_width - 1)) * (#values - 1) + 1
        local lo = math.floor(pos)
        local hi = math.min(#values, lo + 1)
        local frac = pos - lo
        sampled[i] = values[lo] * (1 - frac) + values[hi] * frac
      end
    else
      local step = #values / data_width
      for i = 1, data_width do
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
        sampled[i] = cnt > 0 and (sum / cnt) or min_v
      end
    end
    local dots = {}
    for i = 1, data_width do
      dots[i] = val_to_dot(sampled[i])
    end
    for dc = 1, data_width do
      local cc = math.ceil(dc / 2)
      local col_dots = (dc % 2 == 1) and LEFT_DOT or RIGHT_DOT
      local curr = dots[dc]
      local prev = dc > 1 and dots[dc - 1] or curr
      for abs_dot = math.min(prev, curr), math.max(prev, curr) do
        set_braille_dot(grid, cc, abs_dot, col_dots, height)
      end
    end
  end

  local lines, spans = {}, {}
  local title = opts.title or ''
  local val_str = opts.value_str or ''
  if title ~= '' or val_str ~= '' then
    local gap = math.max(1, width - vim.fn.strdisplaywidth(title) - vim.fn.strdisplaywidth(val_str))
    local hdr = title .. string.rep(' ', gap) .. val_str
    table.insert(lines, hdr)
    if title ~= '' then
      table.insert(spans, { line = 0, start_col = 0, end_col = #title, hl = 'AwsMetricsTitle' })
    end
    if val_str ~= '' then
      table.insert(spans, { line = 0, start_col = #hdr - #val_str, end_col = #hdr, hl = hl })
    end
  end

  for r = 0, height - 1 do
    local y_lbl
    if r == 0 then
      y_lbl = format_y_axis(max_v, opts.unit)
    elseif r == height - 1 then
      y_lbl = format_y_axis(min_v, opts.unit)
    elseif r == math.floor(height / 2) then
      y_lbl = format_y_axis((min_v + max_v) / 2, opts.unit)
    else
      y_lbl = string.rep(' ', axis_w)
    end

    local chars = {}
    for c = 1, chart_cols do
      if grid[c][r] == 0 and thresh_row ~= nil and r == thresh_row then
        table.insert(chars, '┄')
      else
        table.insert(chars, vim.fn.nr2char(BRAILLE_BASE + grid[c][r]))
      end
    end
    local plot = table.concat(chars)
    local line = y_lbl .. sep .. plot
    local lidx = #lines
    table.insert(lines, line)

    table.insert(spans, { line = lidx, start_col = 0, end_col = #y_lbl + #sep, hl = 'AwsMetricsAxis' })
    local plot_hl = (thresh_row ~= nil and r == thresh_row and not has_data) and 'AwsMetricsWarn' or (has_data and hl or 'AwsMetricsAxis')
    table.insert(spans, { line = lidx, start_col = #y_lbl + #sep, end_col = #line, hl = plot_hl })
  end

  -- Bottom X-axis line
  local axis_line = string.rep(' ', axis_w) .. '└' .. string.rep('─', chart_cols)
  local aidx = #lines
  table.insert(lines, axis_line)
  table.insert(spans, { line = aidx, start_col = 0, end_col = #axis_line, hl = 'AwsMetricsAxis' })

  -- X-axis timestamp ticks
  local x_labels = build_x_axis_labels(axis_w, chart_cols, opts.start_epoch, opts.end_epoch)
  if x_labels then
    local xidx = #lines
    table.insert(lines, x_labels)
    table.insert(spans, { line = xidx, start_col = 0, end_col = #x_labels, hl = 'AwsMetricsAxis' })
  end

  if opts.footer and opts.footer ~= '' then
    local fline = string.rep(' ', axis_w + 1) .. opts.footer
    local fidx = #lines
    table.insert(lines, fline)
    table.insert(spans, { line = fidx, start_col = 0, end_col = #fline, hl = 'AwsMetricsHeader' })
  end

  return lines, spans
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

local function get_series_data(view, id)
  local entry = view.results and view.results[id]
  if type(entry) ~= 'table' then
    return {}, {}
  end
  if entry.values then
    return entry.values, entry.timestamps or {}
  end
  return entry, {}
end

local function header_lines(view, total_w)
  local win_cfg = M.WINDOWS[view.window_idx] or M.WINDOWS[2]
  local stat = view.stat_override or 'default'
  local auto
  if view.auto_refresh then
    local rem = view.countdown or view.refresh_secs or 30
    auto = ('ON (%ds)'):format(rem)
  else
    auto = 'OFF'
  end
  local vname = view.view_mode or (view.compact and 'summary' or 'charts')
  local busy = view.loading and ('  ' .. icons.glyphs.loading .. ' updating...') or ''
  local updated = view.updated_at and (' · ' .. view.updated_at) or ''
  local sep_w = math.max(36, (total_w or 76) - 2)
  local close_hint = view.in_preview and '[h/<C-k>]Back' or '[q]Close'
  return {
    (' %s %s%s'):format(icons.glyphs.metrics, view.title or 'CloudWatch Metrics', busy),
    (' Window: %s (%ds) · Stat: %s · View: %s · Auto: %s%s'):format(
      win_cfg.label,
      win_cfg.period,
      stat,
      vname,
      auto,
      updated
    ),
    (' [1]15m [2]1h [3]3h [4]6h [5]24h [6]7d  [v]View  [s]Stat  [a]Auto  [r]Refresh  ' .. close_hint),
    ' ' .. string.rep('─', sep_w),
  }
end

--- Summary view: 1 row per metric with sparkline + latest/avg/max/min/pts.
---@param view table
---@param total_width? integer
---@return string[] lines
---@return table[] spans
function M.render_lines(view, total_width)
  local width = math.max(50, total_width or 92)
  local lines = header_lines(view, width)
  local spans = {
    { line = 0, start_col = 0, end_col = #lines[1], hl = 'AwsMetricsTitle' },
    { line = 1, start_col = 0, end_col = #lines[2], hl = 'AwsMetricsHeader' },
    { line = 2, start_col = 0, end_col = #lines[3], hl = 'AwsMetricsHeader' },
    { line = 3, start_col = 0, end_col = #lines[4], hl = 'AwsMetricsAxis' },
  }

  if view.loading and not view.updated_at then
    table.insert(lines, ' ' .. icons.glyphs.loading .. ' Fetching CloudWatch metrics...')
    return lines, spans
  end

  if view.error then
    table.insert(lines, ' ' .. icons.glyphs.error .. ' ' .. tostring(view.error))
    return lines, spans
  end

  local spark_w = math.max(12, math.min(28, width - 58))
  table.insert(
    lines,
    string.format(' %-22s  %-' .. spark_w .. 's  %8s  %8s  %8s  %4s', 'Metric', 'Trend', 'Latest', 'Avg', 'Max', 'Pts')
  )
  table.insert(lines, ' ' .. string.rep('─', math.max(40, width - 2)))

  for i, s in ipairs(view.series) do
    local id = s.id or ('m' .. tostring(i))
    local vals = get_series_data(view, id)
    local stats = M.summarize(vals)
    local spark = M.sparkline(vals, spark_w)
    local row = string.format(
      ' %-22s  %-' .. spark_w .. 's  %8s  %8s  %8s  %4d',
      (s.label or s.metric):sub(1, 22),
      spark,
      M.format_value(stats.latest, s.unit),
      M.format_value(stats.avg, s.unit),
      M.format_value(stats.max, s.unit),
      stats.count
    )
    table.insert(lines, row)
  end

  return lines, spans
end

--- Raw Datapoints Table view: exact timestamped rows across all series (newest first).
---@param view table
---@param total_width? integer
---@return string[] lines
---@return table[] spans
function M.render_table(view, total_width)
  local width = math.max(50, total_width or 92)
  local lines = header_lines(view, width)
  local spans = {
    { line = 0, start_col = 0, end_col = #lines[1], hl = 'AwsMetricsTitle' },
    { line = 1, start_col = 0, end_col = #lines[2], hl = 'AwsMetricsHeader' },
    { line = 2, start_col = 0, end_col = #lines[3], hl = 'AwsMetricsHeader' },
    { line = 3, start_col = 0, end_col = #lines[4], hl = 'AwsMetricsAxis' },
  }

  if view.loading and not view.updated_at then
    table.insert(lines, ' ' .. icons.glyphs.loading .. ' Fetching CloudWatch metrics...')
    return lines, spans
  end

  if view.error then
    table.insert(lines, ' ' .. icons.glyphs.error .. ' ' .. tostring(view.error))
    return lines, spans
  end

  -- Group all values by timestamp
  local by_ts = {}
  local ts_list = {}
  for i, s in ipairs(view.series or {}) do
    local id = s.id or ('m' .. tostring(i))
    local vals, tss = get_series_data(view, id)
    for j = 1, #vals do
      local key = tss[j] or j
      if not by_ts[key] then
        by_ts[key] = {}
        table.insert(ts_list, key)
      end
      by_ts[key][id] = vals[j]
    end
  end

  if #ts_list == 0 then
    table.insert(lines, '')
    table.insert(lines, ' No datapoints returned in this time window.')
    return lines, spans
  end

  table.sort(ts_list, function(a, b)
    return a > b
  end)

  local col_w = 11
  local hdr_parts = { string.format(' %-19s', 'Timestamp') }
  for _, s in ipairs(view.series or {}) do
    local short = (s.short or s.label or s.metric):sub(1, col_w)
    table.insert(hdr_parts, string.format('  %' .. col_w .. 's', short))
  end
  local hdr_line = table.concat(hdr_parts)
  table.insert(lines, hdr_line)
  table.insert(spans, { line = #lines - 1, start_col = 0, end_col = #hdr_line, hl = 'AwsMetricsTitle' })
  table.insert(lines, ' ' .. string.rep('─', math.max(40, vim.fn.strdisplaywidth(hdr_line) - 1)))

  for _, ts in ipairs(ts_list) do
    local ts_str = type(ts) == 'number' and ts > 1000000000 and os.date('%Y-%m-%d %H:%M:%S', ts) or tostring(ts)
    local parts = { string.format(' %-19s', ts_str) }
    local row_vals = by_ts[ts]
    for i, s in ipairs(view.series or {}) do
      local id = s.id or ('m' .. tostring(i))
      local v = row_vals[id]
      table.insert(parts, string.format('  %' .. col_w .. 's', M.format_value(v, s.unit)))
    end
    table.insert(lines, table.concat(parts))
  end

  return lines, spans
end

--- Single-column full-width Braille charts with true X-axis timestamps.
---@param view table
---@param total_width? integer
---@return string[] lines
---@return table[] spans
function M.render_grid(view, total_width)
  local width = math.max(40, total_width or 80)
  local lines = header_lines(view, width)
  local spans = {
    { line = 0, start_col = 0, end_col = #lines[1], hl = 'AwsMetricsTitle' },
    { line = 1, start_col = 0, end_col = #lines[2], hl = 'AwsMetricsHeader' },
    { line = 2, start_col = 0, end_col = #lines[3], hl = 'AwsMetricsHeader' },
    { line = 3, start_col = 0, end_col = #lines[4], hl = 'AwsMetricsAxis' },
  }

  if view.loading and not view.updated_at then
    table.insert(lines, '')
    table.insert(lines, ' ' .. icons.glyphs.loading .. ' Fetching CloudWatch metrics...')
    return lines, spans
  end

  if view.error then
    table.insert(lines, '')
    local eline = ' ' .. icons.glyphs.error .. ' ' .. tostring(view.error)
    table.insert(lines, eline)
    table.insert(spans, { line = #lines - 1, start_col = 0, end_col = #eline, hl = 'AwsMetricsErr' })
    return lines, spans
  end

  if #(view.series or {}) == 0 then
    table.insert(lines, '')
    table.insert(lines, ' No metrics configured.')
    return lines, spans
  end

  local win_cfg = M.WINDOWS[view.window_idx] or M.WINDOWS[2]
  local chart_w = math.max(28, width - 2)

  for i, s in ipairs(view.series) do
    local id = s.id or ('m' .. tostring(i))
    local vals, tss = get_series_data(view, id)
    local stats = M.summarize(vals)
    local hl = pick_series_hl(s, stats)
    local latest_s = M.format_value(stats.latest, s.unit)
    local header_val = latest_s
    if s.unit == '%' and stats.latest ~= nil then
      header_val = M.gauge_bar(stats.latest, 10) .. ' ' .. latest_s
    end
    local thresh = s.warn_above or s.err_above
    if type(thresh) == 'number' then
      header_val = header_val .. (' (thresh %s)'):format(M.format_value(thresh, s.unit))
    end
    local footer = stats.count > 0
        and ('latest %s  ·  avg %s  ·  max %s  ·  min %s  (%d pts)'):format(
          latest_s,
          M.format_value(stats.avg, s.unit),
          M.format_value(stats.max, s.unit),
          M.format_value(stats.min, s.unit),
          stats.count
        )
      or 'no datapoints in this window'

    local c_lines, c_spans = M.braille_chart(vals, {
      timestamps = tss,
      start_epoch = view.start_epoch,
      end_epoch = view.end_epoch,
      period = win_cfg.period,
      threshold = thresh,
      width = chart_w,
      height = 5,
      title = s.label or s.metric,
      value_str = header_val,
      footer = footer,
      unit = s.unit,
      min = s.min,
      max = s.max,
      hl = hl,
    })

    table.insert(lines, '')
    local base = #lines
    for _, l in ipairs(c_lines) do
      table.insert(lines, ' ' .. l)
    end
    for _, sp in ipairs(c_spans) do
      table.insert(spans, {
        line = base + sp.line,
        start_col = sp.start_col + 1,
        end_col = sp.end_col + 1,
        hl = sp.hl,
      })
    end
  end

  return lines, spans
end

local function compute_usable_width(win)
  if not (win and vim.api.nvim_win_is_valid(win)) then
    return 80
  end
  local w = vim.api.nvim_win_get_width(win)
  local info = vim.fn.getwininfo(win)[1]
  local textoff = (info and info.textoff) or 0
  return math.max(36, w - textoff - 1)
end

local function create_controller(buf, win, opts)
  setup_highlights()

  if win and vim.api.nvim_win_is_valid(win) then
    pcall(function()
      vim.wo[win].wrap = false
      vim.wo[win].number = false
      vim.wo[win].relativenumber = false
      vim.wo[win].signcolumn = 'no'
      vim.wo[win].foldcolumn = '0'
      vim.wo[win].statuscolumn = ''
      vim.wo[win].list = false
      vim.wo[win].cursorline = false
    end)
  end

  local refresh_secs = opts.refresh_secs or 30
  local view = {
    title = opts.title or 'CloudWatch Metrics',
    series = vim.deepcopy(opts.series or {}),
    window_idx = opts.window_idx or 2,
    stat_idx = 0,
    stat_override = nil,
    auto_refresh = opts.auto_refresh == true,
    refresh_secs = refresh_secs,
    countdown = refresh_secs,
    view_idx = 1,
    view_mode = opts.view_mode or (opts.compact and 'summary' or 'charts'),
    in_preview = opts.in_preview == true,
    loading = false,
    error = nil,
    results = {},
    start_epoch = nil,
    end_epoch = nil,
    updated_at = nil,
  }

  local timer = nil
  local stopped = false
  local bound_keys = {}
  local aucmd_ids = {}

  local function stop_timer()
    if timer then
      pcall(timer.stop, timer)
      pcall(timer.close, timer)
      timer = nil
    end
  end

  local function paint()
    if stopped or not vim.api.nvim_buf_is_valid(buf) then
      stop_timer()
      return
    end
    local w = compute_usable_width(win)
    local lines, spans
    if view.view_mode == 'summary' then
      lines, spans = M.render_lines(view, w)
    elseif view.view_mode == 'table' then
      lines, spans = M.render_table(view, w)
    else
      lines, spans = M.render_grid(view, w)
    end
    pcall(function()
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
      for _, sp in ipairs(spans) do
        pcall(vim.api.nvim_buf_set_extmark, buf, NS, sp.line, sp.start_col, {
          end_col = sp.end_col,
          hl_group = sp.hl,
        })
      end
      vim.bo[buf].modifiable = false
    end)
  end

  local function fetch()
    if stopped or not vim.api.nvim_buf_is_valid(buf) then
      stop_timer()
      return
    end
    local win_cfg = M.WINDOWS[view.window_idx] or M.WINDOWS[2]
    local now = os.time()
    view.start_epoch = now - win_cfg.seconds
    view.end_epoch = now
    local queries = M.build_queries(view.series, win_cfg.period, view.stat_override)
    view.loading = true
    view.error = nil
    view.countdown = view.refresh_secs
    paint()

    cli.run({
      'cloudwatch',
      'get-metric-data',
      '--metric-data-queries',
      vim.json.encode(queries),
      '--start-time',
      iso_utc(view.start_epoch),
      '--end-time',
      iso_utc(view.end_epoch),
      '--scan-by',
      'TimestampAscending',
    }, function(err, data)
      if stopped then
        return
      end
      view.loading = false
      if err then
        view.error = err.message or tostring(err)
        paint()
        return
      end
      local results = {}
      for _, r in ipairs((data and data.MetricDataResults) or {}) do
        if r.Id then
          local vals = r.Values or {}
          local raw_ts = r.Timestamps or {}
          local parsed_ts = {}
          for i = 1, #vals do
            parsed_ts[i] = M.parse_iso_utc(raw_ts[i])
          end
          results[r.Id] = { values = vals, timestamps = parsed_ts }
        end
      end
      view.results = results
      view.updated_at = os.date('%H:%M:%S')
      view.countdown = view.refresh_secs
      paint()
    end)
  end

  local function start_timer()
    stop_timer()
    if stopped or not view.auto_refresh then
      return
    end
    view.countdown = view.refresh_secs
    timer = vim.uv.new_timer()
    timer:start(1000, 1000, vim.schedule_wrap(function()
      if stopped or not vim.api.nvim_buf_is_valid(buf) then
        stop_timer()
        return
      end
      if view.loading then
        return
      end
      view.countdown = (view.countdown or view.refresh_secs) - 1
      if view.countdown <= 0 then
        fetch()
      else
        paint()
      end
    end))
  end

  local function unbind_keys()
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    for _, k in ipairs(bound_keys) do
      pcall(vim.keymap.del, 'n', k, { buffer = buf })
    end
    bound_keys = {}
  end

  local function stop()
    if stopped then
      return
    end
    stopped = true
    stop_timer()
    for _, aid in ipairs(aucmd_ids) do
      pcall(vim.api.nvim_del_autocmd, aid)
    end
    aucmd_ids = {}
    if opts.in_preview then
      unbind_keys()
      if win and vim.api.nvim_win_is_valid(win) then
        pcall(function()
          vim.wo[win].wrap = true
        end)
      end
      local ok_d, drawer = pcall(require, 'aws-explorer.ui.drawer')
      if ok_d and drawer.sync_preview_nav then
        pcall(drawer.sync_preview_nav)
      end
    end
  end

  local function bind(key, fn)
    vim.keymap.set('n', key, fn, { buffer = buf, silent = true, nowait = true })
    table.insert(bound_keys, key)
  end

  for idx, wcfg in ipairs(M.WINDOWS) do
    bind(wcfg.key, function()
      view.window_idx = idx
      fetch()
    end)
  end

  bind('s', function()
    view.stat_idx = (view.stat_idx + 1) % (#M.STATS + 1)
    view.stat_override = view.stat_idx == 0 and nil or M.STATS[view.stat_idx]
    fetch()
  end)

  bind('v', function()
    view.view_idx = (view.view_idx % #M.VIEWS) + 1
    view.view_mode = M.VIEWS[view.view_idx]
    paint()
  end)

  bind('r', fetch)

  bind('a', function()
    view.auto_refresh = not view.auto_refresh
    if view.auto_refresh then
      start_timer()
    else
      stop_timer()
    end
    paint()
  end)

  local on_close = opts.on_close or function()
    stop()
    if vim.api.nvim_win_is_valid(win) and #vim.api.nvim_tabpage_list_wins(0) > 1 then
      vim.api.nvim_win_close(win, true)
    elseif vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end

  bind('q', on_close)
  if opts.in_preview then
    bind('h', on_close)
    bind('<M-h>', on_close)
  else
    bind('<Esc>', on_close)
  end

  table.insert(aucmd_ids, vim.api.nvim_create_autocmd('WinResized', {
    buffer = buf,
    callback = function()
      if not stopped then
        paint()
      end
    end,
  }))

  table.insert(aucmd_ids, vim.api.nvim_create_autocmd('BufWipeout', {
    buffer = buf,
    once = true,
    callback = stop,
  }))

  if view.auto_refresh then
    start_timer()
  end
  fetch()

  if type(opts.discover_series) == 'function' then
    opts.discover_series(function(extra)
      if stopped or not vim.api.nvim_buf_is_valid(buf) or type(extra) ~= 'table' or #extra == 0 then
        return
      end
      local seen = {}
      for _, s in ipairs(view.series) do
        seen[s.id] = true
      end
      local added = false
      for _, s in ipairs(extra) do
        if s.id and not seen[s.id] then
          table.insert(view.series, s)
          seen[s.id] = true
          added = true
        end
      end
      if added then
        fetch()
      end
    end)
  end

  return {
    stop = stop,
    refresh = fetch,
    buf = buf,
    win = win,
  }
end

--- Mount live CloudWatch metrics directly inside the right sidebar's bottom preview pane.
---@param picker table
---@param opts table
---@return table|nil controller
function M.mount_in_preview(picker, opts)
  if not (picker and picker.preview and picker.preview.win) then
    return M.open(opts)
  end
  if picker.layout and picker.layout:is_hidden('preview') then
    pcall(function()
      picker:toggle('preview')
    end)
  end
  local pwin = picker.preview.win.win
  local pbuf = picker.preview.win.buf
  if not (pwin and vim.api.nvim_win_is_valid(pwin) and pbuf and vim.api.nvim_buf_is_valid(pbuf)) then
    return M.open(opts)
  end

  pcall(function()
    picker.preview:set_title(opts.title or 'Live Metrics')
  end)

  local ctrl
  local mount_opts = vim.tbl_extend('force', {}, opts, {
    in_preview = true,
    on_close = function()
      if ctrl then
        ctrl.stop()
      end
      if opts.on_exit then
        opts.on_exit()
      end
      if picker.list and picker.list.win and picker.list.win.win and vim.api.nvim_win_is_valid(picker.list.win.win) then
        vim.api.nvim_set_current_win(picker.list.win.win)
      end
    end,
  })

  ctrl = create_controller(pbuf, pwin, mount_opts)
  pcall(vim.api.nvim_set_current_win, pwin)
  return ctrl
end

--- Open standalone live CloudWatch metrics in an editor buffer.
---@param opts { title: string, series: table[], window_idx?: integer, auto_refresh?: boolean, refresh_secs?: integer, compact?: boolean, discover_series?: fun(cb: fun(extra: table[])) }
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

  create_controller(buf, win, opts)
  return buf, win
end

return M
