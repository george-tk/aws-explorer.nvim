local icons = require('aws-explorer.ui.icons')
local popup = require('aws-explorer.ui.popup')
local json_ui = require('aws-explorer.ui.json')

local M = {}

local NS = vim.api.nvim_create_namespace('aws_explorer_log_viewer')

M.VIEWS = { 'table', 'raw', 'json' }
M.LEVEL_FILTERS = {
  { id = 'ALL', label = 'ALL', min_rank = 0 },
  { id = 'ERROR', label = 'ERROR', min_rank = 4 },
  { id = 'WARN', label = 'WARN+', min_rank = 3 },
  { id = 'INFO', label = 'INFO+', min_rank = 2 },
}

M.WINDOWS = {
  { key = '1', label = '15m', seconds = 900 },
  { key = '2', label = '1h', seconds = 3600 },
  { key = '3', label = '6h', seconds = 21600 },
  { key = '4', label = '24h', seconds = 86400 },
  { key = '5', label = '7d', seconds = 604800 },
}

local LEVEL_RANK = {
  FATAL = 5,
  CRITICAL = 5,
  ERROR = 4,
  ERR = 4,
  WARN = 3,
  WARNING = 3,
  INFO = 2,
  DEBUG = 1,
  TRACE = 1,
}

local function setup_highlights()
  local links = {
    AwsLogTitle = 'Title',
    AwsLogHeader = 'Comment',
    AwsLogDivider = 'Comment',
    AwsLogTs = 'Comment',
    AwsLogError = 'DiagnosticError',
    AwsLogWarn = 'DiagnosticWarn',
    AwsLogInfo = 'DiagnosticInfo',
    AwsLogDebug = 'Comment',
  }
  for name, target in pairs(links) do
    vim.api.nvim_set_hl(0, name, { link = target, default = true })
  end
end

local function level_hl(lvl)
  local u = tostring(lvl or ''):upper()
  local r = LEVEL_RANK[u] or 0
  if r >= 4 then
    return 'AwsLogError'
  elseif r == 3 then
    return 'AwsLogWarn'
  elseif r == 2 then
    return 'AwsLogInfo'
  elseif r == 1 then
    return 'AwsLogDebug'
  end
  return nil
end

local function normalize_level(raw)
  local u = tostring(raw or ''):upper()
  if u == 'ERR' then
    return 'ERROR'
  elseif u == 'WARNING' then
    return 'WARN'
  elseif u == 'CRITICAL' or u == 'FATAL' then
    return 'FATAL'
  elseif LEVEL_RANK[u] then
    return u
  end
  return ''
end

local function format_ts(val)
  if type(val) == 'number' then
    local secs = val > 1000000000000 and math.floor(val / 1000) or math.floor(val)
    return os.date('%Y-%m-%d %H:%M:%S', secs)
  end
  if type(val) ~= 'string' or val == '' then
    return ''
  end
  local d, t = val:match('^(%d%d%d%d%-%d%d%-%d%d)[T ](%d%d:%d%d:%d%d)')
  if d and t then
    return d .. ' ' .. t
  end
  return val:sub(1, 19)
end

local function cell_str(val)
  if val == nil then
    return ''
  end
  local ty = type(val)
  if ty == 'table' then
    local ok, enc = pcall(vim.json.encode, val)
    return ok and enc or vim.inspect(val)
  end
  return tostring(val):gsub('[\r\n]+', ' ')
end

local function truncate_display(str, max_w)
  str = tostring(str or '')
  if max_w <= 0 then
    return ''
  end
  if vim.fn.strdisplaywidth(str) <= max_w then
    return str
  end
  if max_w == 1 then
    return '…'
  end
  local out, w = {}, 0
  for i = 0, vim.fn.strchars(str) - 1 do
    local ch = vim.fn.strcharpart(str, i, 1)
    local cw = vim.fn.strdisplaywidth(ch)
    if w + cw > max_w - 1 then
      break
    end
    table.insert(out, ch)
    w = w + cw
  end
  table.insert(out, '…')
  return table.concat(out)
end

