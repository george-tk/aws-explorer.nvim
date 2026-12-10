local icons = require('aws-explorer.ui.icons')
local popup = require('aws-explorer.ui.popup')
local json_ui = require('aws-explorer.ui.json')

local M = {}

local NS = vim.api.nvim_create_namespace('aws_explorer_log_viewer')

M.VIEWS = { 'fields', 'table', 'raw', 'json' }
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

local CANDIDATE_DELIMS = {
  { delim = '|', name = 'pipe' },
  { delim = '\t', name = 'tsv' },
  { delim = ';', name = 'semicolon' },
  { delim = ',', name = 'csv' },
  { delim = ' - ', name = 'dash' },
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

local function is_timestamp_str(s)
  return type(s) == 'string' and s:match('^%d%d%d%d%-%d%d%-%d%d[T ]%d%d:%d%d:%d%d') ~= nil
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
-- Quote-Aware Multi-Delimiter Splitting & Body Unwrapping
-------------------------------------------------------------------------------

--- Split a single line by `delim` while respecting double-quoted fields.
---@param line string
---@param delim string
---@return string[]
function M.split_delimited(line, delim)
  if type(line) ~= 'string' or type(delim) ~= 'string' or delim == '' then
    return { tostring(line or '') }
  end
  local parts = {}
  local cur = {}
  local in_quotes = false
  local i, len, dlen = 1, #line, #delim

  while i <= len do
    local ch = line:sub(i, i)
    if in_quotes then
      if ch == '"' then
        if i < len and line:sub(i + 1, i + 1) == '"' then
          table.insert(cur, '"')
          i = i + 2
        else
          in_quotes = false
          i = i + 1
        end
      else
        table.insert(cur, ch)
        i = i + 1
      end
    else
      if ch == '"' and #cur == 0 then
        in_quotes = true
        i = i + 1
      elseif line:sub(i, i + dlen - 1) == delim then
        table.insert(parts, vim.trim(table.concat(cur)))
        cur = {}
        i = i + dlen
      else
        table.insert(cur, ch)
        i = i + 1
      end
    end
  end
  table.insert(parts, vim.trim(table.concat(cur)))
  return parts
end

local function try_decode_json_obj(str)
  if type(str) ~= 'string' then
    return nil
  end
  local trimmed = vim.trim(str)
  if not vim.startswith(trimmed, '{') or not vim.endswith(trimmed, '}') then
    return nil
  end
  local ok, decoded = pcall(vim.json.decode, trimmed)
  if ok and type(decoded) == 'table' and not vim.islist(decoded) then
    return decoded
  end
  return nil
end

--- Flatten nested JSON objects up to max_depth (default 2) into dot-separated keys.
local function flatten_obj(tbl, prefix, depth, out)
  depth = depth or 1
  out = out or {}
  for k, v in pairs(tbl or {}) do
    local full_k = prefix and (prefix .. '.' .. k) or tostring(k)
    if type(v) == 'table' and not vim.islist(v) and depth < 2 and next(v) ~= nil then
      flatten_obj(v, full_k, depth + 1, out)
    else
      out[full_k] = cell_str(v)
    end
  end
  return out
end

local function try_parse_json(msg)
  local trimmed = vim.trim(msg)
  local prefix_ts = nil
  local prefix_text = nil
  if not vim.startswith(trimmed, '{') then
    -- Handle `aws logs tail` or text prefix + trailing `{...}` JSON body
    local ts_part, mid, json_part = trimmed:match('^(%d%d%d%d%-%d%d%-%d%d[T ]%d%d:%d%d:%d%d[^%s]*)%s+(.-)({.+})$')
    if json_part then
      local dec = try_decode_json_obj(json_part)
      if dec then
        return dec, ts_part, vim.trim(mid or '')
      end
    end
    local lead, json_only = trimmed:match('^(.-)({.+})$')
    if json_only then
      local dec = try_decode_json_obj(json_only)
      if dec then
        return dec, nil, vim.trim(lead or '')
      end
    end
    return nil
  end
  local dec = try_decode_json_obj(trimmed)
  if dec then
    return dec, prefix_ts, prefix_text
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
    local req_id = after:match('RequestId:%s*([%w%-]+)')
    if req_id then
      source = req_id:sub(1, 12)
    end
  end
  body = body or after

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

--- Detect whether a batch of raw text lines shares a consistent delimiter (`|`, `\t`, `;`, `,`, ` - `).
---@param text_lines string[]
---@param override? string
---@return { delim: string, name: string, col_count: integer }|nil
local function detect_delimiter(text_lines, override)
  if override and override ~= '' then
    if override == 'off' then
      return nil
    end
    local counts = {}
    local max_n = 0
    for i = 1, math.min(30, #text_lines) do
      local n = #M.split_delimited(text_lines[i], override)
      if n >= 2 then
        counts[n] = (counts[n] or 0) + 1
        max_n = math.max(max_n, n)
      end
    end
    return max_n >= 2 and { delim = override, name = 'delim(' .. override .. ')', col_count = max_n } or nil
  end

  local sample_n = math.min(25, #text_lines)
  if sample_n == 0 then
    return nil
  end

  for _, cand in ipairs(CANDIDATE_DELIMS) do
    local freq = {}
    local best_n, best_cnt = 0, 0
    for i = 1, sample_n do
      local line = text_lines[i]
      -- Skip JSON-looking lines when testing comma/semicolon
      if not vim.startswith(vim.trim(line), '{') then
        local parts = M.split_delimited(line, cand.delim)
        local n = #parts
        if n >= 3 then
          freq[n] = (freq[n] or 0) + 1
          if freq[n] > best_cnt then
            best_cnt = freq[n]
            best_n = n
          end
        end
      end
    end
    if best_n >= 3 and (best_cnt / sample_n) >= 0.6 then
      return { delim = cand.delim, name = cand.name, col_count = best_n }
    end
  end
  return nil
end

local TS_KEYS = { 'timestamp', 'time', 'ts', '@timestamp', 'date', 'datetime' }
local LVL_KEYS = { 'level', 'severity', 'lvl', 'loglevel', 'log_level' }
local SRC_KEYS = { 'service', 'svc', 'logger', 'source', 'component', 'requestId', 'request_id', 'stream' }
local MSG_KEYS = { 'message', 'msg', 'error', 'err', 'event', 'detail' }
local BODY_WRAP_KEYS = { 'body', 'payload', 'data', 'message', 'msg', 'detail' }

local function pick_first(tbl, keys)
  for _, k in ipairs(keys) do
    if tbl[k] ~= nil and tbl[k] ~= '' then
      return tbl[k], k
    end
  end
  return nil, nil
end

--- Parse raw log lines (or CloudWatch event tables) into normalized rows + compact & combined-fields columns.
---@param raw_items (string|table)[]
---@param opts? { delimiter?: string }
---@return { format: string, columns: table[], field_columns: table[], rows: table[] }
function M.parse_lines(raw_items, opts)
  opts = opts or {}
  local raw_entries = {}
  local raw_texts = {}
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
      table.insert(raw_entries, { raw = raw_msg, ts = event_ts, stream = event_stream })
      table.insert(raw_texts, raw_msg)
    end
  end

  local rows = {}
  local format_counts = { json = 0, logfmt = 0, delimited = 0, text = 0 }
  local extra_key_freq = {}
  local extra_key_maxw = {}
  local delim_info = detect_delimiter(raw_texts, opts.delimiter)
  local delim_col_roles = nil

  -- Pre-infer semantic roles for delimited columns (Timestamp, Level, Col N, Message)
  if delim_info then
    local col_ts, col_lvl, col_maxw = {}, {}, {}
    local sample_n = math.min(25, #raw_texts)
    for i = 1, sample_n do
      local parts = M.split_delimited(raw_texts[i], delim_info.delim)
      for c = 1, #parts do
        local p = parts[c]
        if is_timestamp_str(p) then
          col_ts[c] = (col_ts[c] or 0) + 1
        end
        if normalize_level(p) ~= '' then
          col_lvl[c] = (col_lvl[c] or 0) + 1
        end
        col_maxw[c] = math.max(col_maxw[c] or 0, vim.fn.strdisplaywidth(p))
      end
    end
    delim_col_roles = {}
    local ts_col, lvl_col = nil, nil
    for c = 1, delim_info.col_count do
      if not ts_col and (col_ts[c] or 0) >= math.max(1, sample_n * 0.5) then
        ts_col = c
        delim_col_roles[c] = 'timestamp'
      elseif not lvl_col and (col_lvl[c] or 0) >= math.max(1, sample_n * 0.5) then
        lvl_col = c
        delim_col_roles[c] = 'level'
      end
    end
    -- Last unassigned column becomes message
    for c = delim_info.col_count, 1, -1 do
      if not delim_col_roles[c] then
        delim_col_roles[c] = 'message'
        break
      end
    end
    for c = 1, delim_info.col_count do
      if not delim_col_roles[c] then
        delim_col_roles[c] = 'col_' .. tostring(c)
      end
    end
  end

  local function record_field(fields, k, v_str)
    fields[k] = v_str
    extra_key_freq[k] = (extra_key_freq[k] or 0) + 1
    extra_key_maxw[k] = math.max(extra_key_maxw[k] or #k, math.min(28, vim.fn.strdisplaywidth(v_str)))
  end

  for _, ent in ipairs(raw_entries) do
    local raw_msg, event_ts, event_stream = ent.raw, ent.ts, ent.stream
    local force_delim = opts.delimiter and opts.delimiter ~= '' and opts.delimiter ~= 'off'

    local jtbl, prefix_ts, prefix_text
    if not force_delim then
      jtbl, prefix_ts, prefix_text = try_parse_json(raw_msg)
    end

    if jtbl then
      format_counts.json = format_counts.json + 1
      local lead_parsed = (prefix_text and prefix_text ~= '') and parse_text_line(prefix_text) or {}
      local ts_v, ts_k = pick_first(jtbl, TS_KEYS)
      local lvl_v, lvl_k = pick_first(jtbl, LVL_KEYS)
      local src_v, src_k = pick_first(jtbl, SRC_KEYS)
      local msg_v, msg_k = pick_first(jtbl, MSG_KEYS)
      local used = {}
      if ts_k then used[ts_k] = true end
      if lvl_k then used[lvl_k] = true end
      if src_k then used[src_k] = true end
      if msg_k then used[msg_k] = true end

      -- Unwrap stringified/nested JSON inside body/payload/message/data
      local unwrapped_body = nil
      for _, bk in ipairs(BODY_WRAP_KEYS) do
        local bv = jtbl[bk]
        if type(bv) == 'string' then
          local dec = try_decode_json_obj(bv)
          if dec then
            unwrapped_body = dec
            used[bk] = true
            break
          end
        elseif type(bv) == 'table' and not vim.islist(bv) and next(bv) ~= nil then
          unwrapped_body = bv
          used[bk] = true
          break
        end
      end

      local fields = {}
      for k, v in pairs(jtbl) do
        if not used[k] then
          if type(v) == 'table' and not vim.islist(v) and next(v) ~= nil then
            for fk, fv in pairs(flatten_obj(v, k, 2)) do
              record_field(fields, fk, fv)
            end
          else
            record_field(fields, k, cell_str(v))
          end
        end
      end
      if unwrapped_body then
        for fk, fv in pairs(flatten_obj(unwrapped_body, nil, 1)) do
          record_field(fields, fk, fv)
        end
      end

      local lvl = normalize_level(lvl_v or lead_parsed.level)
      local body_display = msg_v ~= nil and cell_str(msg_v) or raw_msg
      table.insert(rows, {
        format = 'json',
        raw = raw_msg,
        raw_obj = unwrapped_body and vim.tbl_extend('force', jtbl, { _unwrapped_body = unwrapped_body }) or jtbl,
        timestamp = format_ts(ts_v or prefix_ts or lead_parsed.timestamp or event_ts),
        level = lvl,
        level_rank = LEVEL_RANK[lvl] or 0,
        source = cell_str(src_v or lead_parsed.source or event_stream or ''),
        message = body_display,
        fields = fields,
      })
    elseif delim_info then
      format_counts.delimited = format_counts.delimited + 1
      local parts = M.split_delimited(raw_msg, delim_info.delim)
      local ts_v, lvl_v, src_v, msg_v = '', '', '', ''
      local fields = {}
      local obj = {}

      for c, val in ipairs(parts) do
        local role = (delim_col_roles and delim_col_roles[c]) or ('col_' .. tostring(c))
        obj[role] = val
        if role == 'timestamp' then
          ts_v = val
        elseif role == 'level' then
          lvl_v = val
        elseif role == 'message' then
          msg_v = val
          -- If the message cell itself is JSON or logfmt, unwrap its fields too!
          local inner_json = try_decode_json_obj(val)
          if inner_json then
            obj._body = inner_json
            for fk, fv in pairs(flatten_obj(inner_json, nil, 1)) do
              record_field(fields, fk, fv)
            end
          else
            local inner_kv = try_parse_logfmt(val)
            if inner_kv then
              obj._body = inner_kv
              for fk, fv in pairs(inner_kv) do
                record_field(fields, fk, cell_str(fv))
              end
            end
          end
        else
          if src_v == '' then
            src_v = val
          end
          record_field(fields, 'Col ' .. tostring(c), val)
        end
      end

      local lvl = normalize_level(lvl_v)
      table.insert(rows, {
        format = delim_info.name,
        raw = raw_msg,
        raw_obj = obj,
        timestamp = format_ts(ts_v ~= '' and ts_v or event_ts),
        level = lvl,
        level_rank = LEVEL_RANK[lvl] or 0,
        source = src_v ~= '' and src_v or cell_str(event_stream or ''),
        message = msg_v ~= '' and msg_v or raw_msg,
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
            record_field(fields, k, cell_str(v))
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

  local dominant = 'text'
  local best = 0
  for k, cnt in pairs(format_counts) do
    if cnt > best then
      best = cnt
      dominant = (k == 'delimited' and delim_info) and delim_info.name or k
    end
  end

  local has_ts, has_lvl, has_src = false, false, false
  for _, r in ipairs(rows) do
    if r.timestamp ~= '' then has_ts = true end
    if r.level ~= '' then has_lvl = true end
    if r.source ~= '' then has_src = true end
  end

  local extra_keys = vim.tbl_keys(extra_key_freq)
  table.sort(extra_keys, function(a, b)
    if extra_key_freq[a] ~= extra_key_freq[b] then
      return extra_key_freq[a] > extra_key_freq[b]
    end
    return a < b
  end)

  -- Safe compact `table` view: Timestamp | Level | Source | Body (raw message untouched)
  local compact_cols = {}
  if has_ts then
    table.insert(compact_cols, { id = 'timestamp', label = 'Timestamp', width = 19 })
  end
  if has_lvl then
    table.insert(compact_cols, { id = 'level', label = 'Level', width = 5 })
  end
  if has_src then
    table.insert(compact_cols, { id = 'source', label = 'Source', width = 16 })
  end
  table.insert(compact_cols, { id = 'message', label = 'Body', flex = true })

  -- Combined `fields` view: Timestamp | Level | <all inferred fields up to 12> | Message (if any)
  local field_cols = {}
  if has_ts then
    table.insert(field_cols, { id = 'timestamp', label = 'Timestamp', width = 19 })
  end
  if has_lvl then
    table.insert(field_cols, { id = 'level', label = 'Level', width = 5 })
  end
  for i = 1, math.min(12, #extra_keys) do
    local k = extra_keys[i]
    local w = math.max(8, math.min(24, extra_key_maxw[k] or 12))
    table.insert(field_cols, { id = 'field:' .. k, field = k, label = k, width = w })
  end
  if #extra_keys == 0 and has_src then
    table.insert(field_cols, { id = 'source', label = 'Source', width = 16 })
  end
  table.insert(field_cols, { id = 'message', label = 'Message', flex = true })

  return {
    format = dominant,
    columns = compact_cols,
    field_columns = field_cols,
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

local function csv_escape(val)
  local s = tostring(val or '')
  if s:find('[,"\r\n]') then
    return '"' .. s:gsub('"', '""') .. '"'
  end
  return s
end

--- Serialize active columns and rows into RFC-4180 CSV lines.
---@param columns table[]
---@param rows table[]
---@return string[]
function M.to_csv(columns, rows)
  local lines = {}
  local hdr = {}
  for _, c in ipairs(columns or {}) do
    table.insert(hdr, csv_escape(c.label or c.id))
  end
  table.insert(lines, table.concat(hdr, ','))

  for _, r in ipairs(rows or {}) do
    local vals = {}
    for _, c in ipairs(columns or {}) do
      local v
      if c.field then
        v = (r.fields and r.fields[c.field]) or ''
      else
        v = r[c.id] or ''
      end
      table.insert(vals, csv_escape(v))
    end
    table.insert(lines, table.concat(vals, ','))
  end
  return lines
end

local function active_columns(view)
  local base = (view.view_mode == 'fields') and (view.parsed.field_columns or view.parsed.columns) or view.parsed.columns
  if not view.hidden_cols or next(view.hidden_cols) == nil then
    return base
  end
  local out = {}
  for _, c in ipairs(base) do
    if not view.hidden_cols[c.id] then
      table.insert(out, c)
    end
  end
  return #out > 0 and out or base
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
  local delim_str = (view.delimiter and view.delimiter ~= '') and (' · Delim: ' .. view.delimiter) or ''
  local filt_str = (view.filter_query and view.filter_query ~= '') and (' · /' .. view.filter_query) or ''
  local busy = view.loading and (' ' .. icons.glyphs.loading .. ' loading...') or ''
  local sep_w = math.max(36, (total_w or 80) - 2)
  local keys = view.streaming
      and ' [v]View  [C]Cols  [d]Delim  [<CR>]Inspect  [L]Level  [/]Filter  [<Space>]Pause  [s]Save/CSV  [h]Back'
    or (view.has_windows
      and ' [1-5]Win  [v]View  [C]Cols  [d]Delim  [<CR>]Inspect  [L]Level  [/]Filter  [r]Refresh  [s]Save/CSV  [h]Back'
      or ' [v]View  [C]Cols  [d]Delim  [<CR>]Inspect  [L]Level  [/]Filter  [s]Save/CSV  [q]Close')
  return {
    (' %s %s%s%s'):format(icons.glyphs.log_group, view.title or 'Log Viewer', tail_str, busy),
    (' Format: %s · View: %s · Level: %s · Rows: %d/%d%s%s%s'):format(
      view.parsed.format or 'text',
      view.view_mode or 'fields',
      lf.label,
      #view.filtered_rows,
      #view.parsed.rows,
      win_str,
      delim_str,
      filt_str
    ),
    keys,
    ' ' .. string.rep('─', sep_w),
  }
end

local HIST_BLOCKS = { '▁', '▂', '▃', '▄', '▅', '▆', '▇', '█' }
local FALLBACK_COL_HLS = { 'Identifier', 'String', 'Number', 'Type', 'Constant', 'Special', 'Function' }

local function rainbow_col_hl(col_idx)
  local csv_hl = 'CsvViewCol' .. tostring((col_idx - 1) % 9)
  if vim.fn.hlexists(csv_hl) == 1 then
    return csv_hl
  end
  return FALLBACK_COL_HLS[((col_idx - 1) % #FALLBACK_COL_HLS) + 1]
end

--- Build a 1-line log volume + error spike histogram strip across loaded rows.
---@param rows table[]
---@param max_buckets? integer
---@return { text: string, spans: table[], err_count: integer, warn_count: integer }|nil
function M.build_histogram(rows, max_buckets)
  if type(rows) ~= 'table' or #rows == 0 then
    return nil
  end
  local bucket_cnt = math.max(8, math.min(max_buckets or 32, #rows))
  local buckets = {}
  for b = 1, bucket_cnt do
    buckets[b] = { count = 0, max_rank = 0 }
  end
  local err_count, warn_count = 0, 0
  for i, r in ipairs(rows) do
    local rank = r.level_rank or 0
    if rank >= 4 then
      err_count = err_count + 1
    elseif rank == 3 then
      warn_count = warn_count + 1
    end
    local b = math.floor(((i - 1) / #rows) * bucket_cnt) + 1
    b = math.max(1, math.min(bucket_cnt, b))
    buckets[b].count = buckets[b].count + 1
    if rank > buckets[b].max_rank then
      buckets[b].max_rank = rank
    end
  end

  local peak = 1
  for b = 1, bucket_cnt do
    if buckets[b].count > peak then
      peak = buckets[b].count
    end
  end

  local prefix = ' Activity: '
  local chars = { prefix }
  local spans = { { start_col = 0, end_col = #prefix, hl = 'AwsLogHeader' } }
  local byte_pos = #prefix

  for b = 1, bucket_cnt do
    local cnt = buckets[b].count
    local ch
    if cnt == 0 then
      ch = ' '
    else
      local idx = math.max(1, math.min(#HIST_BLOCKS, math.floor((cnt / peak) * (#HIST_BLOCKS - 1) + 0.5) + 1))
      ch = HIST_BLOCKS[idx]
    end
    table.insert(chars, ch)
    local hl = 'AwsLogInfo'
    if buckets[b].max_rank >= 4 then
      hl = 'AwsLogError'
    elseif buckets[b].max_rank == 3 then
      hl = 'AwsLogWarn'
    elseif cnt == 0 then
      hl = 'AwsLogTs'
    end
    table.insert(spans, { start_col = byte_pos, end_col = byte_pos + #ch, hl = hl })
    byte_pos = byte_pos + #ch
  end

  local summary = ('  (%d err · %d warn)'):format(err_count, warn_count)
  table.insert(chars, summary)
  local sum_hl = err_count > 0 and 'AwsLogError' or (warn_count > 0 and 'AwsLogWarn' or 'AwsLogHeader')
  table.insert(spans, { start_col = byte_pos, end_col = byte_pos + #summary, hl = sum_hl })

  return {
    text = table.concat(chars),
    spans = spans,
    err_count = err_count,
    warn_count = warn_count,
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

  if #view.filtered_rows >= 5 then
    local hist = M.build_histogram(view.filtered_rows, math.min(36, math.max(10, width - 32)))
    if hist then
      local h_lidx = #lines
      table.insert(lines, hist.text)
      for _, sp in ipairs(hist.spans) do
        table.insert(spans, { line = h_lidx, start_col = sp.start_col, end_col = sp.end_col, hl = sp.hl })
      end
    end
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

  -- Structured table view (`fields` combined union OR `table` compact Body fallback)
  local cols = active_columns(view)
  local fixed_w = 1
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
  table.insert(lines, ' ' .. string.rep('─', math.max(36, vim.fn.strdisplaywidth(hdr_line) - 1)))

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
        raw_v = r.fields and r.fields[c.field]
        if raw_v == nil or raw_v == '' then
          raw_v = '—'
        end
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
      elseif raw_v == '—' then
        table.insert(col_spans, { s = byte_pos, e = byte_pos + #cell, hl = 'AwsLogTs' })
      elseif c.field and view.view_mode == 'fields' then
        table.insert(col_spans, { s = byte_pos, e = byte_pos + #cell, hl = rainbow_col_hl(i) })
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
      vim.wo[win].foldcolumn = '0'
      vim.wo[win].statuscolumn = ''
      vim.wo[win].list = false
    end)
  end

  local raw_items = vim.deepcopy(opts.items or {})
  local delimiter = opts.delimiter
  local parsed = M.parse_lines(raw_items, { delimiter = delimiter })
  local view = {
    title = opts.title or 'Log Viewer',
    view_idx = 1,
    view_mode = opts.view_mode or 'fields',
    level_idx = 1,
    filter_query = '',
    delimiter = delimiter,
    hidden_cols = {},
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

  bind('C', function()
    local base = (view.view_mode == 'fields') and view.parsed.field_columns or view.parsed.columns
    local items = { { id = '__reset__', label = 'Show all columns' } }
    for _, c in ipairs(base or {}) do
      local vis = not view.hidden_cols[c.id]
      table.insert(items, { id = c.id, label = (vis and '[x] ' or '[ ] ') .. (c.label or c.id) })
    end
    vim.ui.select(items, {
      prompt = 'Toggle column visibility',
      format_item = function(it)
        return it.label
      end,
    }, function(sel)
      if not sel then
        return
      end
      if sel.id == '__reset__' then
        view.hidden_cols = {}
      else
        view.hidden_cols[sel.id] = not view.hidden_cols[sel.id] or nil
      end
      rebuild_and_paint(false)
    end)
  end)

  bind('d', function()
    vim.ui.input({
      prompt = 'Delimiter override (|, ,, ;, \\t, ::, off, or blank=auto): ',
      default = view.delimiter or '',
    }, function(val)
      if val == nil then
        return
      end
      local trimmed = val == '\\t' and '\t' or val
      view.delimiter = trimmed ~= '' and trimmed or nil
      view.hidden_cols = {}
      view.parsed = M.parse_lines(raw_items, { delimiter = view.delimiter })
      rebuild_and_paint(false)
    end)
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
    vim.ui.select(
      { 'Open inferred table in csvview.nvim', 'Export inferred table as CSV (.csv)', 'Save raw log (.log)' },
      { prompt = 'Save / Export logs' },
      function(choice)
        if not choice then
          return
        end
        if choice:find('csvview', 1, true) then
          local csv_lines = M.to_csv(active_columns(view), view.filtered_rows)
          local ok_d, drawer = pcall(require, 'aws-explorer.ui.drawer')
          local target_win = ok_d and drawer.editing_window() or vim.api.nvim_get_current_win()
          local cbuf = vim.api.nvim_create_buf(false, true)
          vim.bo[cbuf].buftype = 'nofile'
          vim.bo[cbuf].bufhidden = 'wipe'
          vim.bo[cbuf].swapfile = false
          vim.api.nvim_buf_set_lines(cbuf, 0, -1, false, csv_lines)
          vim.bo[cbuf].filetype = 'csv'
          vim.bo[cbuf].modifiable = false
          vim.api.nvim_set_current_win(target_win)
          vim.api.nvim_win_set_buf(target_win, cbuf)
          local ok_csv, csvview = pcall(require, 'csvview')
          if ok_csv and csvview.enable then
            pcall(csvview.enable, cbuf)
          end
          vim.keymap.set('n', 'q', '<cmd>close<cr>', { buffer = cbuf, silent = true, nowait = true })
          return
        end
        local is_csv = choice:find('CSV', 1, true) ~= nil
        local default_path = vim.fn.getcwd() .. (is_csv and '/cloudwatch_logs.csv' or '/cloudwatch.log')
        vim.ui.input({ prompt = 'Output path: ', default = default_path }, function(path)
          if not path or vim.trim(path) == '' then
            return
          end
          local out
          if is_csv then
            out = M.to_csv(active_columns(view), view.filtered_rows)
          else
            out = {}
            for _, r in ipairs(view.filtered_rows) do
              table.insert(out, r.timestamp ~= '' and (r.timestamp .. ' ' .. r.raw) or r.raw)
            end
          end
          vim.fn.writefile(out, vim.fn.expand(vim.trim(path)))
          vim.notify(('Exported %d lines to %s'):format(#out, path), vim.log.levels.INFO, { title = 'AWS Explorer' })
        end)
      end
    )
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
      view.parsed = M.parse_lines(raw_items, { delimiter = view.delimiter })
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
      if #raw_items > 2000 then
        local trimmed = {}
        for i = #raw_items - 1999, #raw_items do
          table.insert(trimmed, raw_items[i])
        end
        raw_items = trimmed
      end
      if not view.paused then
        view.parsed = M.parse_lines(raw_items, { delimiter = view.delimiter })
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
