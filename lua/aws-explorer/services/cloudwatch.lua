local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')
local icons = require('aws-explorer.ui.icons')
local popup = require('aws-explorer.ui.popup')
local json_ui = require('aws-explorer.ui.json')
local buffer_editor = require('aws-explorer.ui.buffer_editor')
local metrics_ui = require('aws-explorer.ui.metrics')
local log_viewer = require('aws-explorer.ui.log_viewer')
local card = require('aws-explorer.ui.card')

local M = {
  id = 'cloudwatch',
  name = 'CloudWatch',
  keymaps = {
    { key = 't', desc = 'Live Tail log group (--follow)', fn = 'tail' },
    { key = 'f', desc = 'Filter log events (--filter-pattern)', fn = 'filter_logs' },
    { key = 'Q', desc = 'Logs Insights query buffer', fn = 'insights_query' },
    { key = 'M', desc = 'Alarm live Braille metric chart', fn = 'metrics' },
    { key = 'T', desc = 'Set log group retention policy', fn = 'set_retention', mutating = true },
  },
  default_sort = { id = 'name', desc = false },
  default_preview = true,
}

local active_ctrl = nil -- { node_id?: string, stop: fun() }

local function stop_active()
  if active_ctrl and active_ctrl.stop then
    pcall(active_ctrl.stop)
  end
  active_ctrl = nil
end

function M.clear_preview_cache()
  stop_active()
end

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = 'AWS Explorer (CloudWatch)' })
end

local function ensure_writable()
  if state.context().read_only then
    notify('Active profile is read-only (󰌾). Mutation blocked.', vim.log.levels.WARN)
    return false
  end
  return true
end

local function yank(text, label)
  vim.fn.setreg('+', text)
  vim.fn.setreg('"', text)
  notify(('Yanked %s: %s'):format(label, text))
end

-------------------------------------------------------------------------------
-- Pure Formatters & Node Builders
-------------------------------------------------------------------------------

---@param ms_or_iso number|string|nil
---@return string
function M.format_timestamp(ms_or_iso)
  if type(ms_or_iso) == 'number' then
    local secs = ms_or_iso > 1000000000000 and math.floor(ms_or_iso / 1000) or math.floor(ms_or_iso)
    return os.date('%Y-%m-%d %H:%M:%S', secs)
  end
  if type(ms_or_iso) == 'string' and ms_or_iso ~= '' then
    local d, t = ms_or_iso:match('^(%d%d%d%d%-%d%d%-%d%d)[T ](%d%d:%d%d:%d%d)')
    if d and t then
      return d .. ' ' .. t
    end
    return ms_or_iso:sub(1, 19)
  end
  return '—'
end

---@param days? integer
---@return string
function M.format_retention(days)
  if type(days) == 'number' and days > 0 then
    return tostring(days) .. 'd'
  end
  return 'Never'
end

local ALARM_STATE = {
  ALARM = { label = '● ALARM', hl = 'DiagnosticError', rank = '1' },
  INSUFFICIENT_DATA = { label = '◐ INSUFF', hl = 'DiagnosticWarn', rank = '2' },
  OK = { label = '● OK', hl = 'DiagnosticOk', rank = '3' },
}

---@param st? string
---@return { label: string, hl: string, rank: string }
function M.format_alarm_state(st)
  local key = tostring(st or 'UNKNOWN'):upper()
  return ALARM_STATE[key] or { label = '? ' .. key:sub(1, 7), hl = 'Comment', rank = '9' }
end

---@param lg table
---@return table
function M.make_log_group_node(lg)
  local name = lg.logGroupName or ''
  local stored = tonumber(lg.storedBytes) or 0
  return {
    id = 'cw::lg::' .. name,
    service = 'cloudwatch',
    kind = 'log_group',
    group_name = name,
    name = name,
    label = name,
    arn = lg.arn,
    retention_days = lg.retentionInDays,
    retention_label = M.format_retention(lg.retentionInDays),
    stored_bytes = stored,
    stored_label = stored > 0 and icons.format_bytes(stored) or '0 B',
    created = M.format_timestamp(lg.creationTime),
    created_raw = tonumber(lg.creationTime) or 0,
    raw = lg,
    icon = icons.glyphs.log_group,
    icon_hl = 'AwsExplorerFolder',
    hl = 'AwsExplorerFile',
    expandable = true,
  }