local function pad_display(str, width)
  local clipped = truncate_display(str, width)
  local pad = math.max(0, width - vim.fn.strdisplaywidth(clipped))
  return clipped .. string.rep(' ', pad)
end

-------------------------------------------------------------------------------
-- Pure-Lua Auto-Structuring Log Parser
-------------------------------------------------------------------------------

local function try_parse_json(msg)
  local trimmed = vim.trim(msg)
  local prefix_ts = nil
  if not vim.startswith(trimmed, '{') then
    -- Handle `aws logs tail` lines like `2026-12-06T21:10:01Z stream-name {"level":"ERROR",...}`
    local ts_part, json_part = trimmed:match('^(%d%d%d%d%-%d%d%-%d%d[T ]%d%d:%d%d:%d%d[^%s]*)%s+.-({.+})$')
    if json_part then
      prefix_ts = ts_part
      trimmed = json_part
    else
      return nil
    end
  end
  local ok, decoded = pcall(vim.json.decode, trimmed)
  if ok and type(decoded) == 'table' and not vim.islist(decoded) then
    return decoded, prefix_ts
  end
  return nil
end

local function try_parse_logfmt(msg)
  local fields = {}
  local count = 0
  local i, len = 1, #msg
  while i <= len do
    while i <= len and msg:sub(i, i):match('%s') do
      i = i + 1
    end
    if i > len then
      break
    end
    local ks, ke, key = msg:find('^([%w_%.%-]+)=', i)
    if not ks then
      -- Skip leading timestamp or non-kv prefix token
      local _, space_end = msg:find('^[^%s]+', i)
      i = (space_end or len) + 1
    else
      i = ke + 1
      local val
      if msg:sub(i, i) == '"' then
        i = i + 1
        local buf = {}
        while i <= len do
          local ch = msg:sub(i, i)
          if ch == '\\' and i < len then
            table.insert(buf, msg:sub(i + 1, i + 1))
            i = i + 2
          elseif ch == '"' then
            i = i + 1
            break
          else
            table.insert(buf, ch)
            i = i + 1
          end
        end
        val = table.concat(buf)
      else
        local vs, ve = msg:find('^[^%s]+', i)
        if vs then
          val = msg:sub(vs, ve)
          i = ve + 1
        else
          val = ''
        end
      end
      fields[key] = val
      count = count + 1
    end
  end
  if count >= 2 then
    return fields
  end
  return nil
end

local function parse_text_line(msg)
  local ts, rest = msg:match('^(%d%d%d%d%-%d%d%-%d%d[T ]%d%d:%d%d:%d%d[^%s]*)%s+(.*)$')
  rest = rest or msg

  -- Detect bracketed or bare level token near start
  local lvl, after = rest:match('^%[?(FATAL|CRITICAL|ERROR|ERR|WARN|WARNING|INFO|DEBUG|TRACE)%]?[:%s]+(.*)$')
  if not lvl then
    local u_tok, tail = rest:match('^%[?([A-Za-z]+)%]?[:%s]+(.*)$')
    if u_tok and LEVEL_RANK[u_tok:upper()] then
      lvl, after = u_tok:upper(), tail
    end
  end
  after = after or rest

  local source, body = after:match('^%[([^%]]+)%]%s+(.*)$')
  if not source then
    -- Lambda REPORT line
    local req_id = after:match('RequestId:%s*([%w%-]+)')
    if req_id then
      source = req_id:sub(1, 12)
    end
  end
  body = body or after

  -- Fallback level scan anywhere in message
  if not lvl then
    for tok in msg:gmatch('[A-Za-z]+') do
      local u = tok:upper()
      if LEVEL_RANK[u] and LEVEL_RANK[u] >= 3 then
        lvl = u
        break
      end
    end
  end

  return {
    timestamp = ts or '',
    level = normalize_level(lvl),
    source = source or '',
    message = body,
  }
end

local TS_KEYS = { 'timestamp', 'time', 'ts', '@timestamp', 'date', 'datetime' }
local LVL_KEYS = { 'level', 'severity', 'lvl', 'loglevel', 'log_level' }
local SRC_KEYS = { 'service', 'svc', 'logger', 'source', 'component', 'requestId', 'request_id', 'stream' }
local MSG_KEYS = { 'message', 'msg', 'error', 'err', 'event', 'detail' }

