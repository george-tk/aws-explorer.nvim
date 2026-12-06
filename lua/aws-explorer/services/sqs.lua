local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')
local icons = require('aws-explorer.ui.icons')
local popup = require('aws-explorer.ui.popup')
local inline_input = require('aws-explorer.ui.inline_input')
local buffer_editor = require('aws-explorer.ui.buffer_editor')
local metrics_ui = require('aws-explorer.ui.metrics')

local M = {
  id = 'sqs',
  name = 'SQS',
  keymaps = {
    { key = 's', desc = 'Send message (or edit & send selected)', fn = 'send_message', mutating = true },
    { key = 't', desc = 'Save message/history as Template', fn = 'save_template' },
    { key = 'n', desc = 'Rename Template', fn = 'rename_template' },
    { key = 'M', desc = 'Queue metrics (CloudWatch)', fn = 'metrics' },
    { key = 'd', desc = 'DLQ redrive (start / check)', fn = 'redrive', mutating = true },
    { key = 'g', desc = 'Go to linked DLQ', fn = 'jump_dlq' },
  },
  default_sort = { id = 'timestamp', desc = true },
  default_preview = true,
}

local MAX_HISTORY_ENTRY_BYTES = 64 * 1024
local ATTR_CONCURRENCY = 6

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = 'AWS Explorer (SQS)' })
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

local function pretty_json(val)
  local encoded = type(val) == 'string' and val or vim.json.encode(val)
  if vim.fn.executable('jq') == 1 then
    local res = vim.system({ 'jq', '.' }, { stdin = encoded, text = true }):wait()
    if res.code == 0 and res.stdout and vim.trim(res.stdout) ~= '' then
      return vim.split(vim.trim(res.stdout), '\n', { plain = true })
    end
  end
  local out, indent, in_str, esc = {}, 0, false, false
  local line = {}
  local function flush()
    table.insert(out, string.rep('  ', indent) .. table.concat(line))
    line = {}
  end
  for i = 1, #encoded do
    local ch = encoded:sub(i, i)
    if in_str then
      table.insert(line, ch)
      if esc then
        esc = false
      elseif ch == '\\' then
        esc = true
      elseif ch == '"' then
        in_str = false
      end
    else
      if ch == '"' then
        in_str = true
        table.insert(line, ch)
      elseif ch == '{' or ch == '[' then
        table.insert(line, ch)
        local nxt = encoded:sub(i + 1, i + 1)
        if nxt ~= '}' and nxt ~= ']' then
          flush()
          indent = indent + 1
        end
      elseif ch == '}' or ch == ']' then
        local prev = encoded:sub(i - 1, i - 1)
        if prev ~= '{' and prev ~= '[' then
          flush()
          indent = math.max(0, indent - 1)
        end
        table.insert(line, ch)
      elseif ch == ',' then
        table.insert(line, ch)
        flush()
      elseif ch == ':' then
        table.insert(line, ': ')
      elseif not ch:match('%s') then
        table.insert(line, ch)
      end
    end
  end
  if #line > 0 then
    flush()
  end
  return out
end

local function body_size_bytes(body)
  if type(body) == 'string' then
    return #body
  end
  local ok_e, enc = pcall(vim.json.encode, body or '')
  return ok_e and #enc or 0
end

local function body_size_str(body)
  return icons.format_bytes(body_size_bytes(body))
end

local function format_body_preview(body)
  if type(body) == 'table' then
    return pretty_json(body), 'json'
  end
  local str = tostring(body or '')
  local ok_j, decoded = pcall(vim.json.decode, str)
  if ok_j and type(decoded) == 'table' then
    return pretty_json(decoded), 'json'
  end
  return vim.split(str, '\n', { plain = true }), 'text'
end

---@param url string
---@return string
function M.queue_name_from_url(url)
  local trimmed = (url or ''):gsub('/+$', '')
  return trimmed:match('([^/]+)$') or trimmed
end

---@param attrs table|nil
---@param dlq_count? integer
---@return string
function M.format_queue_meta(attrs, dlq_count)
  if type(attrs) ~= 'table' then
    return ''
  end
  local vis = tonumber(attrs.ApproximateNumberOfMessages) or 0
  local inflight = tonumber(attrs.ApproximateNumberOfMessagesNotVisible) or 0
  local parts = {}
  if inflight > 0 then
    table.insert(parts, ('%d·%d⟳'):format(vis, inflight))
  else
    table.insert(parts, tostring(vis))
  end
  if type(dlq_count) == 'number' and dlq_count > 0 then
    table.insert(parts, 'DLQ:' .. tostring(dlq_count))
  end
  return table.concat(parts, ' ')
end

local function format_msg_count(attrs)
  if type(attrs) ~= 'table' then
    return '0'
  end
  local vis = tonumber(attrs.ApproximateNumberOfMessages) or 0
  local inflight = tonumber(attrs.ApproximateNumberOfMessagesNotVisible) or 0
  if inflight > 0 then
    return ('%d·%d⟳'):format(vis, inflight)
  end
  return tostring(vis)
end

---@param attrs table|nil
---@return string|nil dlq_arn
---@return string|nil dlq_name
function M.parse_dlq(attrs)
  if not (attrs and type(attrs.RedrivePolicy) == 'string' and attrs.RedrivePolicy ~= '') then
    return nil, nil
  end
  local ok, rp = pcall(vim.json.decode, attrs.RedrivePolicy)
  if not ok or type(rp) ~= 'table' or type(rp.deadLetterTargetArn) ~= 'string' then
    return nil, nil
  end
  local arn = rp.deadLetterTargetArn
  local name = arn:match(':([^:]+)$')
  return arn, name
end

-------------------------------------------------------------------------------
-- Multi-Column Table Definitions (Adaptive Right Panel)
-------------------------------------------------------------------------------