end

---@param group_name string
---@param ls table
---@return table
function M.make_log_stream_node(group_name, ls)
  local sname = ls.logStreamName or ''
  local last_ts = tonumber(ls.lastEventTimestamp) or tonumber(ls.creationTime) or 0
  local stored = tonumber(ls.storedBytes) or 0
  return {
    id = 'cw::ls::' .. group_name .. '::' .. sname,
    service = 'cloudwatch',
    kind = 'log_stream',
    group_name = group_name,
    stream_name = sname,
    name = sname,
    label = sname,
    arn = ls.arn,
    stored_bytes = stored,
    stored_label = stored > 0 and icons.format_bytes(stored) or '—',
    last_event = M.format_timestamp(last_ts),
    last_event_raw = last_ts,
    first_event = M.format_timestamp(ls.firstEventTimestamp),
    raw = ls,
    icon = icons.glyphs.log_stream,
    icon_hl = 'AwsExplorerIconLog',
    hl = 'AwsExplorerFile',
    expandable = false,
  }
end

---@param alarm table
---@return table
function M.make_alarm_node(alarm)
  local name = alarm.AlarmName or 'unknown'
  local st = M.format_alarm_state(alarm.StateValue)
  return {
    id = 'cw::alarm::' .. name,
    service = 'cloudwatch',
    kind = 'alarm',
    alarm_name = name,
    name = name,
    label = name,
    arn = alarm.AlarmArn,
    state_value = alarm.StateValue or 'UNKNOWN',
    state_label = st.label,
    state_hl = st.hl,
    state_rank = st.rank .. '_' .. name:lower(),
    metric_name = alarm.MetricName or '—',
    namespace = alarm.Namespace,
    dimensions = alarm.Dimensions or {},
    statistic = alarm.Statistic or 'Average',
    threshold = alarm.Threshold,
    comparison = alarm.ComparisonOperator,
    state_reason = alarm.StateReason,
    updated = M.format_timestamp(alarm.StateUpdatedTimestamp),
    raw = alarm,
    icon = icons.glyphs.alarm,
    icon_hl = st.hl,
    hl = alarm.StateValue == 'ALARM' and 'DiagnosticError' or 'AwsExplorerFile',
    expandable = false,
  }
end

-------------------------------------------------------------------------------
-- Multi-Column Table Definitions (Unified Right Panel)
-------------------------------------------------------------------------------