local function pick_first(tbl, keys)
  for _, k in ipairs(keys) do
    if tbl[k] ~= nil and tbl[k] ~= '' then
      return tbl[k], k
    end
  end
  return nil, nil
end

--- Parse raw log lines (or CloudWatch event tables) into normalized rows + inferred columns.
---@param raw_items (string|table)[]
---@return { format: string, columns: table[], rows: table[] }
function M.parse_lines(raw_items)
  local rows = {}
  local format_counts = { json = 0, logfmt = 0, text = 0 }
  local extra_key_freq = {}

  for _, item in ipairs(raw_items or {}) do
    local raw_msg, event_ts, event_stream
    if type(item) == 'table' then
      raw_msg = tostring(item.message or item.Message or '')
      event_ts = item.timestamp or item.Timestamp
      event_stream = item.stream or item.logStreamName
    else
      raw_msg = tostring(item or '')
    end
    raw_msg = raw_msg:gsub('\r$', '')
    if vim.trim(raw_msg) ~= '' then
      local jtbl, prefix_ts = try_parse_json(raw_msg)
      if jtbl then
        format_counts.json = format_counts.json + 1
        local ts_v, ts_k = pick_first(jtbl, TS_KEYS)
        local lvl_v, lvl_k = pick_first(jtbl, LVL_KEYS)
        local src_v, src_k = pick_first(jtbl, SRC_KEYS)
        local msg_v, msg_k = pick_first(jtbl, MSG_KEYS)
        local used = {}
        if ts_k then used[ts_k] = true end
        if lvl_k then used[lvl_k] = true end
        if src_k then used[src_k] = true end
        if msg_k then used[msg_k] = true end

        local fields = {}
        for k, v in pairs(jtbl) do
          if not used[k] then
            fields[k] = cell_str(v)
            extra_key_freq[k] = (extra_key_freq[k] or 0) + 1
          end
        end

        local lvl = normalize_level(lvl_v)
        table.insert(rows, {
          format = 'json',
          raw = raw_msg,
          raw_obj = jtbl,
          timestamp = format_ts(ts_v or prefix_ts or event_ts),
          level = lvl,
          level_rank = LEVEL_RANK[lvl] or 0,
          source = cell_str(src_v or event_stream or ''),
          message = cell_str(msg_v ~= nil and msg_v or raw_msg),
          fields = fields,
        })
      else
        local kv = try_parse_logfmt(raw_msg)
        if kv then
          format_counts.logfmt = format_counts.logfmt + 1
          local ts_v, ts_k = pick_first(kv, TS_KEYS)
          local lvl_v, lvl_k = pick_first(kv, LVL_KEYS)
          local src_v, src_k = pick_first(kv, SRC_KEYS)
          local msg_v, msg_k = pick_first(kv, MSG_KEYS)
          local used = {}
          if ts_k then used[ts_k] = true end
          if lvl_k then used[lvl_k] = true end
          if src_k then used[src_k] = true end
          if msg_k then used[msg_k] = true end

          local fields = {}
          for k, v in pairs(kv) do
            if not used[k] then
              fields[k] = cell_str(v)
              extra_key_freq[k] = (extra_key_freq[k] or 0) + 1
            end
          end

          local lvl = normalize_level(lvl_v)
          table.insert(rows, {
            format = 'logfmt',
            raw = raw_msg,
            raw_obj = kv,
            timestamp = format_ts(ts_v or event_ts),
            level = lvl,
            level_rank = LEVEL_RANK[lvl] or 0,
            source = cell_str(src_v or event_stream or ''),
            message = cell_str(msg_v ~= nil and msg_v or raw_msg),
            fields = fields,
          })
        else
          format_counts.text = format_counts.text + 1
          local parsed = parse_text_line(raw_msg)
          local lvl = parsed.level
          table.insert(rows, {
            format = 'text',
            raw = raw_msg,
            raw_obj = parsed,
            timestamp = format_ts(parsed.timestamp ~= '' and parsed.timestamp or event_ts),
            level = lvl,
            level_rank = LEVEL_RANK[lvl] or 0,
            source = parsed.source ~= '' and parsed.source or cell_str(event_stream or ''),
            message = parsed.message,
            fields = {},
          })
        end
      end
    end
  end

  local dominant = 'text'
  local best = 0
  for k, cnt in pairs(format_counts) do
    if cnt > best then
      best = cnt
      dominant = k
    end
  end

  -- Check which standard columns actually have values
  local has_ts, has_lvl, has_src = false, false, false
  for _, r in ipairs(rows) do
    if r.timestamp ~= '' then has_ts = true end
    if r.level ~= '' then has_lvl = true end
    if r.source ~= '' then has_src = true end
  end

  -- Pick up to 2 most frequent extra structured keys for structured logs
  local extra_keys = vim.tbl_keys(extra_key_freq)
  table.sort(extra_keys, function(a, b)
    if extra_key_freq[a] ~= extra_key_freq[b] then
      return extra_key_freq[a] > extra_key_freq[b]
    end
    return a < b
  end)

  local columns = {}
  if has_ts then
    table.insert(columns, { id = 'timestamp', label = 'Timestamp', width = 19 })
  end
  if has_lvl then
    table.insert(columns, { id = 'level', label = 'Level', width = 5 })
  end
  if has_src then
    table.insert(columns, { id = 'source', label = 'Source', width = 16 })
  end
  for i = 1, math.min(2, #extra_keys) do
    local k = extra_keys[i]
    table.insert(columns, { id = 'field:' .. k, field = k, label = k, width = 14 })
  end
  table.insert(columns, { id = 'message', label = 'Message', flex = true })

  return {
    format = dominant,
    columns = columns,
    rows = rows,
  }
end

--- Filter parsed rows by level and substring query.
---@param rows table[]
---@param level_filter_idx integer
---@param query? string
---@return table[]
function M.filter_rows(rows, level_filter_idx, query)
  local lf = M.LEVEL_FILTERS[level_filter_idx] or M.LEVEL_FILTERS[1]
  local q = query and query ~= '' and query:lower() or nil
  local out = {}
  for _, r in ipairs(rows or {}) do
    local ok_lvl = lf.min_rank == 0 or (r.level_rank or 0) >= lf.min_rank
    local ok_q = (not q) or (r.raw:lower():find(q, 1, true) ~= nil)
    if ok_lvl and ok_q then
      table.insert(out, r)
    end
  end
  return out
end

local function header_lines(view, total_w)
  local lf = M.LEVEL_FILTERS[view.level_idx] or M.LEVEL_FILTERS[1]
  local win_str = ''
  if view.window_idx and M.WINDOWS[view.window_idx] then
    win_str = ' · Win: ' .. M.WINDOWS[view.window_idx].label
  end
  local tail_str = ''
  if view.streaming then
    tail_str = view.paused and ' · PAUSED' or ' · LIVE'
  end
  local filt_str = (view.filter_query and view.filter_query ~= '') and (' · /' .. view.filter_query) or ''
  local busy = view.loading and (' ' .. icons.glyphs.loading .. ' loading...') or ''
  local sep_w = math.max(36, (total_w or 80) - 2)
  local keys = view.streaming
      and ' [v]View  [<CR>]Inspect  [L]Level  [/]Filter  [<Space>]Pause  [s]Save  [h/<C-k>]Back'
    or (view.has_windows
      and ' [1-5]Window  [v]View  [<CR>]Inspect  [L]Level  [/]Filter  [r]Refresh  [s]Save  [h/<C-k>]Back'
      or ' [v]View  [<CR>]Inspect  [L]Level  [/]Filter  [s]Save  [q]Close')
  return {
    (' %s %s%s%s'):format(icons.glyphs.log_group, view.title or 'Log Viewer', tail_str, busy),
    (' Format: %s · View: %s · Level: %s · Rows: %d/%d%s%s'):format(
      view.parsed.format or 'text',
      view.view_mode or 'table',
      lf.label,
      #view.filtered_rows,
      #view.parsed.rows,
      win_str,
      filt_str
    ),
    keys,
    ' ' .. string.rep('─', sep_w),
  }
end

--- Render parsed logs into lines, highlight spans, and line->row index map.
---@param view table
---@param total_width? integer
---@return string[] lines
---@return table[] spans
---@return table<integer, table> row_map
function M.render(view, total_width)
  local width = math.max(48, total_width or 96)
  local lines = header_lines(view, width)
  local spans = {
    { line = 0, start_col = 0, end_col = #lines[1], hl = 'AwsLogTitle' },
    { line = 1, start_col = 0, end_col = #lines[2], hl = 'AwsLogHeader' },
    { line = 2, start_col = 0, end_col = #lines[3], hl = 'AwsLogHeader' },
    { line = 3, start_col = 0, end_col = #lines[4], hl = 'AwsLogDivider' },
  }
  local row_map = {}

  if view.loading and #view.parsed.rows == 0 then
    table.insert(lines, ' ' .. icons.glyphs.loading .. ' Fetching log events...')
    return lines, spans, row_map
  end

  if view.error then
    local eline = ' ' .. icons.glyphs.error .. ' ' .. tostring(view.error)
    table.insert(lines, eline)
    table.insert(spans, { line = #lines - 1, start_col = 0, end_col = #eline, hl = 'AwsLogError' })
    return lines, spans, row_map
  end

  if #view.filtered_rows == 0 then
    table.insert(lines, ' (no matching log events)')
    return lines, spans, row_map
  end

  if view.view_mode == 'raw' then
    for _, r in ipairs(view.filtered_rows) do
      local prefix = r.timestamp ~= '' and (r.timestamp .. '  ') or ''
      local line = ' ' .. prefix .. r.raw
      local lidx = #lines
      table.insert(lines, line)
      row_map[lidx + 1] = r
      if prefix ~= '' then
        table.insert(spans, { line = lidx, start_col = 1, end_col = 1 + #prefix, hl = 'AwsLogTs' })
      end
      local lhl = level_hl(r.level)
      if lhl then
        table.insert(spans, { line = lidx, start_col = 1 + #prefix, end_col = #line, hl = lhl })
      end
    end
    return lines, spans, row_map
  end

  if view.view_mode == 'json' then
    for idx, r in ipairs(view.filtered_rows) do
      local pretty = json_ui.pretty(r.raw_obj or r.raw)
      for _, pl in ipairs(pretty) do
        local lidx = #lines
        table.insert(lines, ' ' .. pl)
        row_map[lidx + 1] = r
      end
      if idx < #view.filtered_rows then
        table.insert(lines, ' ' .. string.rep('·', math.min(60, width - 2)))
      end
    end
    return lines, spans, row_map
  end

  -- Default: auto-structured Table view
  local cols = view.parsed.columns
  local fixed_w = 1 -- leading space
  for i, c in ipairs(cols) do
    if i > 1 then
      fixed_w = fixed_w + 2
    end
    if not c.flex then
      fixed_w = fixed_w + (c.width or 12)
    end
  end
  local flex_w = math.max(24, width - fixed_w - 1)

  local hdr_parts = { ' ' }
  for i, c in ipairs(cols) do
    if i > 1 then
      table.insert(hdr_parts, '  ')
    end
    local cw = c.flex and flex_w or c.width
    table.insert(hdr_parts, pad_display(c.label, cw))
  end
  local hdr_line = table.concat(hdr_parts)
  local hidx = #lines
  table.insert(lines, hdr_line)
  table.insert(spans, { line = hidx, start_col = 0, end_col = #hdr_line, hl = 'AwsLogTitle' })
  table.insert(lines, ' ' .. string.rep('─', math.max(36, width - 2)))

  for _, r in ipairs(view.filtered_rows) do
    local parts = { ' ' }
    local col_spans = {}
    local byte_pos = 1
    for i, c in ipairs(cols) do
      if i > 1 then
        table.insert(parts, '  ')
        byte_pos = byte_pos + 2
      end
      local cw = c.flex and flex_w or c.width
      local raw_v
      if c.field then
        raw_v = r.fields and r.fields[c.field] or ''
      else
        raw_v = r[c.id] or ''
      end
      local cell = pad_display(raw_v, cw)
      table.insert(parts, cell)
      if c.id == 'timestamp' then
        table.insert(col_spans, { s = byte_pos, e = byte_pos + #cell, hl = 'AwsLogTs' })
      elseif c.id == 'level' then
        local lhl = level_hl(r.level)
        if lhl then
          table.insert(col_spans, { s = byte_pos, e = byte_pos + #cell, hl = lhl })
        end
      elseif c.id == 'message' and (r.level_rank or 0) >= 3 then
        local lhl = level_hl(r.level)
        if lhl then
          table.insert(col_spans, { s = byte_pos, e = byte_pos + #cell, hl = lhl })
        end
      end
      byte_pos = byte_pos + #cell
    end
    local line = table.concat(parts)
    local lidx = #lines
    table.insert(lines, line)
    row_map[lidx + 1] = r
    for _, sp in ipairs(col_spans) do
      table.insert(spans, { line = lidx, start_col = sp.s, end_col = sp.e, hl = sp.hl })
    end
  end

  return lines, spans, row_map
end

local function compute_usable_width(win)
  if not (win and vim.api.nvim_win_is_valid(win)) then
    return 96
  end
  local w = vim.api.nvim_win_get_width(win)
  local info = vim.fn.getwininfo(win)[1]
  local textoff = (info and info.textoff) or 0
  return math.max(48, w - textoff - 1)
end

local function create_controller(buf, win, opts)
  setup_highlights()

  if win and vim.api.nvim_win_is_valid(win) then
    pcall(function()
      vim.wo[win].wrap = false
      vim.wo[win].number = false
      vim.wo[win].relativenumber = false
      vim.wo[win].signcolumn = 'no'
    end)
  end

  local raw_items = vim.deepcopy(opts.items or {})
  local parsed = M.parse_lines(raw_items)
  local view = {
    title = opts.title or 'Log Viewer',
    view_idx = 1,
    view_mode = opts.view_mode or 'table',
    level_idx = 1,
    filter_query = '',
    window_idx = opts.window_idx,
    has_windows = type(opts.on_window) == 'function',
    streaming = opts.streaming == true,
    paused = false,
    loading = opts.loading == true,
    error = nil,
    parsed = parsed,
    filtered_rows = M.filter_rows(parsed.rows, 1, ''),
  }

  local stopped = false
  local bound_keys = {}
  local aucmd_ids = {}
  local row_map = {}

  local function rebuild_and_paint(scroll_bottom)
    if stopped or not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    view.filtered_rows = M.filter_rows(view.parsed.rows, view.level_idx, view.filter_query)
    local w = compute_usable_width(win)
    local lines, spans, rmap = M.render(view, w)
    row_map = rmap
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
      if scroll_bottom and win and vim.api.nvim_win_is_valid(win) then
        local lc = vim.api.nvim_buf_line_count(buf)
        pcall(vim.api.nvim_win_set_cursor, win, { lc, 0 })
      end
    end)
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
    for _, aid in ipairs(aucmd_ids) do
      pcall(vim.api.nvim_del_autocmd, aid)
    end
    aucmd_ids = {}
    if opts.on_stop then
      pcall(opts.on_stop)
    end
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

  bind('v', function()
    view.view_idx = (view.view_idx % #M.VIEWS) + 1
    view.view_mode = M.VIEWS[view.view_idx]
    rebuild_and_paint(false)
  end)

  bind('L', function()
    view.level_idx = (view.level_idx % #M.LEVEL_FILTERS) + 1
    rebuild_and_paint(false)
  end)

  bind('/', function()
    vim.ui.input({ prompt = 'Filter logs (blank to clear): ', default = view.filter_query }, function(val)
      if val == nil then
        return
      end
      view.filter_query = vim.trim(val)
      rebuild_and_paint(false)
    end)
  end)

  local function inspect_row()
    if not (win and vim.api.nvim_win_is_valid(win)) then
      return
    end
    local cur_line = vim.api.nvim_win_get_cursor(win)[1]
    local row = row_map[cur_line]
    if not row then
      return
    end
    local detail = row.raw_obj and json_ui.pretty(row.raw_obj) or { row.raw }
    popup.show('Log Event Details', detail, { ft = row.raw_obj and 'json' or 'log' })
  end
  bind('<CR>', inspect_row)
  bind('K', inspect_row)

  bind('s', function()
    vim.ui.input({ prompt = 'Save logs to file: ', default = vim.fn.getcwd() .. '/cloudwatch.log' }, function(path)
      if not path or vim.trim(path) == '' then
        return
      end
      local out = {}
      for _, r in ipairs(view.filtered_rows) do
        table.insert(out, r.timestamp ~= '' and (r.timestamp .. ' ' .. r.raw) or r.raw)
      end
      vim.fn.writefile(out, vim.fn.expand(vim.trim(path)))
      vim.notify('Saved ' .. #out .. ' log lines to ' .. path, vim.log.levels.INFO, { title = 'AWS Explorer' })
    end)
  end)

  if view.streaming then
    bind('<Space>', function()
      view.paused = not view.paused
      rebuild_and_paint(not view.paused)
    end)
  end

  if type(opts.on_window) == 'function' then
    for idx, wcfg in ipairs(M.WINDOWS) do
      bind(wcfg.key, function()
        view.window_idx = idx
        view.loading = true
        view.error = nil
        rebuild_and_paint(false)
        opts.on_window(wcfg)
      end)
    end
  end

  if type(opts.on_refresh) == 'function' then
    bind('r', function()
      view.loading = true
      view.error = nil
      rebuild_and_paint(false)
      opts.on_refresh()
    end)
  end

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
        rebuild_and_paint(false)
      end
    end,
  }))

  table.insert(aucmd_ids, vim.api.nvim_create_autocmd('BufWipeout', {
    buffer = buf,
    once = true,
    callback = stop,
  }))

  rebuild_and_paint(false)

  return {
    stop = stop,
    set_items = function(items, err_msg)
      if stopped then
        return
      end
      view.loading = false
      view.error = err_msg
      raw_items = items or {}
      view.parsed = M.parse_lines(raw_items)
      rebuild_and_paint(false)
    end,
    append_lines = function(new_lines)
      if stopped then
        return
      end
      view.loading = false
      for _, l in ipairs(new_lines or {}) do
        if vim.trim(tostring(l)) ~= '' then
          table.insert(raw_items, l)
        end
      end
      -- Cap ring buffer to 2000 lines during live tail
      if #raw_items > 2000 then
        local trimmed = {}
        for i = #raw_items - 1999, #raw_items do
          table.insert(trimmed, raw_items[i])
        end
        raw_items = trimmed
      end
      if not view.paused then
        view.parsed = M.parse_lines(raw_items)
        rebuild_and_paint(true)
      end
    end,
    set_error = function(err_msg)
      if stopped then
        return
      end
      view.loading = false
      view.error = err_msg
      rebuild_and_paint(false)
    end,
  }
end

--- Mount the structured log viewer directly inside the right sidebar's bottom preview pane.
---@param picker table
---@param opts table
---@return table|nil controller
function M.mount_in_preview(picker, opts)
  if not (picker and picker.preview and picker.preview.win) then
    return nil
  end
  if picker.layout and picker.layout:is_hidden('preview') then
    pcall(function()
      picker:toggle('preview')
    end)
  end
  local pwin = picker.preview.win.win
  local pbuf = picker.preview.win.buf
  if not (pwin and vim.api.nvim_win_is_valid(pwin) and pbuf and vim.api.nvim_buf_is_valid(pbuf)) then
    return nil
  end
  pcall(function()
    picker.preview:set_title(opts.title or 'Logs')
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

--- Open any local Neovim buffer (e.g. a downloaded raw CloudWatch log file) in the structured log table viewer.
---@param src_buf? integer
function M.open_buffer(src_buf)
  src_buf = src_buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(src_buf) then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(src_buf, 0, -1, false)
  local name = vim.api.nvim_buf_get_name(src_buf)
  local title = name ~= '' and ('Log Table · ' .. vim.fn.fnamemodify(name, ':t')) or 'Log Table · Buffer'

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = 'aws-logview'

  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, buf)
  create_controller(buf, win, {
    title = title,
    items = lines,
    in_preview = false,
  })
end

return M
