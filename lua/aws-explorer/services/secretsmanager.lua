local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')
local icons = require('aws-explorer.ui.icons')
local popup = require('aws-explorer.ui.popup')
local inline_input = require('aws-explorer.ui.inline_input')
local buffer_editor = require('aws-explorer.ui.buffer_editor')

local M = {
  id = 'secretsmanager',
  name = 'Secrets Manager',
  keymaps = {
    { key = 'c', desc = 'Copy raw secret value (auto-clears)', fn = 'copy_value' },
    { key = 'C', desc = 'Copy single JSON key value', fn = 'copy_json_key' },
    { key = 'E', desc = 'Edit secret settings (desc / KMS / tags)', fn = 'edit_settings', mutating = true },
    { key = 'v', desc = 'Version history & diff', fn = 'versions' },
    { key = 'o', desc = 'Trigger secret rotation', fn = 'rotate', mutating = true },
    { key = 'u', desc = 'Restore pending-deletion secret', fn = 'restore', mutating = true },
  },
  default_sort = { id = 'last_changed', desc = true },
  default_preview = true,
}

-- Memory-only secret value cache & progressive reveal state (never written to disk)
local value_cache = {}
local reveal_mode = {} -- [node.id] = 'masked' | 'unmasked'
local last_preview_id = nil
local clipboard_timer = nil

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = 'AWS Explorer (Secrets)' })
end

local function ensure_writable()
  if state.context().read_only then
    notify('Active profile is read-only (󰌾). Mutation blocked.', vim.log.levels.WARN)
    return false
  end
  return true
end

local function yank_plain(text, label)
  vim.fn.setreg('+', text)
  vim.fn.setreg('"', text)
  notify(('Yanked %s: %s'):format(label, text))
end

local function yank_sensitive(text, label)
  vim.fn.setreg('+', text)
  vim.fn.setreg('"', text)
  local clear_secs = (config.get().secretsmanager and config.get().secretsmanager.clipboard_clear_secs)
  if clear_secs == nil then
    clear_secs = 30
  end
  if clipboard_timer then
    pcall(clipboard_timer.stop, clipboard_timer)
    pcall(clipboard_timer.close, clipboard_timer)
    clipboard_timer = nil
  end
  if clear_secs > 0 then
    notify(('Copied %s (auto-clears in %ds)'):format(label, clear_secs))
    clipboard_timer = vim.uv.new_timer()
    clipboard_timer:start(clear_secs * 1000, 0, vim.schedule_wrap(function()
      if clipboard_timer then
        pcall(clipboard_timer.stop, clipboard_timer)
        pcall(clipboard_timer.close, clipboard_timer)
        clipboard_timer = nil
      end
      if vim.fn.getreg('+') == text then
        vim.fn.setreg('+', '')
      end
      if vim.fn.getreg('"') == text then
        vim.fn.setreg('"', '')
      end
    end))
  else
    notify('Copied ' .. label)
  end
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

-------------------------------------------------------------------------------
-- Pure Formatters, Masking & Virtual `/` Tree Builder
-------------------------------------------------------------------------------

---@param iso? string|number
---@return string
function M.format_iso_timestamp(iso)
  if type(iso) == 'number' then
    return os.date('%Y-%m-%d %H:%M:%S', math.floor(iso))
  end
  if type(iso) ~= 'string' or iso == '' then
    return '—'
  end
  local date, time = iso:match('^(%d%d%d%d%-%d%d%-%d%d)[T ](%d%d:%d%d:%d%d)')
  if date and time then
    return date .. ' ' .. time
  end
  return iso:sub(1, 19)
end

---@param secret table
---@return string
function M.format_rotation(secret)
  if not secret or not secret.RotationEnabled then
    return 'Off'
  end
  local days = secret.RotationRules and secret.RotationRules.AutomaticallyAfterDays
  if days then
    return tostring(days) .. 'd ⟳'
  end
  return 'On ⟳'
end