M.columns = {
  {
    id = 'name',
    label = 'Name',
    sort_key = function(node)
      return node.label or node.name or ''
    end,
  },
  {
    id = 'timestamp',
    label = 'Timestamp',
    width = 19,
    default_desc = true,
    sort_key = function(node)
      return node.timestamp or ''
    end,
    format = function(node)
      if node.timestamp and node.timestamp ~= '' then
        return node.timestamp, 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
  {
    id = 'details',
    label = 'Details',
    width = 14,
    sort_key = function(node)
      return node.details or node.meta or ''
    end,
    format = function(node)
      if node.details and node.details ~= '' then
        return node.details, node.details_hl or 'AwsExplorerMeta'
      end
      if node.meta and node.meta ~= '' then
        return node.meta, node.meta_hl or 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
  {
    id = 'size',
    label = 'Size',
    width = 9,
    align = 'right',
    default_desc = true,
    sort_key = function(node)
      return type(node.size) == 'number' and node.size or -1
    end,
    format = function(node)
      if type(node.size) == 'number' then
        return icons.format_bytes(node.size), 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
}

function M.pin_top(node)
  if node.kind == 'queue' then
    return 1
  elseif node.kind == 'queue_messages' then
    return 1
  elseif node.kind == 'queue_history' then
    return 2
  elseif node.kind == 'queue_templates' then
    return 3
  elseif node.kind == 'sqs_message' or node.kind == 'sqs_history_item' or node.kind == 'sqs_template_item' then
    return 4
  end
  return 5
end

-------------------------------------------------------------------------------
-- Strict Per-Queue Sent History & Templates (keyed by profile::region::queue)
-------------------------------------------------------------------------------

M.history = {}
M.templates = {}

function M.history.path()
  if M.history._path_override then
    return M.history._path_override
  end
  return vim.fn.stdpath('state') .. '/aws-explorer/sqs_history.json'
end

---@param queue_name string
---@param ctx? table
---@return string
function M.history.scope_key(queue_name, ctx)
  local c = ctx or state.context()
  local prof = c.target_key or c.profile or 'default'
  local reg = c.region or 'unset'
  return ('%s::%s::%s'):format(prof, reg, queue_name)
end

local function load_store()
  local path = M.history.path()
  if vim.fn.filereadable(path) ~= 1 then
    return {}
  end
  local ok_read, lines = pcall(vim.fn.readfile, path)
  if not ok_read or not lines or #lines == 0 then
    return {}
  end
  local ok_dec, decoded = pcall(vim.json.decode, table.concat(lines, '\n'))
  return (ok_dec and type(decoded) == 'table') and decoded or {}
end

local function save_store(store)
  local path = M.history.path()
  vim.fn.mkdir(vim.fn.fnamemodify(path, ':h'), 'p')
  local ok_enc, encoded = pcall(vim.json.encode, store)
  if not ok_enc then
    return false
  end
  pcall(vim.fn.writefile, { encoded }, path)
  pcall(vim.uv.fs_chmod, path, tonumber('600', 8))
  return true
end

local function get_bucket(store, key)
  local raw = store[key]
  if type(raw) ~= 'table' then
    local bucket = { history = {}, templates = {} }
    store[key] = bucket
    return bucket
  end
  if raw.history ~= nil or raw.templates ~= nil then
    raw.history = type(raw.history) == 'table' and raw.history or {}
    raw.templates = type(raw.templates) == 'table' and raw.templates or {}
    return raw
  end
  local hist, tmpls = {}, {}
  for _, entry in ipairs(raw) do
    if entry.pinned then
      table.insert(tmpls, {
        id = entry.id,
        name = entry.label or ('template-' .. tostring(#tmpls + 1)),
        ts = entry.ts,
        payload = entry.payload,
      })
    else
      table.insert(hist, {
        id = entry.id,
        ts = entry.ts,
        payload = entry.payload,
      })
    end
  end
  local migrated = { history = hist, templates = tmpls }
  store[key] = migrated
  return migrated
end

function M.history.list(queue_name, ctx)
  local store = load_store()
  return get_bucket(store, M.history.scope_key(queue_name, ctx)).history
end

function M.history.latest(queue_name, ctx)
  return M.history.list(queue_name, ctx)[1]
end

function M.history.record(queue_name, payload, ctx, message_id)
  local ok_enc, sig = pcall(vim.json.encode, payload)
  if not ok_enc or #sig > MAX_HISTORY_ENTRY_BYTES then
    return false
  end
  local store = load_store()
  local bucket = get_bucket(store, M.history.scope_key(queue_name, ctx))
  local kept = {}
  for _, entry in ipairs(bucket.history) do
    local ok_e, esig = pcall(vim.json.encode, entry.payload)
    if not (ok_e and esig == sig) then
      table.insert(kept, entry)
    end
  end
  local now = os.time()
  table.insert(kept, 1, {
    id = tostring(now) .. '-' .. tostring(math.random(1000, 9999)),
    ts = os.date('%Y-%m-%d %H:%M:%S', now),
    ts_epoch = now,
    message_id = message_id,
    payload = payload,
  })
  local limit = (config.get().sqs and config.get().sqs.history_limit) or 25
  while #kept > limit do
    table.remove(kept)
  end
  bucket.history = kept
  return save_store(store)
end

function M.history.remove(queue_name, entry_id, ctx)
  local store = load_store()
  local bucket = get_bucket(store, M.history.scope_key(queue_name, ctx))
  local out = {}
  for _, entry in ipairs(bucket.history) do
    if entry.id ~= entry_id then
      table.insert(out, entry)
    end
  end
  bucket.history = out
  save_store(store)
end

function M.history.clear(queue_name, ctx)
  local store = load_store()
  get_bucket(store, M.history.scope_key(queue_name, ctx)).history = {}
  save_store(store)
end

function M.templates.list(queue_name, ctx)
  local store = load_store()
  return get_bucket(store, M.history.scope_key(queue_name, ctx)).templates
end

function M.templates.save(queue_name, name, payload, ctx)
  local ok_enc, sig = pcall(vim.json.encode, payload)
  if not ok_enc or #sig > MAX_HISTORY_ENTRY_BYTES then
    return false
  end
  local store = load_store()
  local bucket = get_bucket(store, M.history.scope_key(queue_name, ctx))
  for _, tmpl in ipairs(bucket.templates) do
    if tmpl.name == name then
      tmpl.payload = payload
      tmpl.ts = os.date('%Y-%m-%d %H:%M:%S')
      return save_store(store)
    end
  end
  table.insert(bucket.templates, 1, {
    id = tostring(os.time()) .. '-' .. tostring(math.random(1000, 9999)),
    name = name,
    ts = os.date('%Y-%m-%d %H:%M:%S'),
    payload = payload,
  })
  return save_store(store)
end

function M.templates.rename(queue_name, tmpl_id, new_name, ctx)
  local store = load_store()
  local bucket = get_bucket(store, M.history.scope_key(queue_name, ctx))
  for _, tmpl in ipairs(bucket.templates) do
    if tmpl.id == tmpl_id then
      tmpl.name = new_name
      break
    end
  end
  save_store(store)
end

function M.templates.remove(queue_name, tmpl_id, ctx)
  local store = load_store()
  local bucket = get_bucket(store, M.history.scope_key(queue_name, ctx))
  local out = {}
  for _, tmpl in ipairs(bucket.templates) do
    if tmpl.id ~= tmpl_id then
      table.insert(out, tmpl)
    end
  end
  bucket.templates = out
  save_store(store)
end

function M.templates.clear(queue_name, ctx)
  local store = load_store()
  get_bucket(store, M.history.scope_key(queue_name, ctx)).templates = {}
  save_store(store)
end

-------------------------------------------------------------------------------
-- Item Formatters (retained for pure-Lua formatting & tests)
-------------------------------------------------------------------------------

function M.format_message_item(msg)
  local attrs = msg.Attributes or {}
  local sent_ms = tonumber(attrs.SentTimestamp)
  local ts = sent_ms and os.date('%Y-%m-%d %H:%M:%S', math.floor(sent_ms / 1000)) or 'unknown            '
  local id = tostring(msg.MessageId or '')
  return ts .. ' ' .. id, { { ts .. '  ', 'AwsExplorerMeta' }, { id, 'Normal' } }
end

function M.format_history_item(entry)
  local p = entry.payload or {}
  local ts = tostring(entry.ts or 'unknown            ')
  local ident = (entry.message_id and entry.message_id ~= '') and entry.message_id or body_size_str(p.body)
  return ts .. ' ' .. ident, { { ts .. '  ', 'AwsExplorerMeta' }, { ident, 'Normal' } }
end

function M.format_template_item(tmpl)
  local ts = tostring(tmpl.ts or 'unknown            ')
  local name = tostring(tmpl.name or 'unnamed')
  return ts .. ' ' .. name, { { ts .. '  ', 'AwsExplorerMeta' }, { name, 'Normal' } }
end

-------------------------------------------------------------------------------
-- Send Payload Parsing & CLI Arg Construction
-------------------------------------------------------------------------------

function M.default_send_payload(is_fifo)
  local payload = {
    body = {
      message = 'hello from aws-explorer.nvim',
    },
    delay_seconds = 0,
    message_attributes = vim.empty_dict(),
  }
  if is_fifo then
    payload.message_group_id = 'default'
    payload.message_deduplication_id = ''
  end
  return payload
end

function M.parse_send_payload(raw_text, is_fifo)
  local ok, decoded = pcall(vim.json.decode, raw_text)
  if not ok or type(decoded) ~= 'table' then
    return nil, 'Invalid JSON payload: ' .. tostring(decoded)
  end
  if decoded.body == nil then
    return nil, 'Payload must contain a "body" field'
  end
  local body_str
  if type(decoded.body) == 'string' then
    body_str = decoded.body
  else
    local ok_b, enc = pcall(vim.json.encode, decoded.body)
    if not ok_b then
      return nil, 'Failed to encode "body": ' .. tostring(enc)
    end
    body_str = enc
  end
  if is_fifo and (type(decoded.message_group_id) ~= 'string' or vim.trim(decoded.message_group_id) == '') then
    return nil, 'FIFO queues require a non-empty "message_group_id"'
  end
  local delay = tonumber(decoded.delay_seconds)
  if delay and (delay < 0 or delay > 900) then
    return nil, '"delay_seconds" must be between 0 and 900'
  end
  return {
    raw = decoded,
    body_str = body_str,
    delay_seconds = delay and delay > 0 and math.floor(delay) or nil,
    message_attributes = type(decoded.message_attributes) == 'table'
        and next(decoded.message_attributes) ~= nil
        and decoded.message_attributes
      or nil,
    message_group_id = type(decoded.message_group_id) == 'string'
        and vim.trim(decoded.message_group_id) ~= ''
        and vim.trim(decoded.message_group_id)
      or nil,
    message_deduplication_id = type(decoded.message_deduplication_id) == 'string'
        and vim.trim(decoded.message_deduplication_id) ~= ''
        and vim.trim(decoded.message_deduplication_id)
      or nil,
  }, nil
end

function M.build_send_args(queue_url, parsed)
  local args = { 'sqs', 'send-message', '--queue-url', queue_url, '--message-body', parsed.body_str }
  if parsed.delay_seconds then
    vim.list_extend(args, { '--delay-seconds', tostring(parsed.delay_seconds) })
  end
  if parsed.message_attributes then
    vim.list_extend(args, { '--message-attributes', vim.json.encode(parsed.message_attributes) })
  end
  if parsed.message_group_id then
    vim.list_extend(args, { '--message-group-id', parsed.message_group_id })
  end
  if parsed.message_deduplication_id then
    vim.list_extend(args, { '--message-deduplication-id', parsed.message_deduplication_id })
  end
  return args
end

-------------------------------------------------------------------------------
-- Tree Nodes & Programmatic Ops
-------------------------------------------------------------------------------

function M.root_node()
  return {
    id = 'sqs::root',
    service = 'sqs',
    kind = 'service',
    name = 'SQS',
    label = 'SQS',
    icon = icons.glyphs.sqs,
    icon_hl = 'AwsExplorerService',
    hl = 'AwsExplorerService',
    expandable = true,
  }
end

local function make_queue_node(url)
  local name = M.queue_name_from_url(url)
  local is_fifo = vim.endswith(name, '.fifo')
  return {
    id = 'sqs::queue::' .. name,
    service = 'sqs',
    kind = 'queue',
    name = name,
    label = name,
    queue_url = url,
    is_fifo = is_fifo,
    attrs = nil,
    arn = nil,
    dlq_arn = nil,
    dlq_name = nil,
    icon = is_fifo and icons.glyphs.queue_fifo or icons.glyphs.queue,
    icon_hl = is_fifo and 'AwsExplorerIconConfig' or 'AwsExplorerBucket',
    hl = 'AwsExplorerBucket',
    meta = '',
    details = '',
    expandable = true,
  }
end

local function make_queue_children(qnode)
  local hist_count = #M.history.list(qnode.name)
  local tmpl_count = #M.templates.list(qnode.name)
  return {
    {
      id = qnode.id .. '::messages',
      service = 'sqs',
      kind = 'queue_messages',
      name = 'Messages',
      label = 'Messages',
      queue_node = qnode,
      queue_url = qnode.queue_url,
      queue_name = qnode.name,
      icon = icons.glyphs.messages,
      icon_hl = 'AwsExplorerIconCode',
      hl = 'AwsExplorerFolder',
      meta = format_msg_count(qnode.attrs),
      details = format_msg_count(qnode.attrs),
      expandable = true,
    },
    {
      id = qnode.id .. '::history',
      service = 'sqs',
      kind = 'queue_history',
      name = 'Sent History',
      label = 'Sent History',
      queue_node = qnode,
      queue_url = qnode.queue_url,
      queue_name = qnode.name,
      icon = icons.glyphs.history,
      icon_hl = 'AwsExplorerIconLog',
      hl = 'AwsExplorerFolder',
      meta = tostring(hist_count),
      details = tostring(hist_count) .. ' sent',
      expandable = true,
    },
    {
      id = qnode.id .. '::templates',
      service = 'sqs',
      kind = 'queue_templates',
      name = 'Templates',
      label = 'Templates',
      queue_node = qnode,
      queue_url = qnode.queue_url,
      queue_name = qnode.name,
      icon = icons.glyphs.pin,
      icon_hl = 'AwsExplorerIconDoc',
      hl = 'AwsExplorerFolder',
      meta = tostring(tmpl_count),
      details = tostring(tmpl_count) .. ' saved',
      expandable = true,
    },
  }
end

local function make_message_node(qnode, msg, idx)
  local attrs = msg.Attributes or {}
  local sent_ms = tonumber(attrs.SentTimestamp)
  local ts = sent_ms and os.date('%Y-%m-%d %H:%M:%S', math.floor(sent_ms / 1000)) or ''
  local rc = tonumber(attrs.ApproximateReceiveCount) or 1
  local id = tostring(msg.MessageId or ('msg-' .. tostring(idx)))
  return {
    id = qnode.id .. '::msg::' .. id .. '::' .. tostring(idx),
    service = 'sqs',
    kind = 'sqs_message',
    name = id,
    label = id,
    queue_node = qnode,
    msg = msg,
    timestamp = ts,
    details = 'rc:' .. tostring(rc),
    details_hl = rc > 1 and 'DiagnosticWarn' or 'AwsExplorerMeta',
    size = body_size_bytes(msg.Body or ''),
    icon = icons.glyphs.file,
    icon_hl = 'AwsExplorerIconJson',
    hl = 'AwsExplorerFile',
    expandable = false,
  }
end

local function make_history_node(qnode, entry)
  local p = entry.payload or {}
  local ident = (entry.message_id and entry.message_id ~= '') and entry.message_id or tostring(entry.id)
  local detail = ''
  if tonumber(p.delay_seconds) and tonumber(p.delay_seconds) > 0 then
    detail = 'delay:' .. tostring(p.delay_seconds) .. 's'
  elseif p.message_group_id and p.message_group_id ~= '' then
    detail = 'grp:' .. tostring(p.message_group_id)
  end
  return {
    id = qnode.id .. '::hist::' .. tostring(entry.id),
    service = 'sqs',
    kind = 'sqs_history_item',
    name = ident,
    label = ident,
    queue_node = qnode,
    entry = entry,
    timestamp = tostring(entry.ts or ''),
    details = detail,
    size = body_size_bytes(p.body),
    icon = icons.glyphs.history,
    icon_hl = 'AwsExplorerIconLog',
    hl = 'AwsExplorerFile',
    expandable = false,
  }
end

local function make_template_node(qnode, tmpl)
  local p = tmpl.payload or {}
  local detail = ''
  if tonumber(p.delay_seconds) and tonumber(p.delay_seconds) > 0 then
    detail = 'delay:' .. tostring(p.delay_seconds) .. 's'
  elseif p.message_group_id and p.message_group_id ~= '' then
    detail = 'grp:' .. tostring(p.message_group_id)
  end
  return {
    id = qnode.id .. '::tmpl::' .. tostring(tmpl.id),
    service = 'sqs',
    kind = 'sqs_template_item',
    name = tostring(tmpl.name or 'unnamed'),
    label = tostring(tmpl.name or 'unnamed'),
    queue_node = qnode,
    tmpl = tmpl,
    timestamp = tostring(tmpl.ts or ''),
    details = detail,
    size = body_size_bytes(p.body),
    icon = icons.glyphs.file,
    icon_hl = 'AwsExplorerIconDoc',
    hl = 'AwsExplorerFile',
    expandable = false,
  }
end

local function resolve_queue_node(node)
  if not node then
    return nil
  end
  if node.kind == 'queue' then
    return node
  end
  return node.queue_node
end

local function refresh_queue_tree(qnode, drawer)
  if not qnode then
    return
  end
  local d = drawer
  if not d then
    local ok, mod = pcall(require, 'aws-explorer.ui.drawer')
    d = ok and mod or nil
  end
  if not d then
    return
  end
  if d.is_expanded and d.is_expanded(qnode.id) then
    d.set_cached(qnode.id, make_queue_children(qnode))
  end
  if d.is_expanded and d.is_expanded(qnode.id .. '::history') then
    local hnodes = {}
    for _, e in ipairs(M.history.list(qnode.name)) do
      table.insert(hnodes, make_history_node(qnode, e))
    end
    d.set_cached(qnode.id .. '::history', hnodes)
  end
  if d.is_expanded and d.is_expanded(qnode.id .. '::templates') then
    local tnodes = {}
    for _, t in ipairs(M.templates.list(qnode.name)) do
      table.insert(tnodes, make_template_node(qnode, t))
    end
    d.set_cached(qnode.id .. '::templates', tnodes)
  end
  d.render()
end

M.ops = {}

function M.ops.list_queues(token, cb)
  local args = { 'sqs', 'list-queues', '--max-results', '1000' }
  if token and token ~= '' then
    vim.list_extend(args, { '--next-token', token })
  end
  cli.run(args, cb)
end

function M.ops.get_attributes(queue_url, attr_names, cb)
  local args = { 'sqs', 'get-queue-attributes', '--queue-url', queue_url, '--attribute-names' }
  vim.list_extend(args, attr_names or { 'All' })
  cli.run(args, cb)
end

function M.ops.list_tags(queue_url, cb)
  cli.run({ 'sqs', 'list-queue-tags', '--queue-url', queue_url }, cb)
end

function M.ops.receive_messages(queue_url, opts, cb)
  opts = opts or {}
  local sqs_cfg = config.get().sqs or {}
  local args = {
    'sqs',
    'receive-message',
    '--queue-url',
    queue_url,
    '--visibility-timeout',
    tostring(opts.visibility_timeout or 0),
    '--max-number-of-messages',
    tostring(opts.max_messages or sqs_cfg.max_messages or 10),
    '--wait-time-seconds',
    tostring(opts.wait_time_seconds or sqs_cfg.wait_time_seconds or 1),
    '--attribute-names',
    'All',
    '--message-attribute-names',
    'All',
  }
  cli.run(args, cb)
end

function M.ops.send_message(queue_url, parsed, cb)
  cli.run(M.build_send_args(queue_url, parsed), cb)
end

function M.ops.delete_message(queue_url, receipt_handle, cb)
  cli.run({ 'sqs', 'delete-message', '--queue-url', queue_url, '--receipt-handle', receipt_handle }, cb)
end

function M.ops.create_queue(name, cb)
  local args = { 'sqs', 'create-queue', '--queue-name', name }
  if vim.endswith(name, '.fifo') then
    vim.list_extend(args, { '--attributes', 'FifoQueue=true,ContentBasedDeduplication=true' })
  end
  cli.run(args, cb)
end

function M.ops.delete_queue(queue_url, cb)
  cli.run({ 'sqs', 'delete-queue', '--queue-url', queue_url }, cb)
end

function M.ops.purge_queue(queue_url, cb)
  cli.run({ 'sqs', 'purge-queue', '--queue-url', queue_url }, cb)
end

function M.ops.list_move_tasks(source_arn, cb)
  cli.run({ 'sqs', 'list-message-move-tasks', '--source-arn', source_arn }, cb)
end

function M.ops.start_move_task(source_arn, dest_arn, cb)
  local args = { 'sqs', 'start-message-move-task', '--source-arn', source_arn }
  if dest_arn and dest_arn ~= '' then
    vim.list_extend(args, { '--destination-arn', dest_arn })
  end
  cli.run(args, cb)
end

local function hydrate_queue_nodes(nodes)
  if #nodes == 0 then
    return
  end
  local by_name = {}
  for _, n in ipairs(nodes) do
    if n.kind == 'queue' and n.name then
      by_name[n.name] = n
    end
  end

  local function update_dlq_badges()
    for _, q in ipairs(nodes) do
      if q.kind == 'queue' and q.attrs then
        local dlq_count = 0
        if q.dlq_name and by_name[q.dlq_name] and by_name[q.dlq_name].attrs then
          local da = by_name[q.dlq_name].attrs
          dlq_count = (tonumber(da.ApproximateNumberOfMessages) or 0)
            + (tonumber(da.ApproximateNumberOfMessagesNotVisible) or 0)
        end
        q.dlq_count = dlq_count
        q.meta = M.format_queue_meta(q.attrs, dlq_count)
        q.details = q.meta
        q.details_hl = dlq_count > 0 and 'DiagnosticWarn' or 'AwsExplorerMeta'
      end
    end
  end

  local idx = 1
  local in_flight = 0
  local attrs_wanted = {
    'ApproximateNumberOfMessages',
    'ApproximateNumberOfMessagesNotVisible',
    'ApproximateNumberOfMessagesDelayed',
    'QueueArn',
    'RedrivePolicy',
    'FifoQueue',
  }
  local function pump()
    while in_flight < ATTR_CONCURRENCY and idx <= #nodes do
      local node = nodes[idx]
      idx = idx + 1
      if node.kind == 'queue' then
        in_flight = in_flight + 1
        M.ops.get_attributes(node.queue_url, attrs_wanted, function(err, data)
          in_flight = in_flight - 1
          if not err and data and data.Attributes then
            node.attrs = data.Attributes
            node.arn = data.Attributes.QueueArn
            node.dlq_arn, node.dlq_name = M.parse_dlq(data.Attributes)
            update_dlq_badges()
            local ok_d, drawer = pcall(require, 'aws-explorer.ui.drawer')
            if ok_d and drawer.is_open() and drawer.active_service() == 'sqs' then
              refresh_queue_tree(node, drawer)
            end
          end
          pump()
        end)
      end
    end
  end
  pump()
end

function M.fetch_children(node, cb)
  if node.kind == 'queue' then
    cb(nil, make_queue_children(node))
    return
  end
  if node.kind == 'queue_messages' and node.queue_node then
    local qnode = node.queue_node
    notify(('Polling %s... (note: increments ApproximateReceiveCount)'):format(qnode.name))
    M.ops.receive_messages(qnode.queue_url, { visibility_timeout = 0 }, function(err, data)
      if err then
        cb(err)
        return
      end
      local out = {}
      for i, msg in ipairs((data and data.Messages) or {}) do
        table.insert(out, make_message_node(qnode, msg, i))
      end
      cb(nil, out)
    end)
    return
  end
  if node.kind == 'queue_history' and node.queue_node then
    local qnode = node.queue_node
    local out = {}
    for _, e in ipairs(M.history.list(qnode.name)) do
      table.insert(out, make_history_node(qnode, e))
    end
    cb(nil, out)
    return
  end
  if node.kind == 'queue_templates' and node.queue_node then
    local qnode = node.queue_node
    local out = {}
    for _, t in ipairs(M.templates.list(qnode.name)) do
      table.insert(out, make_template_node(qnode, t))
    end
    cb(nil, out)
    return
  end
  if node.kind ~= 'service' then
    cb(nil, {})
    return
  end
  M.ops.list_queues(nil, function(err, data)
    if err then
      cb(err)
      return
    end
    local nodes = {}
    for _, url in ipairs((data and data.QueueUrls) or {}) do
      table.insert(nodes, make_queue_node(url))
    end
    table.sort(nodes, function(a, b)
      return a.name < b.name
    end)
    if data and data.NextToken then
      table.insert(nodes, {
        id = 'sqs::root::more::' .. data.NextToken,
        service = 'sqs',
        kind = 'load_more',
        parent_id = 'sqs::root',
        token = data.NextToken,
        label = 'Load more queues...',
        icon = icons.glyphs.more,
        icon_hl = 'AwsExplorerMore',
        hl = 'AwsExplorerMore',
        expandable = false,
      })
    end
    cb(nil, nodes)
    hydrate_queue_nodes(nodes)
  end)
end

function M.load_more(node, drawer)
  if node.kind ~= 'load_more' or not node.token then
    return
  end
  M.ops.list_queues(node.token, function(err, data)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    local existing = drawer.get_cached(node.parent_id) or {}
    local merged = {}
    for _, item in ipairs(existing) do
      if item.kind ~= 'load_more' then
        table.insert(merged, item)
      end
    end
    local added = {}
    for _, url in ipairs((data and data.QueueUrls) or {}) do
      local qn = make_queue_node(url)
      table.insert(merged, qn)
      table.insert(added, qn)
    end
    if data and data.NextToken then
      table.insert(merged, {
        id = 'sqs::root::more::' .. data.NextToken,
        service = 'sqs',
        kind = 'load_more',
        parent_id = node.parent_id,
        token = data.NextToken,
        label = 'Load more queues...',
        icon = icons.glyphs.more,
        icon_hl = 'AwsExplorerMore',
        hl = 'AwsExplorerMore',
        expandable = false,
      })
    end
    drawer.set_cached(node.parent_id, merged)
    drawer.render()
    hydrate_queue_nodes(added)
  end)
end

-------------------------------------------------------------------------------
-- In-Panel Bottom Preview (Pure JSON body for messages/history/templates)
-------------------------------------------------------------------------------

local function paint_preview(ctx, title, lines, ft)
  if not (ctx and ctx.preview) then
    return
  end
  pcall(function()
    ctx.preview:reset()
    ctx.preview:set_title(title)
    ctx.preview:set_lines(lines)
    if ft and ft ~= '' then
      ctx.preview:highlight({ ft = ft })
    end
  end)
end

function M.preview_in_pane(node, ctx)
  if not node then
    paint_preview(ctx, 'Preview', { '' })
    return
  end
  if node.kind == 'sqs_message' and node.msg then
    local lines, ft = format_body_preview(node.msg.Body)
    local title = ('Message · %s'):format(body_size_str(node.msg.Body or ''))
    paint_preview(ctx, title, lines, ft)
    return
  end
  if node.kind == 'sqs_history_item' and node.entry then
    local body = node.entry.payload and node.entry.payload.body
    local lines, ft = format_body_preview(body)
    local title = ('Sent · %s'):format(body_size_str(body))
    paint_preview(ctx, title, lines, ft)
    return
  end
  if node.kind == 'sqs_template_item' and node.tmpl then
    local body = node.tmpl.payload and node.tmpl.payload.body
    local lines, ft = format_body_preview(body)
    local title = ('%s · %s'):format(tostring(node.tmpl.name or 'Template'), body_size_str(body))
    paint_preview(ctx, title, lines, ft)
    return
  end
  if node.kind == 'queue' then
    local lines = {
      'Queue:     ' .. node.name,
      'Type:      ' .. (node.is_fifo and 'FIFO' or 'Standard'),
      'URL:       ' .. tostring(node.queue_url or ''),
      'Messages:  ' .. (node.meta ~= '' and node.meta or 'loading...'),
    }
    if node.dlq_name then
      table.insert(lines, 'DLQ:       ' .. node.dlq_name .. '  (press `g` to jump)')
    end
    table.insert(lines, '')
    table.insert(lines, 'Press `l` to expand Messages / Sent History / Templates, `s` to send, `K` for full attributes.')
    paint_preview(ctx, 'Queue: ' .. node.name, lines)
    return
  end
  if node.kind == 'queue_messages' then
    paint_preview(ctx, 'Messages', {
      'Press `l` to poll visible messages (note: increments ApproximateReceiveCount).',
      'Press `r` to re-poll, `D` to purge queue.',
    })
    return
  end
  if node.kind == 'queue_history' then
    paint_preview(ctx, 'Sent History', {
      'Chronological log of messages sent from Neovim to this queue (strictly scoped by profile + region).',
      'Press `l` to expand, `t` on an entry to copy into Templates, `D` to clear.',
    })
    return
  end
  if node.kind == 'queue_templates' then
    paint_preview(ctx, 'Templates', {
      'Permanent named payloads for this queue.',
      'Press `l` to expand, `a` to add a new template, `n` to rename, `D` to delete/clear.',
    })
    return
  end
  paint_preview(ctx, 'Preview', { '' })
end

-------------------------------------------------------------------------------
-- Actions: Send Composer, Details (K), Templates, DLQ, Metrics, CRUD
-------------------------------------------------------------------------------

local function message_to_payload(msg, is_fifo)
  local body_val = msg.Body or ''
  local ok_j, dec = pcall(vim.json.decode, body_val)
  local payload = M.default_send_payload(is_fifo)
  payload.body = (ok_j and type(dec) == 'table') and dec or body_val
  if msg.MessageAttributes and next(msg.MessageAttributes) ~= nil then
    payload.message_attributes = msg.MessageAttributes
  end
  return payload
end

local function format_message_details(msg)
  local attrs = msg.Attributes or {}
  local sent_ms = tonumber(attrs.SentTimestamp)
  local sent_str = sent_ms and os.date('%Y-%m-%d %H:%M:%S', math.floor(sent_ms / 1000)) or 'unknown'
  local body = msg.Body or ''
  local lines = {
    'MessageId:      ' .. tostring(msg.MessageId or ''),
    'Sent:           ' .. sent_str,
    'ReceiveCount:   ' .. tostring(attrs.ApproximateReceiveCount or '1'),
    'Size:           ' .. body_size_str(body),
    'MD5OfBody:      ' .. tostring(msg.MD5OfBody or ''),
  }
  local first_ms = tonumber(attrs.ApproximateFirstReceiveTimestamp)
  if first_ms and first_ms ~= sent_ms then
    table.insert(lines, 'FirstReceived:  ' .. os.date('%Y-%m-%d %H:%M:%S', math.floor(first_ms / 1000)))
  end
  if attrs.SenderId and attrs.SenderId ~= '' then
    table.insert(lines, 'SenderId:       ' .. tostring(attrs.SenderId))
  end
  if attrs.MessageGroupId then
    table.insert(lines, 'GroupId:        ' .. tostring(attrs.MessageGroupId))
  end
  if attrs.MessageDeduplicationId then
    table.insert(lines, 'DedupId:        ' .. tostring(attrs.MessageDeduplicationId))
  end
  if msg.MessageAttributes and next(msg.MessageAttributes) ~= nil then
    table.insert(lines, '')
    table.insert(lines, 'MessageAttributes:')
    vim.list_extend(lines, pretty_json(msg.MessageAttributes))
  end
  return lines
end

local function format_payload_details(header_lines, payload)
  local p = payload or {}
  local lines = vim.deepcopy(header_lines)
  table.insert(lines, 'Size:      ' .. body_size_str(p.body))
  if tonumber(p.delay_seconds) and tonumber(p.delay_seconds) > 0 then
    table.insert(lines, 'Delay:     ' .. tostring(p.delay_seconds) .. 's')
  end
  if p.message_group_id and p.message_group_id ~= '' then
    table.insert(lines, 'GroupId:   ' .. tostring(p.message_group_id))
  end
  if p.message_deduplication_id and p.message_deduplication_id ~= '' then
    table.insert(lines, 'DedupId:   ' .. tostring(p.message_deduplication_id))
  end
  if type(p.message_attributes) == 'table' and next(p.message_attributes) ~= nil then
    table.insert(lines, '')
    table.insert(lines, 'MessageAttributes:')
    vim.list_extend(lines, pretty_json(p.message_attributes))
  end
  return lines
end

local function open_send_composer(qnode, drawer, initial_payload)
  if not ensure_writable() then
    return
  end
  local payload = initial_payload
    or (M.history.latest(qnode.name) and M.history.latest(qnode.name).payload)
    or M.default_send_payload(qnode.is_fifo)

  buffer_editor.open({
    name = ('aws://sqs/send/%s.json'):format(qnode.name),
    filetype = 'json',
    lines = pretty_json(payload),
    title = 'AWS Explorer (SQS)',
    hint = ('SQS Send -> %s  (:w to send · q to close)'):format(qnode.name),
    on_save = function(content, done)
      if not ensure_writable() then
        done(false)
        return
      end
      local parsed, perr = M.parse_send_payload(content, qnode.is_fifo)
      if not parsed then
        done(false, perr)
        return
      end
      M.ops.send_message(qnode.queue_url, parsed, function(err, data)
        if err then
          done(false, err.message)
          return
        end
        M.history.record(qnode.name, parsed.raw, nil, data and data.MessageId or nil)
        notify(('Sent message %s -> %s'):format(tostring(data and data.MessageId or ''), qnode.name))
        refresh_queue_tree(qnode, drawer)
        if drawer then
          drawer.refresh_node_id('sqs::root')
        end
        done(true)
      end)
    end,
  })
end

local function open_new_template_editor(qnode, drawer)
  vim.ui.input({ prompt = 'New template name: ' }, function(val)
    if not val or vim.trim(val) == '' then
      return
    end
    local name = vim.trim(val)
    buffer_editor.open({
      name = ('aws://sqs/template/%s/%s.json'):format(qnode.name, name),
      filetype = 'json',
      lines = pretty_json(M.default_send_payload(qnode.is_fifo)),
      title = 'AWS Explorer (SQS)',
      hint = ('SQS Template "%s" -> %s  (:w to save · q to close)'):format(name, qnode.name),
      close_on_save = true,
      on_save = function(content, done)
        local parsed, perr = M.parse_send_payload(content, qnode.is_fifo)
        if not parsed then
          done(false, perr)
          return
        end
        M.templates.save(qnode.name, name, parsed.raw)
        notify('Saved template: ' .. name)
        refresh_queue_tree(qnode, drawer)
        done(true)
      end,
    })
  end)
end

function M.open(node, drawer)
  if node.kind == 'sqs_message' and node.queue_node and node.msg then
    open_send_composer(node.queue_node, drawer, message_to_payload(node.msg, node.queue_node.is_fifo))
  elseif node.kind == 'sqs_history_item' and node.queue_node and node.entry then
    open_send_composer(node.queue_node, drawer, node.entry.payload)
  elseif node.kind == 'sqs_template_item' and node.queue_node and node.tmpl then
    open_send_composer(node.queue_node, drawer, node.tmpl.payload)
  end
end

function M.send_message(node, drawer)
  if node.kind == 'sqs_message' or node.kind == 'sqs_history_item' or node.kind == 'sqs_template_item' then
    M.open(node, drawer)
    return
  end
  local qnode = resolve_queue_node(node)
  if qnode then
    open_send_composer(qnode, drawer, nil)
  end
end

function M.save_template(node, drawer)
  local qnode = resolve_queue_node(node)
  if not qnode then
    return
  end
  local payload
  if node.kind == 'sqs_message' and node.msg then
    payload = message_to_payload(node.msg, qnode.is_fifo)
  elseif node.kind == 'sqs_history_item' and node.entry then
    payload = node.entry.payload
  else
    notify('Select a message or sent history entry to save as template', vim.log.levels.INFO)
    return
  end
  vim.ui.input({ prompt = 'Save as template name: ' }, function(val)
    if val and vim.trim(val) ~= '' then
      local name = vim.trim(val)
      M.templates.save(qnode.name, name, payload)
      notify('Saved template: ' .. name)
      refresh_queue_tree(qnode, drawer)
    end
  end)
end

function M.rename_template(node, drawer)
  if not (node and node.kind == 'sqs_template_item' and node.queue_node and node.tmpl) then
    return
  end
  local qnode = node.queue_node
  vim.ui.input({ prompt = 'Rename template: ', default = node.tmpl.name or '' }, function(val)
    if val and vim.trim(val) ~= '' then
      M.templates.rename(qnode.name, node.tmpl.id, vim.trim(val))
      notify('Renamed template: ' .. vim.trim(val))
      refresh_queue_tree(qnode, drawer)
    end
  end)
end

function M.inspect(node)
  if not node then
    return
  end
  if node.kind == 'sqs_message' and node.msg then
    popup.show('SQS Message Details', format_message_details(node.msg))
    return
  end
  if node.kind == 'sqs_history_item' and node.entry then
    local hdr = { 'Sent:      ' .. tostring(node.entry.ts or 'unknown') }
    if node.entry.message_id and node.entry.message_id ~= '' then
      table.insert(hdr, 'MessageId: ' .. node.entry.message_id)
    end
    popup.show('SQS Sent Details', format_payload_details(hdr, node.entry.payload))
    return
  end
  if node.kind == 'sqs_template_item' and node.tmpl then
    local hdr = { 'Template:  ' .. tostring(node.tmpl.name or 'unnamed') }
    if node.tmpl.ts and node.tmpl.ts ~= '' then
      table.insert(hdr, 'Updated:   ' .. node.tmpl.ts)
    end
    popup.show('SQS Template Details', format_payload_details(hdr, node.tmpl.payload))
    return
  end
  local qnode = resolve_queue_node(node)
  if not qnode then
    return
  end
  M.ops.get_attributes(qnode.queue_url, { 'All' }, function(err, data)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    local attrs = (data and data.Attributes) or {}
    local lines = {
      'Queue:          ' .. qnode.name,
      'URL:            ' .. qnode.queue_url,
      'ARN:            ' .. tostring(attrs.QueueArn or 'unknown'),
      'Type:           ' .. (qnode.is_fifo and 'FIFO' or 'Standard'),
      'Visible:        ' .. tostring(attrs.ApproximateNumberOfMessages or '0'),
      'In-Flight:      ' .. tostring(attrs.ApproximateNumberOfMessagesNotVisible or '0'),
      'Delayed:        ' .. tostring(attrs.ApproximateNumberOfMessagesDelayed or '0'),
      'VisibilityTO:   ' .. tostring(attrs.VisibilityTimeout or '') .. 's',
      'Retention:      ' .. tostring(attrs.MessageRetentionPeriod or '') .. 's',
      'MaxMsgSize:     ' .. icons.format_bytes(tonumber(attrs.MaximumMessageSize)),
      'ReceiveWait:    ' .. tostring(attrs.ReceiveMessageWaitTimeSeconds or '0') .. 's',
    }
    if attrs.KmsMasterKeyId then
      table.insert(lines, 'KMS Key:        ' .. tostring(attrs.KmsMasterKeyId))
    end
    if attrs.RedrivePolicy then
      table.insert(lines, '')
      table.insert(lines, '--- RedrivePolicy ---')
      local ok_j, dec = pcall(vim.json.decode, attrs.RedrivePolicy)
      vim.list_extend(lines, ok_j and pretty_json(dec) or { attrs.RedrivePolicy })
    end
    M.ops.list_tags(qnode.queue_url, function(terr, tdata)
      if not terr and tdata and tdata.Tags and next(tdata.Tags) ~= nil then
        table.insert(lines, '')
        table.insert(lines, '--- Tags ---')
        for k, v in pairs(tdata.Tags) do
          table.insert(lines, ('%s = %s'):format(k, tostring(v)))
        end
      end
      popup.show('SQS Queue: ' .. qnode.name, lines)
    end)
  end)
end

function M.metrics(node)
  local qnode = resolve_queue_node(node)
  if not qnode then
    return
  end
  local dims = { { Name = 'QueueName', Value = qnode.name } }
  metrics_ui.open({
    title = 'SQS Metrics · ' .. qnode.name,
    series = {
      { id = 'visible', label = 'Messages Visible', namespace = 'AWS/SQS', metric = 'ApproximateNumberOfMessagesVisible', dimensions = dims, stat = 'Average' },
      { id = 'inflight', label = 'Messages In-Flight', namespace = 'AWS/SQS', metric = 'ApproximateNumberOfMessagesNotVisible', dimensions = dims, stat = 'Average' },
      { id = 'age', label = 'Oldest Message Age', namespace = 'AWS/SQS', metric = 'ApproximateAgeOfOldestMessage', dimensions = dims, stat = 'Maximum', unit = 's' },
      { id = 'sent', label = 'Messages Sent', namespace = 'AWS/SQS', metric = 'NumberOfMessagesSent', dimensions = dims, stat = 'Sum' },
      { id = 'deleted', label = 'Messages Deleted', namespace = 'AWS/SQS', metric = 'NumberOfMessagesDeleted', dimensions = dims, stat = 'Sum' },
    },
  })
end

function M.jump_dlq(node, drawer)
  local qnode = resolve_queue_node(node)
  if not qnode then
    return
  end
  if not qnode.dlq_name then
    notify(('%s has no RedrivePolicy DLQ configured'):format(qnode.name), vim.log.levels.INFO)
    return
  end
  drawer.render(nil, 'sqs::queue::' .. qnode.dlq_name)
  notify('Jumped to DLQ: ' .. qnode.dlq_name)
end

function M.redrive(node, drawer)
  local qnode = resolve_queue_node(node)
  if not qnode or not ensure_writable() then
    return
  end
  local function run_with_arn(arn)
    M.ops.list_move_tasks(arn, function(lerr, ldata)
      if not lerr and ldata and ldata.Results and #ldata.Results > 0 then
        local top = ldata.Results[1]
        if top.Status == 'RUNNING' then
          notify(('Redrive RUNNING: moved %s / %s'):format(
            tostring(top.ApproximateNumberOfMessagesMoved or 0),
            tostring(top.ApproximateNumberOfMessagesToMove or '?')
          ))
          return
        end
      end
      vim.ui.input({ prompt = ('Redrive %s -> destination ARN (blank = source queue): '):format(qnode.name) }, function(dest)
        if dest == nil then
          return
        end
        M.ops.start_move_task(arn, vim.trim(dest), function(serr, sdata)
          if serr then
            notify(serr.message, vim.log.levels.ERROR)
            return
          end
          notify('Started DLQ redrive task: ' .. tostring(sdata and sdata.TaskHandle or 'ok'))
          if drawer then
            drawer.refresh_node_id('sqs::root')
          end
        end)
      end)
    end)
  end
  if qnode.arn then
    run_with_arn(qnode.arn)
  else
    M.ops.get_attributes(qnode.queue_url, { 'QueueArn' }, function(err, data)
      if err or not (data and data.Attributes and data.Attributes.QueueArn) then
        notify(err and err.message or 'Failed to resolve QueueArn', vim.log.levels.ERROR)
        return
      end
      qnode.arn = data.Attributes.QueueArn
      run_with_arn(qnode.arn)
    end)
  end
end

function M.purge(qnode, drawer, picker)
  if not qnode or not ensure_writable() then
    return
  end
  inline_input.open({
    prompt = ('Type "%s" to PURGE all messages'):format(qnode.name),
    default = '',
    win = drawer.list_win(picker),
    on_confirm = function(val)
      if vim.trim(val) ~= qnode.name then
        notify('Purge cancelled (queue name did not match)', vim.log.levels.WARN)
        return
      end
      M.ops.purge_queue(qnode.queue_url, function(err)
        if err then
          notify(err.message, vim.log.levels.ERROR)
          return
        end
        notify('Purged queue: ' .. qnode.name)
        drawer.refresh_node_id('sqs::root')
        drawer.refresh_node_id(qnode.id .. '::messages')
      end)
    end,
  })
end

function M.create(node, drawer, picker)
  if node and (node.kind == 'queue_templates' or node.kind == 'sqs_template_item') and node.queue_node then
    open_new_template_editor(node.queue_node, drawer)
    return
  end
  if not ensure_writable() then
    return
  end
  inline_input.open({
    prompt = 'New SQS queue name (end with .fifo for FIFO)',
    default = '',
    win = drawer.list_win(picker),
    on_confirm = function(val)
      local name = vim.trim(val)
      if name == '' then
        return
      end
      M.ops.create_queue(name, function(err)
        if err then
          notify(err.message, vim.log.levels.ERROR)
          return
        end
        notify('Created queue: ' .. name)
        drawer.refresh_node_id('sqs::root')
      end)
    end,
  })
end

function M.delete(node, drawer, picker)
  if not node then
    return
  end
  if node.kind == 'sqs_message' and node.queue_node and node.msg and node.msg.ReceiptHandle then
    if not ensure_writable() then
      return
    end
    local qnode = node.queue_node
    M.ops.delete_message(qnode.queue_url, node.msg.ReceiptHandle, function(err)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      notify('Deleted message ' .. tostring(node.msg.MessageId or ''))
      drawer.refresh_node_id(qnode.id .. '::messages')
      drawer.refresh_node_id('sqs::root')
    end)
    return
  end
  if node.kind == 'sqs_history_item' and node.queue_node and node.entry then
    M.history.remove(node.queue_node.name, node.entry.id)
    notify('Removed history entry')
    refresh_queue_tree(node.queue_node, drawer)
    return
  end
  if node.kind == 'sqs_template_item' and node.queue_node and node.tmpl then
    M.templates.remove(node.queue_node.name, node.tmpl.id)
    notify('Deleted template: ' .. tostring(node.tmpl.name or ''))
    refresh_queue_tree(node.queue_node, drawer)
    return
  end
  if node.kind == 'queue_messages' and node.queue_node then
    M.purge(node.queue_node, drawer, picker)
    return
  end
  if node.kind == 'queue_history' and node.queue_node then
    local qnode = node.queue_node
    vim.ui.select({ 'Cancel', 'Clear Sent History for ' .. qnode.name }, { prompt = 'Clear SQS sent history?' }, function(choice)
      if not choice or choice == 'Cancel' then
        return
      end
      M.history.clear(qnode.name)
      notify('Cleared sent history: ' .. qnode.name)
      refresh_queue_tree(qnode, drawer)
    end)
    return
  end
  if node.kind == 'queue_templates' and node.queue_node then
    local qnode = node.queue_node
    vim.ui.select({ 'Cancel', 'Clear Templates for ' .. qnode.name }, { prompt = 'Clear all SQS templates?' }, function(choice)
      if not choice or choice == 'Cancel' then
        return
      end
      M.templates.clear(qnode.name)
      notify('Cleared templates: ' .. qnode.name)
      refresh_queue_tree(qnode, drawer)
    end)
    return
  end
  if node.kind ~= 'queue' or not ensure_writable() then
    return
  end
  vim.ui.select({ 'Cancel', 'Delete ' .. node.name }, { prompt = 'Delete SQS queue?' }, function(choice)
    if not choice or choice == 'Cancel' then
      return
    end
    M.ops.delete_queue(node.queue_url, function(err)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      notify('Deleted queue: ' .. node.name)
      drawer.refresh_node_id('sqs::root')
    end)
  end)
end

function M.yank_uri(node)
  if node.kind == 'sqs_message' and node.msg then
    yank(node.msg.Body or '', 'message body')
    return
  end
  if node.kind == 'sqs_history_item' and node.entry then
    local lines = format_body_preview(node.entry.payload and node.entry.payload.body)
    yank(table.concat(lines, '\n'), 'message body')
    return
  end
  if node.kind == 'sqs_template_item' and node.tmpl then
    local lines = format_body_preview(node.tmpl.payload and node.tmpl.payload.body)
    yank(table.concat(lines, '\n'), 'template body')
    return
  end
  local qnode = resolve_queue_node(node)
  if qnode and qnode.queue_url then
    yank(qnode.queue_url, 'Queue URL')
  end
end

function M.yank_arn(node)
  local qnode = resolve_queue_node(node)
  if not qnode then
    return
  end
  if qnode.arn then
    yank(qnode.arn, 'Queue ARN')
    return
  end
  M.ops.get_attributes(qnode.queue_url, { 'QueueArn' }, function(err, data)
    if err or not (data and data.Attributes and data.Attributes.QueueArn) then
      notify(err and err.message or 'Failed to resolve Queue ARN', vim.log.levels.ERROR)
      return
    end
    qnode.arn = data.Attributes.QueueArn
    yank(qnode.arn, 'Queue ARN')
  end)
end

return M