M.columns = {
  {
    id = 'name',
    label = 'Name',
    sort_key = function(node)
      if node.kind == 'alarm' then
        return node.state_rank or node.name:lower()
      end
      return (node.name or node.label or ''):lower()
    end,
  },
  {
    id = 'status',
    label = 'Ret. / State',
    width = 11,
    sort_key = function(node)
      if node.kind == 'alarm' then
        return node.state_rank or '9'
      end
      return node.retention_days and string.format('%05d', node.retention_days) or '99999'
    end,
    format = function(node)
      if node.kind == 'alarm' then
        return node.state_label or '—', node.state_hl or 'AwsExplorerMeta'
      elseif node.kind == 'log_group' then
        return node.retention_label or 'Never', 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
  {
    id = 'size',
    label = 'Stored / Metric',
    width = 15,
    sort_key = function(node)
      if node.kind == 'alarm' then
        return (node.metric_name or ''):lower()
      end
      return node.stored_bytes or 0
    end,
    format = function(node)
      if node.kind == 'alarm' then
        return node.metric_name or '—', 'AwsExplorerMeta'
      elseif node.kind == 'log_group' or node.kind == 'log_stream' then
        return node.stored_label or '—', 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
  {
    id = 'last_event',
    label = 'Last Event / Updated',
    width = 19,
    default_desc = true,
    sort_key = function(node)
      return node.last_event_raw or node.created_raw or node.updated or ''
    end,
    format = function(node)
      if node.kind == 'log_stream' then
        return node.last_event or '—', 'AwsExplorerMeta'
      elseif node.kind == 'log_group' then
        return node.created or '—', 'AwsExplorerMeta'
      elseif node.kind == 'alarm' then
        return node.updated or '—', 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
}

function M.pin_top(node)
  if node.kind == 'log_group' then
    return 1
  elseif node.kind == 'alarms_folder' then
    return 2
  end
  return 3
end

-------------------------------------------------------------------------------
-- Root Node, Programmatic Ops & Tree Fetching
-------------------------------------------------------------------------------

function M.root_node()
  return {
    id = 'cw::root',
    service = 'cloudwatch',
    kind = 'service',
    name = 'CloudWatch',
    label = 'CloudWatch',
    icon = icons.glyphs.cloudwatch,
    icon_hl = 'AwsExplorerService',
    hl = 'AwsExplorerService',
    expandable = true,
  }
end

M.ops = {}

function M.ops.describe_log_groups(token, cb)
  if type(token) == 'function' then
    cb = token
    token = nil
  end
  local args = { 'logs', 'describe-log-groups', '--limit', '50' }
  if token and token ~= '' then
    vim.list_extend(args, { '--next-token', token })
  end
  cli.run(args, cb)
end

function M.ops.describe_log_streams(group_name, cb)
  cli.run({
    'logs',
    'describe-log-streams',
    '--log-group-name',
    group_name,
    '--order-by',
    'LastEventTime',
    '--descending',
    '--limit',
    '50',
  }, cb)
end

function M.ops.get_log_events(group_name, stream_name, opts, cb)
  if type(opts) == 'function' then
    cb = opts
    opts = {}
  end
  opts = opts or {}
  local args = {
    'logs',
    'get-log-events',
    '--log-group-name',
    group_name,
    '--log-stream-name',
    stream_name,
    '--limit',
    tostring(opts.limit or 200),
  }
  if opts.start_ms then
    vim.list_extend(args, { '--start-time', tostring(opts.start_ms) })
  end
  if opts.end_ms then
    vim.list_extend(args, { '--end-time', tostring(opts.end_ms) })
  end
  cli.run(args, cb)
end

function M.ops.filter_log_events(group_name, opts, cb)
  if type(opts) == 'function' then
    cb = opts
    opts = {}
  end
  opts = opts or {}
  local args = {
    'logs',
    'filter-log-events',
    '--log-group-name',
    group_name,
    '--limit',
    tostring(opts.limit or 200),
  }
  if opts.filter_pattern and opts.filter_pattern ~= '' then
    vim.list_extend(args, { '--filter-pattern', opts.filter_pattern })
  end
  if opts.start_ms then
    vim.list_extend(args, { '--start-time', tostring(opts.start_ms) })
  end
  if opts.end_ms then
    vim.list_extend(args, { '--end-time', tostring(opts.end_ms) })
  end
  cli.run(args, cb)
end

function M.ops.start_query(group_name, query_str, start_s, end_s, cb)
  cli.run({
    'logs',
    'start-query',
    '--log-group-name',
    group_name,
    '--start-time',
    tostring(start_s),
    '--end-time',
    tostring(end_s),
    '--query-string',
    query_str,
  }, cb)
end

function M.ops.get_query_results(query_id, cb)
  cli.run({ 'logs', 'get-query-results', '--query-id', query_id }, cb)
end

function M.ops.put_retention_policy(group_name, days, cb)
  cli.run({ 'logs', 'put-retention-policy', '--log-group-name', group_name, '--retention-in-days', tostring(days) }, cb)
end

function M.ops.delete_retention_policy(group_name, cb)
  cli.run({ 'logs', 'delete-retention-policy', '--log-group-name', group_name }, cb)
end

function M.ops.delete_log_group(group_name, cb)
  cli.run({ 'logs', 'delete-log-group', '--log-group-name', group_name }, cb)
end

function M.ops.delete_log_stream(group_name, stream_name, cb)
  cli.run({ 'logs', 'delete-log-stream', '--log-group-name', group_name, '--log-stream-name', stream_name }, cb)
end

function M.ops.describe_alarms(cb)
  cli.run({ 'cloudwatch', 'describe-alarms' }, cb)
end

function M.ops.describe_alarm_history(alarm_name, cb)
  cli.run({ 'cloudwatch', 'describe-alarm-history', '--alarm-name', alarm_name, '--max-records', '25' }, cb)
end

function M.ops.delete_alarms(alarm_name, cb)
  cli.run({ 'cloudwatch', 'delete-alarms', '--alarm-names', alarm_name }, cb)
end

function M.fetch_children(node, cb)
  if node.kind == 'log_group' then
    M.ops.describe_log_streams(node.group_name, function(err, data)
      if err then
        cb(err)
        return
      end
      local out = {}
      for _, ls in ipairs((data and data.logStreams) or {}) do
        table.insert(out, M.make_log_stream_node(node.group_name, ls))
      end
      cb(nil, out)
    end)
    return
  end

  if node.kind == 'alarms_folder' then
    M.ops.describe_alarms(function(err, data)
      if err then
        cb(err)
        return
      end
      local out = {}
      for _, a in ipairs((data and data.MetricAlarms) or {}) do
        table.insert(out, M.make_alarm_node(a))
      end
      table.sort(out, function(a, b)
        return (a.state_rank or '') < (b.state_rank or '')
      end)
      cb(nil, out)
    end)
    return
  end

  if node.kind ~= 'service' then
    cb(nil, {})
    return
  end

  M.ops.describe_log_groups(nil, function(err, data)
    if err then
      cb(err)
      return
    end
    local items = {}
    for _, lg in ipairs((data and data.logGroups) or {}) do
      table.insert(items, M.make_log_group_node(lg))
    end
    table.insert(items, {
      id = 'cw::alarms_folder',
      service = 'cloudwatch',
      kind = 'alarms_folder',
      name = 'Alarms',
      label = 'Alarms',
      icon = icons.glyphs.alarm,
      icon_hl = 'AwsExplorerFolder',
      hl = 'AwsExplorerFolder',
      expandable = true,
    })
    cb(nil, items)
  end)
end

-------------------------------------------------------------------------------
-- Bottom Preview Pane
-------------------------------------------------------------------------------

local function paint_preview(ctx, title, lines, ft)
  if not (ctx and ctx.preview) then
    return
  end
  if not ft or ft == '' then
    card.paint(ctx, title, lines)
    return
  end
  pcall(function()
    ctx.preview:reset()
    ctx.preview:set_title(title)
    ctx.preview:set_lines(lines)
    ctx.preview:highlight({ ft = ft })
  end)
end

function M.preview_in_pane(node, ctx)
  stop_active()
  if not node then
    paint_preview(ctx, 'Preview', { '' })
    return
  end

  if node.kind == 'alarms_folder' then
    paint_preview(ctx, 'CloudWatch Alarms', {
      'Expand with `l` to view Metric Alarms (sorted ALARM first).',
      'Press `M` on any alarm to open its Live Braille Metric Chart.',
    })
    return
  end

  if node.kind == 'log_group' then
    paint_preview(ctx, 'Log Group: ' .. node.group_name, {
      'Log Group:  ' .. node.group_name,
      'Retention:  ' .. tostring(node.retention_label or 'Never'),
      'Stored:     ' .. tostring(node.stored_label or '0 B'),
      'Created:    ' .. tostring(node.created or '—'),
      'ARN:        ' .. tostring(node.arn or '—'),
      '',
      'Keys: [l] Expand streams  [f] View / Filter all events (1h)  [t] Live Tail  [Q] Logs Insights  [T] Retention',
    })
    return
  end

  if node.kind == 'log_stream' then
    paint_preview(ctx, 'Log Stream: ' .. node.stream_name, {
      'Log Group:   ' .. node.group_name,
      'Stream:      ' .. node.stream_name,
      'First Event: ' .. tostring(node.first_event or '—'),
      'Last Event:  ' .. tostring(node.last_event or '—'),
      'Stored:      ' .. tostring(node.stored_label or '—'),
      '',
      'Press `l` to open auto-structured Log Table Viewer (`v`: Table/Raw/JSON, `L`: level filter, `<CR>`: row details).',
    })
    return
  end

  if node.kind == 'alarm' then
    local dims = {}
    for _, d in ipairs(node.dimensions or {}) do
      table.insert(dims, ('%s=%s'):format(tostring(d.Name), tostring(d.Value)))
    end
    paint_preview(ctx, 'Alarm: ' .. node.alarm_name .. ' · ' .. node.state_label, {
      'Alarm:      ' .. node.alarm_name,
      'State:      ' .. node.state_label,
      'Metric:     ' .. tostring(node.namespace or '—') .. ' / ' .. tostring(node.metric_name or '—'),
      'Condition:  ' .. tostring(node.statistic or 'Average') .. ' ' .. tostring(node.comparison or '') .. ' ' .. tostring(node.threshold or ''),
      'Dimensions: ' .. (#dims > 0 and table.concat(dims, ', ') or '—'),
      'Updated:    ' .. tostring(node.updated or '—'),
      '',
      'Reason:',
      '  ' .. tostring(node.state_reason or '—'),
      '',
      'Keys: [l] State History  [M] Live Braille Metric Chart  [K] Raw JSON',
    })
    return
  end

  paint_preview(ctx, 'Preview', { '' })
end

-------------------------------------------------------------------------------
-- Structured Log Viewer, Live Tail, Filter, Insights & Alarm Metrics
-------------------------------------------------------------------------------

local function restore_picker_preview(picker)
  if picker and picker.preview and picker.preview.show then
    pcall(function()
      picker.preview:show(picker, { force = true })
      if picker.update_titles then
        picker:update_titles()
      end
    end)
  end
end

local function normalize_events(events)
  local out = {}
  for _, ev in ipairs(events or {}) do
    table.insert(out, {
      timestamp = ev.timestamp,
      message = ev.message or '',
      stream = ev.logStreamName,
    })
  end
  return out
end

--- Open a CloudWatch Log Group in the in-panel auto-structured log viewer (exported for Lambda & RDS).
---@param group_name string
---@param picker table
---@param opts? { filter_pattern?: string, window_idx?: integer }
function M.open_log_group(group_name, picker, opts)
  opts = opts or {}
  stop_active()
  local cur_win_idx = opts.window_idx or 2 -- 1h default
  local cur_wcfg = log_viewer.WINDOWS[cur_win_idx] or log_viewer.WINDOWS[2]
  local pattern = opts.filter_pattern

  local ctrl
  local function load_window(wcfg)
    cur_wcfg = wcfg or cur_wcfg
    local now_ms = os.time() * 1000
    local start_ms = now_ms - (cur_wcfg.seconds * 1000)
    M.ops.filter_log_events(group_name, {
      filter_pattern = pattern,
      start_ms = start_ms,
      end_ms = now_ms,
      limit = 200,
    }, function(err, data)
      if not ctrl then
        return
      end
      if err then
        ctrl.set_error(err.message)
        return
      end
      ctrl.set_items(normalize_events(data and data.events))
    end)
  end

  local title = pattern and pattern ~= ''
      and ('Logs · %s (/%s/)'):format(group_name, pattern)
    or ('Logs · ' .. group_name)

  ctrl = log_viewer.mount_in_preview(picker, {
    title = title,
    loading = true,
    window_idx = cur_win_idx,
    on_window = function(wcfg)
      load_window(wcfg)
    end,
    on_refresh = function()
      load_window(cur_wcfg)
    end,
    on_exit = function()
      active_ctrl = nil
      restore_picker_preview(picker)
    end,
  })
  if ctrl then
    active_ctrl = { stop = ctrl.stop }
    load_window(cur_wcfg)
  end
end

--- Stream Live Tail (`aws logs tail --follow`) into the bottom preview pane (exported for Lambda & RDS).
---@param group_name string
---@param picker table
function M.tail_log_group(group_name, picker)
  stop_active()
  local stream_handle = nil
  local ctrl = log_viewer.mount_in_preview(picker, {
    title = 'Live Tail · ' .. group_name,
    loading = true,
    streaming = true,
    on_stop = function()
      if stream_handle and stream_handle.stop then
        pcall(stream_handle.stop)
      end
      stream_handle = nil
    end,
    on_exit = function()
      active_ctrl = nil
      restore_picker_preview(picker)
    end,
  })
  if not ctrl then
    return
  end
  stream_handle = cli.stream({ 'logs', 'tail', group_name, '--follow', '--since', '10m' }, {
    on_lines = function(lines)
      ctrl.append_lines(lines)
    end,
    on_error = function(err_msg)
      ctrl.set_error(err_msg)
    end,
  })
  active_ctrl = {
    stop = function()
      if stream_handle and stream_handle.stop then
        pcall(stream_handle.stop)
      end
      ctrl.stop()
    end,
  }
end

local function open_log_stream(node, picker)
  stop_active()
  local cur_win_idx = 2
  local cur_wcfg = nil
  local ctrl

  local function load_window(wcfg)
    cur_wcfg = wcfg
    local now_ms = os.time() * 1000
    local start_ms = wcfg and (now_ms - wcfg.seconds * 1000) or nil
    M.ops.get_log_events(node.group_name, node.stream_name, {
      start_ms = start_ms,
      end_ms = now_ms,
      limit = 200,
    }, function(err, data)
      if not ctrl then
        return
      end
      if err then
        ctrl.set_error(err.message)
        return
      end
      ctrl.set_items(normalize_events(data and data.events))
    end)
  end

  ctrl = log_viewer.mount_in_preview(picker, {
    title = 'Stream · ' .. node.stream_name,
    loading = true,
    window_idx = cur_win_idx,
    on_window = function(wcfg)
      load_window(wcfg)
    end,
    on_refresh = function()
      load_window(cur_wcfg)
    end,
    on_exit = function()
      active_ctrl = nil
      restore_picker_preview(picker)
    end,
  })
  if ctrl then
    active_ctrl = { node_id = node.id, stop = ctrl.stop }
    load_window(nil)
  end
end

function M.open(node, drawer, picker)
  if not node then
    return
  end
  if node.kind == 'log_stream' then
    open_log_stream(node, picker)
    return
  end
  if node.kind == 'alarm' then
    M.ops.describe_alarm_history(node.alarm_name, function(err, data)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      local lines = { 'Alarm History: ' .. node.alarm_name, string.rep('─', 72) }
      local items = (data and data.AlarmHistoryItems) or {}
      if #items == 0 then
        table.insert(lines, '(no history items)')
      else
        for _, it in ipairs(items) do
          table.insert(
            lines,
            ('%s  %-14s  %s'):format(
              M.format_timestamp(it.Timestamp),
              tostring(it.HistoryItemType or ''),
              tostring(it.HistorySummary or '')
            )
          )
        end
      end
      if drawer and drawer.show_in_preview then
        drawer.show_in_preview(picker, 'Alarm History: ' .. node.alarm_name .. ' (h:back)', lines, { wrap = true, focus = true })
      else
        popup.show('Alarm History: ' .. node.alarm_name, lines)
      end
    end)
  end
end

function M.on_collapse(node, _, picker)
  if active_ctrl and (not node or active_ctrl.node_id == node.id or active_ctrl.node_id == nil) then
    stop_active()
    restore_picker_preview(picker)
    return true
  end
  return false
end

function M.tail(node, _, picker)
  local gname = node and node.group_name
  if not gname then
    notify('Select a Log Group or Log Stream to start Live Tail.', vim.log.levels.WARN)
    return
  end
  M.tail_log_group(gname, picker)
end

function M.filter_logs(node, _, picker)
  local gname = node and node.group_name
  if not gname then
    notify('Select a Log Group or Log Stream to filter logs.', vim.log.levels.WARN)
    return
  end
  vim.ui.input({ prompt = ('Filter pattern on %s (blank = recent 1h): '):format(gname) }, function(pat)
    if pat == nil then
      return
    end
    M.open_log_group(gname, picker, { filter_pattern = vim.trim(pat) })
  end)
end

function M.insights_query(node, _, picker)
  local gname = node and node.group_name
  if not gname then
    notify('Select a Log Group or Log Stream to run Logs Insights.', vim.log.levels.WARN)
    return
  end
  buffer_editor.open({
    name = 'aws://cw-insights/' .. gname:gsub('^/', ''),
    filetype = 'sql',
    title = 'AWS Explorer (Logs Insights)',
    hint = ('Logs Insights on %s  (:w to run query · q to close)'):format(gname),
    lines = {
      'fields @timestamp, @message',
      '| sort @timestamp desc',
      '| limit 50',
    },
    on_save = function(content, done)
      local qstr = vim.trim(content)
      if qstr == '' then
        done(false, 'Query cannot be empty')
        return
      end
      local now_s = os.time()
      M.ops.start_query(gname, qstr, now_s - 3600, now_s, function(err, data)
        if err then
          done(false, err.message)
          return
        end
        local qid = data and data.queryId
        if not qid then
          done(false, 'No queryId returned')
          return
        end
        done(true)
        notify('Running Logs Insights query...')
        local attempts = 0
        local function poll()
          attempts = attempts + 1
          M.ops.get_query_results(qid, function(gerr, res)
            if gerr then
              notify(gerr.message, vim.log.levels.ERROR)
              return
            end
            local st = res and res.status or ''
            if (st == 'Scheduled' or st == 'Running') and attempts < 30 then
              vim.defer_fn(poll, 1000)
              return
            end
            local rows = {}
            for _, row in ipairs((res and res.results) or {}) do
              local obj = {}
              for _, cell in ipairs(row) do
                if cell.field and cell.field ~= '@ptr' then
                  obj[cell.field] = cell.value
                end
              end
              local ok_e, enc = pcall(vim.json.encode, obj)
              if ok_e then
                table.insert(rows, enc)
              end
            end
            stop_active()
            local ctrl = log_viewer.mount_in_preview(picker, {
              title = 'Insights · ' .. gname,
              items = rows,
              on_exit = function()
                active_ctrl = nil
                restore_picker_preview(picker)
              end,
            })
            if ctrl then
              active_ctrl = { stop = ctrl.stop }
            end
          end)
        end
        vim.defer_fn(poll, 800)
      end)
    end,
  })
end

function M.metrics(node, _, picker)
  if not node or node.kind ~= 'alarm' then
    notify('Select a CloudWatch Alarm to view its live metric chart.', vim.log.levels.WARN)
    return
  end
  if not (node.namespace and node.metric_name and node.metric_name ~= '—') then
    notify('Alarm has no standard metric definition.', vim.log.levels.WARN)
    return
  end
  stop_active()
  local ctrl = metrics_ui.mount_in_preview(picker, {
    title = 'Alarm · ' .. node.alarm_name,
    auto_refresh = true,
    series = {
      {
        id = 'alarm_metric',
        short = node.metric_name:sub(1, 10),
        label = node.namespace .. ' / ' .. node.metric_name,
        namespace = node.namespace,
        metric = node.metric_name,
        dimensions = node.dimensions or {},
        stat = node.statistic or 'Average',
        warn_above = tonumber(node.threshold),
      },
    },
    on_exit = function()
      active_ctrl = nil
      restore_picker_preview(picker)
    end,
  })
  if ctrl then
    active_ctrl = { node_id = node.id, stop = ctrl.stop }
  end
end

-------------------------------------------------------------------------------
-- Management: Retention, Delete, Inspect & Yank
-------------------------------------------------------------------------------

function M.set_retention(node, drawer)
  if not node or node.kind ~= 'log_group' or not ensure_writable() then
    return
  end
  local choices = {
    { label = '7 days', days = 7 },
    { label = '14 days', days = 14 },
    { label = '30 days', days = 30 },
    { label = '90 days', days = 90 },
    { label = '365 days', days = 365 },
    { label = 'Never expire', days = 0 },
  }
  vim.ui.select(choices, {
    prompt = 'Retention for ' .. node.group_name,
    format_item = function(c)
      return c.label
    end,
  }, function(sel)
    if not sel then
      return
    end
    local cb = function(err)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      notify(('Updated retention for %s -> %s'):format(node.group_name, sel.label))
      if drawer then
        drawer.refresh_node_id('cw::root')
      end
    end
    if sel.days == 0 then
      M.ops.delete_retention_policy(node.group_name, cb)
    else
      M.ops.put_retention_policy(node.group_name, sel.days, cb)
    end
  end)
end

function M.delete(node, drawer)
  if not node or not ensure_writable() then
    return
  end
  if node.kind == 'log_group' then
    vim.ui.select({ 'Cancel', 'Delete Log Group: ' .. node.group_name }, { prompt = 'Confirm delete?' }, function(ch)
      if not ch or ch == 'Cancel' then
        return
      end
      M.ops.delete_log_group(node.group_name, function(err)
        if err then
          notify(err.message, vim.log.levels.ERROR)
          return
        end
        notify('Deleted log group: ' .. node.group_name)
        if drawer then
          drawer.refresh_node_id('cw::root')
        end
      end)
    end)
  elseif node.kind == 'log_stream' then
    vim.ui.select({ 'Cancel', 'Delete Stream: ' .. node.stream_name }, { prompt = 'Confirm delete?' }, function(ch)
      if not ch or ch == 'Cancel' then
        return
      end
      M.ops.delete_log_stream(node.group_name, node.stream_name, function(err)
        if err then
          notify(err.message, vim.log.levels.ERROR)
          return
        end
        notify('Deleted log stream: ' .. node.stream_name)
        if drawer then
          drawer.refresh_node_id('cw::lg::' .. node.group_name)
        end
      end)
    end)
  elseif node.kind == 'alarm' then
    vim.ui.select({ 'Cancel', 'Delete Alarm: ' .. node.alarm_name }, { prompt = 'Confirm delete?' }, function(ch)
      if not ch or ch == 'Cancel' then
        return
      end
      M.ops.delete_alarms(node.alarm_name, function(err)
        if err then
          notify(err.message, vim.log.levels.ERROR)
          return
        end
        notify('Deleted alarm: ' .. node.alarm_name)
        if drawer then
          drawer.refresh_node_id('cw::alarms_folder')
        end
      end)
    end)
  end
end

function M.inspect(node)
  if not node or not node.raw then
    return
  end
  popup.show('CloudWatch (Raw JSON): ' .. (node.name or node.id), json_ui.pretty(node.raw), { ft = 'json' })
end

function M.yank_uri(node)
  if not node then
    return
  end
  if node.kind == 'log_group' then
    yank(node.group_name, 'Log Group')
  elseif node.kind == 'log_stream' then
    yank(node.stream_name, 'Log Stream')
  elseif node.kind == 'alarm' then
    yank(node.alarm_name, 'Alarm Name')
  end
end

function M.yank_arn(node)
  if node and node.arn then
    yank(node.arn, 'ARN')
  end
end

return M