---@param secret table
---@return string text
---@return string hl
function M.format_status(secret)
  if secret and secret.DeletedDate then
    return 'Deleted', 'DiagnosticWarn'
  end
  return 'Active', 'AwsExplorerMeta'
end

--- Recursively mask leaf values in a decoded JSON table while preserving all keys.
---@param val any
---@return any
function M.mask_json_value(val)
  if type(val) ~= 'table' then
    return '••••••••'
  end
  if vim.islist(val) then
    local out = {}
    for i, item in ipairs(val) do
      out[i] = M.mask_json_value(item)
    end
    return out
  end
  local out = {}
  for k, v in pairs(val) do
    out[k] = M.mask_json_value(v)
  end
  return out
end

---@param raw string
---@return { lines: string[], ft: string, is_json: boolean }
function M.mask_secret_string(raw)
  local str = tostring(raw or '')
  local ok, decoded = pcall(vim.json.decode, str)
  if ok and type(decoded) == 'table' then
    local masked = M.mask_json_value(decoded)
    return {
      lines = pretty_json(masked),
      ft = 'json',
      is_json = true,
    }
  end
  return {
    lines = { ('•••••••••••••••• (%d chars)'):format(#str) },
    ft = 'text',
    is_json = false,
  }
end

---@param raw string
---@return string[] lines
---@return string ft
local function format_unmasked_secret(raw)
  local str = tostring(raw or '')
  local ok, decoded = pcall(vim.json.decode, str)
  if ok and type(decoded) == 'table' then
    return pretty_json(decoded), 'json'
  end
  return vim.split(str:gsub('\r\n', '\n'), '\n', { plain = true }), 'text'
end

local function make_secret_node(secret, display_name)
  local full_name = secret.Name or ''
  local status_text, status_hl = M.format_status(secret)
  local changed = secret.LastChangedDate or secret.CreatedDate
  return {
    id = 'sm::secret::' .. full_name,
    service = 'secretsmanager',
    kind = 'secret',
    name = full_name,
    label = display_name or full_name,
    arn = secret.ARN,
    description = secret.Description,
    kms_key_id = secret.KmsKeyId,
    last_changed = M.format_iso_timestamp(changed),
    last_changed_raw = tostring(changed or ''),
    last_accessed = M.format_iso_timestamp(secret.LastAccessedDate),
    rotation = M.format_rotation(secret),
    status = status_text,
    status_hl = status_hl,
    deleted_date = secret.DeletedDate,
    tags = secret.Tags,
    secret_raw = secret,
    icon = icons.glyphs.secret,
    icon_hl = secret.DeletedDate and 'DiagnosticWarn' or 'AwsExplorerIconConfig',
    hl = secret.DeletedDate and 'Comment' or 'AwsExplorerFile',
    expandable = false,
  }
end

--- Build a hierarchical tree of virtual `/` folders + leaf secret nodes.
---@param secrets table[]
---@return table[]
function M.build_secret_tree(secrets)
  local root_children = {}
  local folders = {}

  local function get_or_create_folder(parent_list, full_prefix, part_name)
    if folders[full_prefix] then
      return folders[full_prefix]
    end
    local fnode = {
      id = 'sm::folder::' .. full_prefix,
      service = 'secretsmanager',
      kind = 'secret_folder',
      name = part_name,
      label = part_name .. '/',
      prefix = full_prefix,
      children = {},
      icon = icons.glyphs.folder_closed,
      icon_hl = 'AwsExplorerFolder',
      hl = 'AwsExplorerFolder',
      expandable = true,
    }
    folders[full_prefix] = fnode
    table.insert(parent_list, fnode)
    return fnode
  end

  for _, s in ipairs(secrets or {}) do
    local full = s.Name or ''
    local parts = vim.split(full, '/', { plain = true, trimempty = true })
    if #parts <= 1 then
      table.insert(root_children, make_secret_node(s, full))
    else
      local cur_list = root_children
      local acc = ''
      for i = 1, #parts - 1 do
        acc = acc .. parts[i] .. '/'
        local f = get_or_create_folder(cur_list, acc, parts[i])
        cur_list = f.children
      end
      table.insert(cur_list, make_secret_node(s, parts[#parts]))
    end
  end

  return root_children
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
    id = 'last_changed',
    label = 'Last Changed',
    width = 19,
    default_desc = true,
    sort_key = function(node)
      return node.last_changed_raw or ''
    end,
    format = function(node)
      if node.kind == 'secret' then
        return node.last_changed or '—', 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
  {
    id = 'rotation',
    label = 'Rotation',
    width = 9,
    sort_key = function(node)
      return node.rotation or ''
    end,
    format = function(node)
      if node.kind == 'secret' then
        local hl = (node.rotation and node.rotation ~= 'Off') and 'DiagnosticOk' or 'Comment'
        return node.rotation or 'Off', hl
      end
      return '—', 'Comment'
    end,
  },
  {
    id = 'status',
    label = 'Status',
    width = 8,
    sort_key = function(node)
      return node.status or ''
    end,
    format = function(node)
      if node.kind == 'secret' then
        return node.status or 'Active', node.status_hl or 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
}

function M.pin_top(node)
  if node.kind == 'secret_folder' then
    return 1
  elseif node.kind == 'secret' then
    return 2
  end
  return 3
end

function M.clear_preview_cache()
  value_cache = {}
  reveal_mode = {}
  last_preview_id = nil
end

-------------------------------------------------------------------------------
-- Root Node, Programmatic Ops & Tree Fetching
-------------------------------------------------------------------------------

function M.root_node()
  return {
    id = 'sm::root',
    service = 'secretsmanager',
    kind = 'service',
    name = 'Secrets Manager',
    label = 'Secrets Manager',
    icon = icons.glyphs.secrets,
    icon_hl = 'AwsExplorerService',
    hl = 'AwsExplorerService',
    expandable = true,
  }
end

M.ops = {}

function M.ops.list_secrets(token, cb)
  local args = { 'secretsmanager', 'list-secrets', '--max-results', '100' }
  local include_del = config.get().secretsmanager and config.get().secretsmanager.include_deleted
  if include_del ~= false then
    table.insert(args, '--include-planned-deletion')
  end
  if token and token ~= '' then
    vim.list_extend(args, { '--next-token', token })
  end
  cli.run(args, cb)
end

function M.ops.get_secret_value(secret_id, version_id, cb)
  if type(version_id) == 'function' then
    cb = version_id
    version_id = nil
  end
  local args = { 'secretsmanager', 'get-secret-value', '--secret-id', secret_id }
  if version_id and version_id ~= '' then
    vim.list_extend(args, { '--version-id', version_id })
  end
  cli.run(args, cb)
end

function M.ops.describe_secret(secret_id, cb)
  cli.run({ 'secretsmanager', 'describe-secret', '--secret-id', secret_id }, cb)
end

function M.ops.create_secret(name, secret_string, description, cb)
  local args = { 'secretsmanager', 'create-secret', '--name', name, '--secret-string', secret_string }
  if description and description ~= '' then
    vim.list_extend(args, { '--description', description })
  end
  cli.run(args, cb)
end

function M.ops.put_secret_value(secret_id, secret_string, cb)
  cli.run({ 'secretsmanager', 'put-secret-value', '--secret-id', secret_id, '--secret-string', secret_string }, cb)
end

function M.ops.update_secret(secret_id, opts, cb)
  local args = { 'secretsmanager', 'update-secret', '--secret-id', secret_id }
  if opts.description ~= nil then
    vim.list_extend(args, { '--description', opts.description })
  end
  if opts.kms_key_id and opts.kms_key_id ~= '' then
    vim.list_extend(args, { '--kms-key-id', opts.kms_key_id })
  end
  cli.run(args, cb)
end

function M.ops.tag_resource(secret_id, key, value, cb)
  local tags = vim.json.encode({ { Key = key, Value = value } })
  cli.run({ 'secretsmanager', 'tag-resource', '--secret-id', secret_id, '--tags', tags }, cb)
end

function M.ops.untag_resource(secret_id, keys, cb)
  local args = { 'secretsmanager', 'untag-resource', '--secret-id', secret_id, '--tag-keys' }
  vim.list_extend(args, keys)
  cli.run(args, cb)
end

function M.ops.delete_secret(secret_id, opts, cb)
  opts = opts or {}
  local args = { 'secretsmanager', 'delete-secret', '--secret-id', secret_id }
  if opts.force then
    table.insert(args, '--force-delete-without-recovery')
  else
    vim.list_extend(args, { '--recovery-window-in-days', tostring(opts.recovery_days or 7) })
  end
  cli.run(args, cb)
end

function M.ops.restore_secret(secret_id, cb)
  cli.run({ 'secretsmanager', 'restore-secret', '--secret-id', secret_id }, cb)
end

function M.ops.rotate_secret(secret_id, cb)
  cli.run({ 'secretsmanager', 'rotate-secret', '--secret-id', secret_id }, cb)
end

function M.ops.list_versions(secret_id, cb)
  cli.run({ 'secretsmanager', 'list-secret-version-ids', '--secret-id', secret_id, '--include-deprecated' }, cb)
end

local function fetch_all_secrets(acc, token, cb)
  M.ops.list_secrets(token, function(err, data)
    if err then
      cb(err)
      return
    end
    for _, s in ipairs((data and data.SecretList) or {}) do
      table.insert(acc, s)
    end
    if data and data.NextToken and #acc < 500 then
      fetch_all_secrets(acc, data.NextToken, cb)
    else
      cb(nil, acc)
    end
  end)
end

function M.fetch_children(node, cb)
  if node.kind == 'secret_folder' then
    cb(nil, node.children or {})
    return
  end
  if node.kind ~= 'service' then
    cb(nil, {})
    return
  end
  fetch_all_secrets({}, nil, function(err, all)
    if err then
      cb(err)
      return
    end
    cb(nil, M.build_secret_tree(all))
  end)
end

-------------------------------------------------------------------------------
-- CloudTrail-Safe Bottom Preview + Progressive `l` Reveal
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

local function metadata_lines(node)
  local lines = {
    'Secret:        ' .. node.name,
    'Status:        ' .. tostring(node.status or 'Active'),
    'Last Changed:  ' .. tostring(node.last_changed or '—'),
    'Last Accessed: ' .. tostring(node.last_accessed or '—'),
    'Rotation:      ' .. tostring(node.rotation or 'Off'),
  }
  if node.description and node.description ~= '' then
    table.insert(lines, 'Description:   ' .. node.description)
  end
  if node.kms_key_id and node.kms_key_id ~= '' then
    table.insert(lines, 'KMS Key:       ' .. node.kms_key_id)
  end
  if node.arn and node.arn ~= '' then
    table.insert(lines, 'ARN:           ' .. node.arn)
  end
  if node.tags and #node.tags > 0 then
    table.insert(lines, '')
    table.insert(lines, 'Tags:')
    for _, t in ipairs(node.tags) do
      table.insert(lines, ('  %s = %s'):format(tostring(t.Key), tostring(t.Value)))
    end
  end
  table.insert(lines, '')
  table.insert(lines, 'Press `l` to fetch & preview (masked keys first; `l` again to unmask).')
  table.insert(lines, 'Press `c` to copy raw value, `C` to copy a JSON key, `e` to edit value, `E` for settings.')
  return lines
end

function M.preview_in_pane(node, ctx)
  if not node then
    paint_preview(ctx, 'Preview', { '' })
    return
  end

  -- Auto-re-mask any previously unmasked secret when moving to another row
  if last_preview_id and last_preview_id ~= node.id and reveal_mode[last_preview_id] == 'unmasked' then
    reveal_mode[last_preview_id] = 'masked'
  end
  last_preview_id = node.id

  if node.kind == 'secret_folder' then
    paint_preview(ctx, 'Folder: ' .. node.prefix, {
      'Prefix:  ' .. node.prefix,
      'Items:   ' .. tostring(#(node.children or {})),
      '',
      'Press `l` to expand, `a` to create a new secret under this prefix.',
    })
    return
  end

  if node.kind ~= 'secret' then
    paint_preview(ctx, 'Preview', { '' })
    return
  end

  local mode = reveal_mode[node.id]
  local cached = value_cache[node.id]
  if not mode or not cached then
    paint_preview(ctx, node.label .. ' · metadata (CloudTrail-safe)', metadata_lines(node))
    return
  end

  if mode == 'masked' then
    local m = M.mask_secret_string(cached)
    paint_preview(ctx, node.label .. ' · MASKED (l:unmask)', m.lines, m.ft)
  else
    local lines, ft = format_unmasked_secret(cached)
    paint_preview(ctx, node.label .. ' · UNMASKED (h:mask)', lines, ft)
  end
end

local function fetch_secret_cached(node, cb)
  if value_cache[node.id] ~= nil then
    cb(nil, value_cache[node.id])
    return
  end
  M.ops.get_secret_value(node.name, function(err, data)
    if err then
      cb(err)
      return
    end
    local val = data and (data.SecretString or (data.SecretBinary and '<binary secret>')) or ''
    value_cache[node.id] = val
    cb(nil, val)
  end)
end

local function force_redraw_preview(picker)
  if not (picker and picker.preview and picker.preview.show) then
    return
  end
  pcall(function()
    if picker.layout and picker.layout:is_hidden('preview') then
      picker:toggle('preview')
    end
    picker.preview:show(picker, { force = true })
    if picker.update_titles then
      picker:update_titles()
    end
  end)
end

--- Progressive `l` zoom-in on a secret: metadata -> masked JSON -> unmasked.
function M.open(node, _, picker)
  if node.kind ~= 'secret' then
    return
  end
  local cur = reveal_mode[node.id]
  if cur == 'masked' and value_cache[node.id] ~= nil then
    reveal_mode[node.id] = 'unmasked'
    force_redraw_preview(picker)
    return
  end
  if cur == 'unmasked' then
    reveal_mode[node.id] = 'masked'
    force_redraw_preview(picker)
    return
  end

  notify('Fetching secret value...')
  fetch_secret_cached(node, function(err)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    reveal_mode[node.id] = 'masked'
    force_redraw_preview(picker)
  end)
end

--- Hook for `h` in drawer.lua: re-mask an unmasked secret before stepping out.
function M.on_collapse(node, _, picker)
  if node and node.kind == 'secret' and reveal_mode[node.id] == 'unmasked' then
    reveal_mode[node.id] = 'masked'
    force_redraw_preview(picker)
    return true
  end
  return false
end

-------------------------------------------------------------------------------
-- Actions: Copy, Copy JSON Key, Edit Value, Edit Settings, Versions, CRUD
-------------------------------------------------------------------------------

function M.copy_value(node)
  if node.kind ~= 'secret' then
    return
  end
  fetch_secret_cached(node, function(err, val)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    yank_sensitive(val, node.label)
  end)
end

function M.copy_json_key(node)
  if node.kind ~= 'secret' then
    return
  end
  fetch_secret_cached(node, function(err, val)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    local ok, decoded = pcall(vim.json.decode, val)
    if not ok or type(decoded) ~= 'table' or vim.islist(decoded) then
      notify('Secret is not a JSON object — use `c` to copy raw value', vim.log.levels.WARN)
      return
    end
    local keys = vim.tbl_keys(decoded)
    table.sort(keys)
    if #keys == 0 then
      notify('JSON secret has no keys', vim.log.levels.WARN)
      return
    end
    vim.ui.select(keys, { prompt = 'Copy JSON key from ' .. node.label }, function(key)
      if not key then
        return
      end
      local v = decoded[key]
      local out = type(v) == 'table' and vim.json.encode(v) or tostring(v)
      yank_sensitive(out, node.label .. '.' .. key)
    end)
  end)
end

function M.edit(node, drawer)
  if node.kind ~= 'secret' or not ensure_writable() then
    return
  end
  fetch_secret_cached(node, function(err, val)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    local lines, ft = format_unmasked_secret(val)
    buffer_editor.open({
      name = 'aws://secrets/' .. node.name,
      filetype = ft,
      lines = lines,
      sensitive = true,
      title = 'AWS Explorer (Secrets)',
      hint = ('Edit Secret: %s  (:w to save · q to close)'):format(node.name),
      on_save = function(content, done)
        if not ensure_writable() then
          done(false)
          return
        end
        M.ops.put_secret_value(node.name, content, function(perr)
          if perr then
            done(false, perr.message)
            return
          end
          value_cache[node.id] = content
          notify('Updated secret: ' .. node.name)
          if drawer then
            drawer.refresh_node_id('sm::root')
          end
          done(true)
        end)
      end,
    })
  end)
end

function M.edit_settings(node, drawer)
  if node.kind ~= 'secret' or not ensure_writable() then
    return
  end
  local actions = {
    'Update Description',
    'Update KMS Key ID',
    'Add / Update Tag',
    'Remove Tag',
  }
  vim.ui.select(actions, { prompt = 'Edit Settings: ' .. node.label }, function(choice)
    if not choice then
      return
    end
    if choice == 'Update Description' then
      vim.ui.input({ prompt = 'Description: ', default = node.description or '' }, function(val)
        if val == nil then
          return
        end
        M.ops.update_secret(node.name, { description = val }, function(err)
          if err then
            notify(err.message, vim.log.levels.ERROR)
            return
          end
          notify('Updated description for ' .. node.label)
          if drawer then
            drawer.refresh_node_id('sm::root')
          end
        end)
      end)
    elseif choice == 'Update KMS Key ID' then
      vim.ui.input({ prompt = 'KMS Key ID / ARN: ', default = node.kms_key_id or '' }, function(val)
        if not val or vim.trim(val) == '' then
          return
        end
        M.ops.update_secret(node.name, { kms_key_id = vim.trim(val) }, function(err)
          if err then
            notify(err.message, vim.log.levels.ERROR)
            return
          end
          notify('Updated KMS key for ' .. node.label)
          if drawer then
            drawer.refresh_node_id('sm::root')
          end
        end)
      end)
    elseif choice == 'Add / Update Tag' then
      vim.ui.input({ prompt = 'Tag Key: ' }, function(k)
        if not k or vim.trim(k) == '' then
          return
        end
        vim.ui.input({ prompt = 'Tag Value: ' }, function(v)
          if v == nil then
            return
          end
          M.ops.tag_resource(node.name, vim.trim(k), v, function(err)
            if err then
              notify(err.message, vim.log.levels.ERROR)
              return
            end
            notify(('Tagged %s: %s=%s'):format(node.label, vim.trim(k), v))
            if drawer then
              drawer.refresh_node_id('sm::root')
            end
          end)
        end)
      end)
    elseif choice == 'Remove Tag' then
      local existing = {}
      for _, t in ipairs(node.tags or {}) do
        table.insert(existing, t.Key)
      end
      if #existing == 0 then
        notify('Secret has no tags', vim.log.levels.INFO)
        return
      end
      vim.ui.select(existing, { prompt = 'Remove Tag Key' }, function(k)
        if not k then
          return
        end
        M.ops.untag_resource(node.name, { k }, function(err)
          if err then
            notify(err.message, vim.log.levels.ERROR)
            return
          end
          notify(('Removed tag %s from %s'):format(k, node.label))
          if drawer then
            drawer.refresh_node_id('sm::root')
          end
        end)
      end)
    end
  end)
end

local function open_sensitive_scratch(title, lines, ft)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile = false
  vim.bo[buf].undofile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  if ft and ft ~= '' then
    vim.bo[buf].filetype = ft
  end
  pcall(vim.api.nvim_buf_set_name, buf, title)
  vim.keymap.set('n', 'q', '<cmd>close<cr>', { buffer = buf, silent = true, nowait = true })
  return buf
end

function M.versions(node)
  if node.kind ~= 'secret' then
    return
  end
  M.ops.list_versions(node.name, function(err, data)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    local vers = (data and data.Versions) or {}
    if #vers == 0 then
      notify('No versions found for ' .. node.label)
      return
    end
    table.sort(vers, function(a, b)
      return tostring(a.CreatedDate or '') > tostring(b.CreatedDate or '')
    end)
    vim.ui.select(vers, {
      prompt = 'Secret Versions: ' .. node.label,
      format_item = function(v)
        local stages = table.concat(v.VersionStages or {}, ', ')
        return ('%s  %-22s  %s'):format(
          M.format_iso_timestamp(v.CreatedDate),
          stages ~= '' and ('[' .. stages .. ']') or '',
          tostring(v.VersionId or ''):sub(1, 12)
        )
      end,
    }, function(chosen)
      if not chosen then
        return
      end
      vim.ui.select({ 'Preview this version', 'Diff against AWSCURRENT' }, { prompt = 'Version action' }, function(act)
        if not act then
          return
        end
        M.ops.get_secret_value(node.name, chosen.VersionId, function(verr, vdata)
          if verr then
            notify(verr.message, vim.log.levels.ERROR)
            return
          end
          local vlines, vft = format_unmasked_secret(vdata and vdata.SecretString or '')
          if act == 'Preview this version' then
            popup.show(('Version %s'):format(tostring(chosen.VersionId):sub(1, 12)), vlines, { filetype = vft })
            return
          end
          M.ops.get_secret_value(node.name, nil, function(cerr, cdata)
            if cerr then
              notify(cerr.message, vim.log.levels.ERROR)
              return
            end
            local clines, cft = format_unmasked_secret(cdata and cdata.SecretString or '')
            vim.cmd('tabnew')
            local b1 = open_sensitive_scratch('aws://secret-diff/' .. tostring(chosen.VersionId):sub(1, 8), vlines, vft)
            vim.api.nvim_win_set_buf(0, b1)
            vim.cmd('diffthis')
            vim.cmd('vnew')
            local b2 = open_sensitive_scratch('aws://secret-diff/AWSCURRENT', clines, cft)
            vim.api.nvim_win_set_buf(0, b2)
            vim.cmd('diffthis')
          end)
        end)
      end)
    end)
  end)
end

function M.rotate(node, drawer)
  if node.kind ~= 'secret' or not ensure_writable() then
    return
  end
  local ok = vim.fn.confirm(('Trigger immediate rotation for `%s`?'):format(node.name), '&Yes\n&No', 2)
  if ok ~= 1 then
    return
  end
  M.ops.rotate_secret(node.name, function(err)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    value_cache[node.id] = nil
    notify('Triggered rotation for ' .. node.name)
    if drawer then
      drawer.refresh_node_id('sm::root')
    end
  end)
end

function M.restore(node, drawer)
  if node.kind ~= 'secret' or not ensure_writable() then
    return
  end
  M.ops.restore_secret(node.name, function(err)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    notify('Restored secret: ' .. node.name)
    if drawer then
      drawer.refresh_node_id('sm::root')
    end
  end)
end

function M.create(node, drawer, picker)
  if not ensure_writable() then
    return
  end
  local default_prefix = ''
  if node and node.kind == 'secret_folder' and node.prefix then
    default_prefix = node.prefix
  elseif node and node.kind == 'secret' and node.name then
    default_prefix = node.name:match('^(.*/)') or ''
  end

  inline_input.open({
    prompt = 'New Secret name (use / for folders)',
    default = default_prefix,
    win = drawer.list_win(picker),
    on_confirm = function(val)
      local name = vim.trim(val):gsub('^/+', ''):gsub('/+$', '')
      if name == '' then
        return
      end
      buffer_editor.open({
        name = 'aws://secrets/new/' .. name,
        filetype = 'json',
        lines = { '{', '  "key": "value"', '}' },
        sensitive = true,
        close_on_save = true,
        title = 'AWS Explorer (Secrets)',
        hint = ('Create Secret: %s  (:w to create · q to cancel)'):format(name),
        on_save = function(content, done)
          if not ensure_writable() then
            done(false)
            return
          end
          M.ops.create_secret(name, content, nil, function(err)
            if err then
              done(false, err.message)
              return
            end
            notify('Created secret: ' .. name)
            if drawer then
              drawer.refresh_node_id('sm::root')
            end
            done(true)
          end)
        end,
      })
    end,
  })
end

function M.delete(node, drawer, picker)
  if node.kind ~= 'secret' or not ensure_writable() then
    return
  end
  vim.ui.select(
    { 'Cancel', 'Schedule deletion (7-day recovery window)', 'Force delete immediately (no recovery)' },
    { prompt = 'Delete secret: ' .. node.name },
    function(choice)
      if not choice or choice == 'Cancel' then
        return
      end
      if choice:find('Schedule', 1, true) then
        M.ops.delete_secret(node.name, { recovery_days = 7 }, function(err)
          if err then
            notify(err.message, vim.log.levels.ERROR)
            return
          end
          value_cache[node.id] = nil
          notify('Scheduled deletion (7d recovery): ' .. node.name)
          if drawer then
            drawer.refresh_node_id('sm::root')
          end
        end)
        return
      end
      inline_input.open({
        prompt = ('Type "%s" to FORCE DELETE'):format(node.name),
        default = '',
        win = drawer.list_win(picker),
        on_confirm = function(val)
          if vim.trim(val) ~= node.name then
            notify('Force delete cancelled (name did not match)', vim.log.levels.WARN)
            return
          end
          M.ops.delete_secret(node.name, { force = true }, function(err)
            if err then
              notify(err.message, vim.log.levels.ERROR)
              return
            end
            value_cache[node.id] = nil
            notify('Force-deleted secret: ' .. node.name)
            if drawer then
              drawer.refresh_node_id('sm::root')
            end
          end)
        end,
      })
    end
  )
end

function M.inspect(node)
  if node.kind ~= 'secret' then
    return
  end
  M.ops.describe_secret(node.name, function(err, data)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    data = data or {}
    local lines = {
      'Name:          ' .. tostring(data.Name or node.name),
      'ARN:           ' .. tostring(data.ARN or node.arn or 'unknown'),
      'Status:        ' .. (data.DeletedDate and ('Pending deletion (' .. M.format_iso_timestamp(data.DeletedDate) .. ')') or 'Active'),
      'Description:   ' .. tostring(data.Description or '—'),
      'KMS Key:       ' .. tostring(data.KmsKeyId or 'aws/secretsmanager (default)'),
      'Rotation:      ' .. M.format_rotation(data),
      'Created:       ' .. M.format_iso_timestamp(data.CreatedDate),
      'Last Changed:  ' .. M.format_iso_timestamp(data.LastChangedDate),
      'Last Accessed: ' .. M.format_iso_timestamp(data.LastAccessedDate),
    }
    if data.VersionIdsToStages and next(data.VersionIdsToStages) ~= nil then
      table.insert(lines, '')
      table.insert(lines, '--- Versions ---')
      for vid, stages in pairs(data.VersionIdsToStages) do
        table.insert(lines, ('%s  [%s]'):format(vid:sub(1, 12), table.concat(stages, ', ')))
      end
    end
    if data.Tags and #data.Tags > 0 then
      table.insert(lines, '')
      table.insert(lines, '--- Tags ---')
      for _, t in ipairs(data.Tags) do
        table.insert(lines, ('%s = %s'):format(tostring(t.Key), tostring(t.Value)))
      end
    end
    popup.show('Secret: ' .. node.label, lines)
  end)
end

function M.yank_uri(node)
  if node.kind == 'secret' and node.name then
    yank_plain(node.name, 'Secret Name')
  elseif node.kind == 'secret_folder' and node.prefix then
    yank_plain(node.prefix, 'Secret Prefix')
  end
end

function M.yank_arn(node)
  if node.kind == 'secret' and node.arn then
    yank_plain(node.arn, 'Secret ARN')
  end
end

return M
