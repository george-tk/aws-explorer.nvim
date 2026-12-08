local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')
local icons = require('aws-explorer.ui.icons')
local popup = require('aws-explorer.ui.popup')
local inline_input = require('aws-explorer.ui.inline_input')
local json_ui = require('aws-explorer.ui.json')
local card = require('aws-explorer.ui.card')

local M = {
  id = 's3',
  name = 'S3',
  keymaps = {
    { key = 'n', desc = 'Rename object/folder inline', fn = 'rename', mutating = true },
    { key = 'A', desc = 'Create new file inline & edit', fn = 'create_file', mutating = true },
    { key = 'u', desc = 'Upload local file/folder', fn = 'upload', mutating = true },
    { key = 'd', desc = 'Download to local folder', fn = 'download' },
    { key = 'm', desc = 'Move (S3 pick-mode)', fn = 'move', mutating = true },
    { key = 'c', desc = 'Copy (S3 pick-mode)', fn = 'copy', mutating = true },
    { key = 'O', desc = 'Open object read-only in editor', fn = 'preview' },
  },
  default_sort = { id = 'last_modified', desc = true },
  default_preview = true,
}

---@param iso? string
---@return string
function M.format_iso_timestamp(iso)
  if type(iso) ~= 'string' or iso == '' then
    return '—'
  end
  local date, time = iso:match('^(%d%d%d%d%-%d%d%-%d%d)[T ](%d%d:%d%d:%d%d)')
  if date and time then
    return date .. ' ' .. time
  end
  return iso:sub(1, 19)
end

M.columns = {
  {
    id = 'name',
    label = 'Name',
    sort_key = function(node)
      return node.label or node.name or ''
    end,
  },
  {
    id = 'last_modified',
    label = 'Last Modified',
    width = 19,
    default_desc = true,
    sort_key = function(node)
      return node.last_modified or node.created or ''
    end,
    format = function(node)
      if node.kind == 'object' then
        return M.format_iso_timestamp(node.last_modified), 'AwsExplorerMeta'
      elseif node.kind == 'bucket' and node.created then
        return M.format_iso_timestamp(node.created), 'AwsExplorerMeta'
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
      if node.kind == 'object' and type(node.size) == 'number' then
        return icons.format_bytes(node.size), 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
  {
    id = 'storage',
    label = 'Storage',
    width = 8,
    sort_key = function(node)
      return node.storage_class or ''
    end,
    format = function(node)
      if node.kind == 'object' then
        return tostring(node.storage_class or 'STANDARD'), 'Comment'
      end
      return '—', 'Comment'
    end,
  },
}

function M.pin_top(node)
  if node.kind == 'bucket' or node.kind == 'prefix' then
    return 1
  elseif node.kind == 'object' then
    return 2
  end
  return 3
end

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = 'AWS Explorer (S3)' })
end

function M.root_node()
  return {
    id = 's3::root',
    service = 's3',
    kind = 'service',
    name = 'S3',
    label = 'S3',
    icon = icons.glyphs.s3,
    icon_hl = 'AwsExplorerService',
    hl = 'AwsExplorerService',
    expandable = true,
  }
end

local function make_bucket_node(b)
  return {
    id = 's3::bucket::' .. b.Name,
    service = 's3',
    kind = 'bucket',
    bucket = b.Name,
    prefix = '',
    name = b.Name,
    label = b.Name,
    created = b.CreationDate,
    icon = icons.glyphs.bucket,
    icon_hl = 'AwsExplorerBucket',
    hl = 'AwsExplorerBucket',
    expandable = true,
  }
end

local function make_prefix_node(bucket, prefix)
  local trimmed = prefix:gsub('/$', '')
  local base = trimmed:match('([^/]+)$') or trimmed
  return {
    id = 's3::prefix::' .. bucket .. '/' .. prefix,
    service = 's3',
    kind = 'prefix',
    bucket = bucket,
    prefix = prefix,
    name = base,
    label = base .. '/',
    icon = icons.glyphs.folder_closed,
    icon_hl = 'AwsExplorerFolder',
    hl = 'AwsExplorerFolder',
    expandable = true,
  }
end

local function make_object_node(bucket, obj)
  local key = obj.Key
  local base = key:match('([^/]+)$') or key
  local icon, icon_hl = icons.for_file(base)
  return {
    id = 's3::object::' .. bucket .. '/' .. key,
    service = 's3',
    kind = 'object',
    bucket = bucket,
    key = key,
    name = base,
    label = base,
    size = obj.Size,
    last_modified = obj.LastModified,
    etag = obj.ETag,
    storage_class = obj.StorageClass,
    icon = icon,
    icon_hl = icon_hl,
    hl = 'AwsExplorerFile',
    meta = icons.format_bytes(obj.Size),
    expandable = false,
  }
end

local function build_list_nodes(bucket, prefix, parent_id, data)
  local nodes = {}
  for _, p in ipairs(data.CommonPrefixes or {}) do
    if p.Prefix and p.Prefix ~= prefix then
      table.insert(nodes, make_prefix_node(bucket, p.Prefix))
    end
  end
  for _, obj in ipairs(data.Contents or {}) do
    if obj.Key and obj.Key ~= prefix then
      table.insert(nodes, make_object_node(bucket, obj))
    end
  end
  if data.IsTruncated and data.NextContinuationToken then
    table.insert(nodes, {
      id = parent_id .. '::more::' .. data.NextContinuationToken,
      service = 's3',
      kind = 'load_more',
      parent_id = parent_id,
      bucket = bucket,
      prefix = prefix,
      token = data.NextContinuationToken,
      label = 'Load more objects...',
      icon = icons.glyphs.more,
      icon_hl = 'AwsExplorerMore',
      hl = 'AwsExplorerMore',
      expandable = false,
    })
  end
  return nodes
end

local function list_objects(bucket, prefix, parent_id, token, cb)
  local page_size = config.get().s3.page_size or 100
  local args = {
    's3api',
    'list-objects-v2',
    '--bucket',
    bucket,
    '--delimiter',
    '/',
    '--max-keys',
    tostring(page_size),
  }
  if prefix and prefix ~= '' then
    vim.list_extend(args, { '--prefix', prefix })
  end
  if token and token ~= '' then
    vim.list_extend(args, { '--continuation-token', token })
  end

  cli.run(args, function(err, data)
    if err then
      cb(err, nil)
      return
    end
    cb(nil, build_list_nodes(bucket, prefix or '', parent_id, data or {}))
  end)
end

function M.fetch_children(node, cb)
  if node.kind == 'service' then
    cli.run({ 's3api', 'list-buckets' }, function(err, data)
      if err then
        cb(err, nil)
        return
      end
      local buckets = {}
      for _, b in ipairs((data and data.Buckets) or {}) do
        table.insert(buckets, make_bucket_node(b))
      end
      table.sort(buckets, function(a, b)
        return a.name < b.name
      end)
      cb(nil, buckets)
    end)
    return
  end

  if node.kind == 'bucket' or node.kind == 'prefix' then
    list_objects(node.bucket, node.prefix or '', node.id, nil, cb)
  end
end

--- Determine search scope from the currently highlighted tree node.
---@param node? table
---@return { key: string, kind: 'service'|'bucket'|'prefix', bucket?: string, prefix?: string, label: string, broad: boolean }
function M.search_scope(node)
  if not node or node.kind == 'service' then
    return { key = 's3::all', kind = 'service', label = 'S3 (all)', broad = true }
  end
  if node.kind == 'bucket' then
    return {
      key = 's3::bucket::' .. node.bucket,
      kind = 'bucket',
      bucket = node.bucket,
      prefix = '',
      label = node.bucket .. '/',
      broad = false,
    }
  end
  if node.kind == 'prefix' then
    return {
      key = 's3::prefix::' .. node.bucket .. '/' .. (node.prefix or ''),
      kind = 'prefix',
      bucket = node.bucket,
      prefix = node.prefix or '',
      label = (node.name or node.prefix) .. '/',
      broad = false,
    }
  end
  if node.kind == 'object' and node.bucket then
    local pfx = (node.key or ''):match('^(.*/)') or ''
    if pfx ~= '' then
      local base = pfx:gsub('/$', ''):match('([^/]+)$') or pfx
      return {
        key = 's3::prefix::' .. node.bucket .. '/' .. pfx,
        kind = 'prefix',
        bucket = node.bucket,
        prefix = pfx,
        label = base .. '/',
        broad = false,
      }
    end
    return {
      key = 's3::bucket::' .. node.bucket,
      kind = 'bucket',
      bucket = node.bucket,
      prefix = '',
      label = node.bucket .. '/',
      broad = false,
    }
  end
  return { key = 's3::all', kind = 'service', label = 'S3 (all)', broad = true }
end

local function append_bucket_objects(results, bucket, base_prefix, odata, parent_item, base_depth)
  local prefix_items = {}
  local root_sort = parent_item and parent_item.sort or ('!' .. bucket .. ' ')
  local start_depth = base_depth or 0

  for _, obj in ipairs((odata and odata.Contents) or {}) do
    local key = obj.Key
    if key and key ~= '' and key ~= base_prefix then
      local rel = (base_prefix ~= '' and vim.startswith(key, base_prefix)) and key:sub(#base_prefix + 1) or key
      local acc = base_prefix
      local cur_parent = parent_item
      local cur_depth = start_depth
      local cur_sort = root_sort

      for part in rel:gmatch('([^/]+)/') do
        acc = acc .. part .. '/'
        if not prefix_items[acc] then
          local pnode = make_prefix_node(bucket, acc)
          local pitem = {
            text = bucket .. '/' .. acc,
            node = pnode,
            depth = cur_depth,
            parent = cur_parent,
            parent_id = cur_parent and cur_parent.node and cur_parent.node.id or ('s3::bucket::' .. bucket),
            sort = cur_sort .. '!' .. part .. ' ',
            search_open = true,
          }
          prefix_items[acc] = pitem
          table.insert(results, pitem)
        end
        cur_parent = prefix_items[acc]
        cur_sort = cur_parent.sort
        cur_depth = cur_depth + 1
      end

      if key:sub(-1) ~= '/' then
        local onode = make_object_node(bucket, obj)
        local pfx = key:match('^(.*/)') or ''
        local pid = pfx ~= '' and ('s3::prefix::' .. bucket .. '/' .. pfx) or ('s3::bucket::' .. bucket)
        table.insert(results, {
          text = bucket .. '/' .. key,
          node = onode,
          depth = cur_depth,
          parent = cur_parent,
          parent_id = pid,
          sort = cur_sort .. '#' .. onode.name .. ' ',
        })
      end
    end
  end
end

--- Fetch a tree-structured searchable list scoped to `scope` (S3 root, single bucket, or single prefix).
--- Items link `parent` + `sort` so Snacks.picker `keep_parents = true` preserves folder hierarchy while searching.
---@param scope table
---@param cb fun(items: table[], truncated: boolean)
function M.fetch_search_index(scope, cb)
  if type(scope) == 'function' then
    cb = scope
    scope = M.search_scope(nil)
  end

  if scope.kind == 'bucket' or scope.kind == 'prefix' then
    local args = { 's3api', 'list-objects-v2', '--bucket', scope.bucket, '--max-keys', '1000' }
    if scope.prefix and scope.prefix ~= '' then
      vim.list_extend(args, { '--prefix', scope.prefix })
    end
    cli.run(args, function(err, data)
      if err then
        cb({}, false)
        return
      end
      local results = {}
      append_bucket_objects(results, scope.bucket, scope.prefix or '', data, nil, 0)
      table.sort(results, function(a, b)
        return a.sort < b.sort
      end)
      cb(results, data and data.IsTruncated == true)
    end)
    return
  end

  cli.run({ 's3api', 'list-buckets' }, function(err, data)
    if err then
      cb({}, false)
      return
    end
    local buckets = (data and data.Buckets) or {}
    if #buckets == 0 then
      cb({}, false)
      return
    end

    local results = {}
    local any_truncated = false
    local remaining = #buckets
    for _, b in ipairs(buckets) do
      local bnode = make_bucket_node(b)
      local bitem = {
        text = b.Name,
        node = bnode,
        depth = 0,
        parent = nil,
        parent_id = 's3::root',
        sort = '!' .. b.Name .. ' ',
        search_open = true,
      }
      table.insert(results, bitem)

      cli.run({ 's3api', 'list-objects-v2', '--bucket', b.Name, '--max-keys', '1000' }, function(oerr, odata)
        if not oerr and odata then
          if odata.IsTruncated then
            any_truncated = true
          end
          append_bucket_objects(results, b.Name, '', odata, bitem, 1)
        end
        remaining = remaining - 1
        if remaining == 0 then
          table.sort(results, function(a, b2)
            return a.sort < b2.sort
          end)
          cb(results, any_truncated)
        end
      end)
    end
  end)
end

function M.load_more(node, drawer)
  list_objects(node.bucket, node.prefix or '', node.parent_id, node.token, function(err, more_nodes)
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
    vim.list_extend(merged, more_nodes or {})
    drawer.set_cached(node.parent_id, merged)
    drawer.render()
  end)
end

local function s3_uri(node)
  if node.kind == 'bucket' then
    return 's3://' .. node.bucket
  elseif node.kind == 'prefix' then
    return 's3://' .. node.bucket .. '/' .. node.prefix
  elseif node.kind == 'object' then
    return 's3://' .. node.bucket .. '/' .. node.key
  end
  return nil
end

local function s3_arn(node)
  if node.kind == 'bucket' then
    return 'arn:aws:s3:::' .. node.bucket
  elseif node.kind == 'prefix' then
    return 'arn:aws:s3:::' .. node.bucket .. '/' .. node.prefix
  elseif node.kind == 'object' then
    return 'arn:aws:s3:::' .. node.bucket .. '/' .. node.key
  end
  return nil
end

function M.yank_uri(node)
  local uri = s3_uri(node)
  if not uri then
    return
  end
  vim.fn.setreg('+', uri)
  vim.fn.setreg('"', uri)
  notify('Yanked ' .. uri)
end

function M.yank_arn(node)
  local arn = s3_arn(node)
  if not arn then
    return
  end
  vim.fn.setreg('+', arn)
  vim.fn.setreg('"', arn)
  notify('Yanked ' .. arn)
end

function M.inspect(node)
  if node.kind == 'bucket' then
    local payload = {
      Name = node.bucket,
      CreationDate = node.created,
      URI = s3_uri(node),
      ARN = s3_arn(node),
    }
    popup.show('S3 Bucket (Raw JSON): ' .. node.bucket, json_ui.pretty(payload), { ft = 'json' })
    return
  end

  if node.kind == 'object' then
    cli.run({ 's3api', 'head-object', '--bucket', node.bucket, '--key', node.key }, function(err, data)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      local payload = vim.tbl_extend('force', {
        Bucket = node.bucket,
        Key = node.key,
        URI = s3_uri(node),
        ARN = s3_arn(node),
      }, data or {})
      popup.show('S3 Object (Raw JSON): ' .. node.name, json_ui.pretty(payload), { ft = 'json' })
    end)
  end
end

local function fetch_object_text(node, cb)
  local max_bytes = config.get().s3.max_edit_bytes or (5 * 1024 * 1024)
  local function do_fetch()
    cli.run({ 's3', 'cp', s3_uri(node), '-' }, { raw = true }, function(err, content)
      if err then
        cb(err, nil)
        return
      end
      if content:find('\0', 1, true) then
        cb({ message = 'Refusing to open binary object in text buffer: ' .. node.name }, nil)
        return
      end
      cb(nil, content)
    end)
  end

  if type(node.size) == 'number' and node.size > max_bytes then
    local choice = vim.fn.confirm(
      ('Object %s is %s (exceeds %s limit). Open anyway?'):format(
        node.name,
        icons.format_bytes(node.size),
        icons.format_bytes(max_bytes)
      ),
      '&Yes\n&No',
      2
    )
    if choice ~= 1 then
      return
    end
  end
  do_fetch()
end

local function split_lines(text)
  local normalized = text:gsub('\r\n', '\n')
  if normalized == '' then
    return { '' }
  end
  if normalized:sub(-1) == '\n' then
    normalized = normalized:sub(1, -2)
  end
  return vim.split(normalized, '\n', { plain = true })
end

local function detect_filetype(buf, filename)
  local ft = vim.filetype.match({ filename = filename, buf = buf })
  if ft and ft ~= '' then
    vim.bo[buf].filetype = ft
  end
end

local function upload_buffer(buf, bucket, key, drawer)
  local ctx = state.context()
  if ctx.read_only then
    notify('Profile is read-only; upload blocked', vim.log.levels.WARN)
    return
  end

  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local payload = table.concat(lines, '\n') .. '\n'
  local uri = 's3://' .. bucket .. '/' .. key

  local function do_upload(extra_env)
    local cmd, env = cli.build_cmd({ 's3', 'cp', '-', uri }, { raw = true, env = extra_env })
    notify('Uploading ' .. uri .. ' ...')
    vim.system(cmd, { text = false, stdin = payload, env = env, timeout = config.get().timeout_ms or 30000 }, function(res)
      vim.schedule(function()
        if res.code ~= 0 then
          notify(cli.classify_error(res.stderr, res.code).message, vim.log.levels.ERROR)
          return
        end
        if vim.api.nvim_buf_is_valid(buf) then
          vim.bo[buf].modified = false
        end
        notify('Uploaded ' .. uri)
        M.clear_preview_cache()
        if drawer and drawer.is_open and drawer.is_open() then
          local prefix = key:match('^(.*/)') or ''
          local parent_id = prefix ~= '' and ('s3::prefix::' .. bucket .. '/' .. prefix) or ('s3::bucket::' .. bucket)
          drawer.invalidate(parent_id)
        end
      end)
    end)
  end

  if ctx.kind == 'sso_role' and ctx.sso_session and ctx.sso_account_id and ctx.sso_role_name then
    local aws_config = require('aws-explorer.aws_config')
    local sso = require('aws-explorer.sso')
    local sess = aws_config.load().sso_sessions[ctx.sso_session]
    if not sess then
      notify(('SSO session `%s` not found'):format(ctx.sso_session), vim.log.levels.ERROR)
      return
    end
    sso.get_role_credentials(sess, ctx.sso_account_id, ctx.sso_role_name, function(err_msg, role_env)
      if err_msg or not role_env then
        notify(err_msg or 'Failed to get temporary SSO role credentials', vim.log.levels.ERROR)
        return
      end
      do_upload(role_env)
    end)
    return
  end

  do_upload(nil)
end

function M.preview(node, drawer)
  if node.kind ~= 'object' then
    return
  end
  fetch_object_text(node, function(err, content)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    local target_win = drawer.editing_window()
    local b = vim.api.nvim_create_buf(false, true)
    vim.bo[b].buftype = 'nofile'
    vim.bo[b].bufhidden = 'wipe'
    vim.bo[b].swapfile = false
    vim.api.nvim_buf_set_lines(b, 0, -1, false, split_lines(content))
    vim.bo[b].modifiable = false
    pcall(vim.api.nvim_buf_set_name, b, '[S3 Preview] ' .. node.bucket .. '/' .. node.key)
    detect_filetype(b, node.name)

    vim.api.nvim_win_set_buf(target_win, b)
    vim.api.nvim_set_current_win(target_win)
    vim.keymap.set('n', 'q', '<cmd>close<cr>', { buffer = b, silent = true, nowait = true })
  end)
end

function M.edit(node, drawer)
  if node.kind ~= 'object' then
    return
  end
  local uri = s3_uri(node)
  local existing = vim.fn.bufnr(uri)
  if existing ~= -1 and vim.api.nvim_buf_is_valid(existing) then
    local target_win = drawer.editing_window()
    vim.api.nvim_win_set_buf(target_win, existing)
    vim.api.nvim_set_current_win(target_win)
    return
  end

  fetch_object_text(node, function(err, content)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    local target_win = drawer.editing_window()
    local b = vim.api.nvim_create_buf(true, false)
    vim.bo[b].buftype = 'acwrite'
    vim.bo[b].bufhidden = 'hide'
    vim.bo[b].swapfile = false
    pcall(vim.api.nvim_buf_set_name, b, uri)
    vim.api.nvim_buf_set_lines(b, 0, -1, false, split_lines(content))
    vim.bo[b].modified = false
    detect_filetype(b, node.name)

    local group = vim.api.nvim_create_augroup('AwsExplorerS3Write_' .. b, { clear = true })
    vim.api.nvim_create_autocmd('BufWriteCmd', {
      group = group,
      buffer = b,
      callback = function()
        upload_buffer(b, node.bucket, node.key, drawer)
      end,
    })

    vim.api.nvim_win_set_buf(target_win, b)
    vim.api.nvim_set_current_win(target_win)
  end)
end

function M.open(node, drawer, picker)
  if node.kind == 'object' then
    if drawer and drawer.focus_preview and drawer.focus_preview(picker) then
      return
    end
    M.preview(node, drawer)
  end
end

-------------------------------------------------------------------------------
-- In-Panel Bottom Preview (debounced, cached, binary/size guarded)
-------------------------------------------------------------------------------

local BINARY_EXTS = {
  parquet = true,
  gz = true,
  zip = true,
  tar = true,
  tgz = true,
  bz2 = true,
  xz = true,
  zst = true,
  png = true,
  jpg = true,
  jpeg = true,
  gif = true,
  webp = true,
  ico = true,
  pdf = true,
  exe = true,
  bin = true,
  so = true,
  dll = true,
  avro = true,
  orc = true,
  mp3 = true,
  mp4 = true,
  wav = true,
}

local preview_cache = {}
local preview_cache_order = {}
local PREVIEW_CACHE_MAX = 30
local preview_timer = nil
local preview_seq = 0

function M.clear_preview_cache()
  preview_cache = {}
  preview_cache_order = {}
end

local function format_preview_content(content, ft)
  if ft == 'json' then
    local trimmed = vim.trim(content or '')
    if trimmed ~= '' and (trimmed:sub(1, 1) == '{' or trimmed:sub(1, 1) == '[') then
      if vim.fn.executable('jq') == 1 then
        local res = vim.system({ 'jq', '.' }, { stdin = trimmed, text = true }):wait()
        if res.code == 0 and res.stdout and vim.trim(res.stdout) ~= '' then
          return split_lines(res.stdout)
        end
      end
    end
  end
  return split_lines(content)
end

---@param node table
---@return boolean ok
---@return string|nil reason
function M.is_previewable(node)
  if not node or node.kind ~= 'object' then
    return false, 'not an object'
  end
  local name = (node.name or node.key or ''):lower()
  local ext = name:match('%.([^./]+)$') or ''
  if BINARY_EXTS[ext] then
    return false, ('Binary file (.%s)'):format(ext)
  end
  local max_b = (config.get().s3 and config.get().s3.max_preview_bytes) or (128 * 1024)
  if type(node.size) == 'number' and node.size > max_b then
    return false, ('File exceeds %s preview limit (%s)'):format(icons.format_bytes(max_b), icons.format_bytes(node.size))
  end
  return true, nil
end

local function cache_put_preview(key, lines, ft)
  if not preview_cache[key] then
    table.insert(preview_cache_order, key)
    if #preview_cache_order > PREVIEW_CACHE_MAX then
      local oldest = table.remove(preview_cache_order, 1)
      preview_cache[oldest] = nil
    end
  end
  preview_cache[key] = { lines = lines, ft = ft }
end

local S3_LOG_NS = vim.api.nvim_create_namespace('aws_explorer_s3_log_preview')

local function paint_preview(ctx, title, lines, ft)
  if not (ctx and ctx.preview) then
    return
  end
  pcall(function()
    local pbuf = ctx.preview.win and ctx.preview.win.buf
    if pbuf and vim.api.nvim_buf_is_valid(pbuf) then
      local ok_csv, csvview = pcall(require, 'csvview')
      if ok_csv and csvview.is_enabled and csvview.is_enabled(pbuf) then
        pcall(csvview.disable, pbuf)
      end
      vim.api.nvim_buf_clear_namespace(pbuf, S3_LOG_NS, 0, -1)
    end

    if ft == 'log' or ft == 'jsonl' or ft == 'ndjson' then
      local lv = require('aws-explorer.ui.log_viewer')
      local parsed = lv.parse_lines(lines)
      local pwin = ctx.preview.win and ctx.preview.win.win
      local pw = (pwin and vim.api.nvim_win_is_valid(pwin)) and (vim.api.nvim_win_get_width(pwin) - 2) or 90
      local rlines, rspans = lv.render({
        title = title,
        view_mode = 'fields',
        level_idx = 1,
        filter_query = '',
        parsed = parsed,
        filtered_rows = parsed.rows,
      }, pw)
      ctx.preview:reset()
      ctx.preview:set_title(title .. ' · structured')
      ctx.preview:set_lines(rlines)
      pbuf = ctx.preview.win and ctx.preview.win.buf
      if pbuf and vim.api.nvim_buf_is_valid(pbuf) then
        for _, sp in ipairs(rspans) do
          pcall(vim.api.nvim_buf_set_extmark, pbuf, S3_LOG_NS, sp.line, sp.start_col, {
            end_col = sp.end_col,
            hl_group = sp.hl,
          })
        end
      end
      return
    end

    ctx.preview:reset()
    ctx.preview:set_title(title)
    ctx.preview:set_lines(lines)
    pbuf = ctx.preview.win and ctx.preview.win.buf
    if ft == 'csv' or ft == 'tsv' then
      if pbuf and vim.api.nvim_buf_is_valid(pbuf) then
        vim.bo[pbuf].filetype = ft
        local ok_csv, csvview = pcall(require, 'csvview')
        if ok_csv and csvview.enable then
          pcall(csvview.enable, pbuf)
          return
        end
      end
    elseif ft == 'markdown' then
      if pbuf and vim.api.nvim_buf_is_valid(pbuf) then
        vim.bo[pbuf].filetype = 'markdown'
      end
      ctx.preview:highlight({ ft = 'markdown' })
      return
    end
    if ft and ft ~= '' then
      ctx.preview:highlight({ ft = ft })
    end
  end)
end

function M.preview_in_pane(node, ctx, drawer)
  if preview_timer then
    pcall(preview_timer.stop, preview_timer)
    pcall(preview_timer.close, preview_timer)
    preview_timer = nil
  end
  preview_seq = preview_seq + 1
  local seq = preview_seq

  if not node then
    paint_preview(ctx, 'Preview', { '' })
    return
  end

  if node.kind == 'bucket' then
    local cached = drawer and drawer.get_cached and drawer.get_cached(node.id)
    local lines = {
      'Bucket:   ' .. node.bucket,
      'URI:      ' .. s3_uri(node),
      'Created:  ' .. M.format_iso_timestamp(node.created),
    }
    if cached then
      table.insert(lines, 'Items:    ' .. tostring(#cached) .. ' loaded')
    end
    card.paint(ctx, 'Bucket: ' .. node.bucket, lines)
    return
  end

  if node.kind == 'prefix' then
    local cached = drawer and drawer.get_cached and drawer.get_cached(node.id)
    local lines = {
      'Folder:   ' .. node.label,
      'URI:      ' .. s3_uri(node),
    }
    if cached then
      table.insert(lines, 'Items:    ' .. tostring(#cached) .. ' loaded')
    end
    card.paint(ctx, 'Folder: ' .. node.label, lines)
    return
  end

  if node.kind ~= 'object' then
    paint_preview(ctx, 'Preview', { '' })
    return
  end

  local title = node.size and ('%s · %s'):format(node.name, icons.format_bytes(node.size)) or node.name
  local ok_prev, reason = M.is_previewable(node)
  if not ok_prev then
    card.paint(ctx, title, {
      'Status:         ' .. (reason or 'Cannot preview this file'),
      'URI:            ' .. s3_uri(node),
      'Size:           ' .. (node.size and icons.format_bytes(node.size) or 'unknown'),
      'Last Modified:  ' .. M.format_iso_timestamp(node.last_modified),
      'Storage Class:  ' .. tostring(node.storage_class or 'STANDARD'),
      '',
      'Keys: [d] Download  [O] Open in editor  [K] Raw JSON metadata',
    })
    return
  end

  local ckey = node.bucket .. '/' .. node.key .. '::' .. tostring(node.etag or node.last_modified or '')
  if preview_cache[ckey] then
    local hit = preview_cache[ckey]
    paint_preview(ctx, title, hit.lines, hit.ft)
    return
  end

  paint_preview(ctx, title, { icons.glyphs.loading .. ' Loading preview...' })

  preview_timer = vim.uv.new_timer()
  preview_timer:start(180, 0, vim.schedule_wrap(function()
    if preview_timer then
      pcall(preview_timer.stop, preview_timer)
      pcall(preview_timer.close, preview_timer)
      preview_timer = nil
    end
    if seq ~= preview_seq then
      return
    end
    cli.run({ 's3', 'cp', s3_uri(node), '-' }, { raw = true }, function(err, content)
      if seq ~= preview_seq then
        return
      end
      if err then
        paint_preview(ctx, title, { icons.glyphs.error .. ' ' .. (err.message or tostring(err)) })
        return
      end
      if content:find('\0', 1, true) then
        paint_preview(ctx, title, { 'Binary content detected — press `d` to download.' })
        return
      end
      local ft = vim.filetype.match({ filename = node.name }) or ''
      local lines = format_preview_content(content, ft)
      cache_put_preview(ckey, lines, ft)
      paint_preview(ctx, title, lines, ft)
    end)
  end))
end

-- ============================================================================
-- S3 CRUD Operations (Programmatic + Interactive Drawer Handlers)
-- ============================================================================

local function ensure_writable()
  if state.context().read_only then
    notify('Profile is read-only; write operation blocked', vim.log.levels.WARN)
    return false
  end
  return true
end

local function parent_id_for_key(bucket, key)
  local prefix = (key or ''):match('^(.*/)') or ''
  if prefix ~= '' then
    return 's3::prefix::' .. bucket .. '/' .. prefix
  end
  return 's3::bucket::' .. bucket
end

local function target_location(node)
  if not node then
    return nil, nil, nil
  end
  if node.kind == 'bucket' then
    return node.bucket, '', node.id
  elseif node.kind == 'prefix' then
    return node.bucket, node.prefix or '', node.id
  elseif node.kind == 'object' then
    local prefix = (node.key or ''):match('^(.*/)') or ''
    return node.bucket, prefix, parent_id_for_key(node.bucket, node.key)
  end
  return nil, nil, nil
end

---@param name string
---@return boolean
---@return string?
function M.validate_bucket_name(name)
  if type(name) ~= 'string' or #name < 3 or #name > 63 then
    return false, 'Bucket name must be 3 to 63 characters'
  end
  if not name:match('^[a-z0-9][a-z0-9%.%-]*[a-z0-9]$') or name:find('..', 1, true) then
    return false, 'Bucket name must use lowercase letters, digits, hyphens, or single dots'
  end
  return true
end

M.ops = {}

function M.ops.create_bucket(name, cb)
  local ok, reason = M.validate_bucket_name(name)
  if not ok then
    cb({ message = reason })
    return
  end
  local args = { 's3api', 'create-bucket', '--bucket', name }
  local region = state.context().region
  if region and region ~= '' and region ~= 'us-east-1' then
    vim.list_extend(args, { '--create-bucket-configuration', 'LocationConstraint=' .. region })
  end
  cli.run(args, cb)
end

function M.ops.create_object(bucket, key, cb)
  cli.run({ 's3api', 'put-object', '--bucket', bucket, '--key', key }, cb)
end

function M.ops.upload(local_path, bucket, key_or_prefix, recursive, cb)
  local uri = 's3://' .. bucket .. '/' .. key_or_prefix
  local args = { 's3', 'cp', local_path, uri }
  if recursive then
    table.insert(args, '--recursive')
  end
  cli.run(args, { raw = true }, cb)
end

function M.ops.download(bucket, key_or_prefix, local_dest, recursive, cb)
  local uri = key_or_prefix ~= '' and ('s3://' .. bucket .. '/' .. key_or_prefix) or ('s3://' .. bucket .. '/')
  local args = { 's3', 'cp', uri, local_dest }
  if recursive then
    table.insert(args, '--recursive')
  end
  cli.run(args, { raw = true }, cb)
end

function M.ops.delete_object(bucket, key, cb)
  cli.run({ 's3api', 'delete-object', '--bucket', bucket, '--key', key }, cb)
end

function M.ops.delete_prefix(bucket, prefix, cb)
  cli.run({ 's3', 'rm', 's3://' .. bucket .. '/' .. prefix, '--recursive' }, { raw = true }, cb)
end

function M.ops.delete_bucket(bucket, force, cb)
  local args = { 's3', 'rb', 's3://' .. bucket }
  if force then
    table.insert(args, '--force')
  end
  cli.run(args, { raw = true }, cb)
end

function M.ops.move(src_uri, dst_uri, recursive, cb)
  local args = { 's3', 'mv', src_uri, dst_uri }
  if recursive then
    table.insert(args, '--recursive')
  end
  cli.run(args, { raw = true }, cb)
end

function M.ops.copy(src_uri, dst_uri, recursive, cb)
  local args = { 's3', 'cp', src_uri, dst_uri }
  if recursive then
    table.insert(args, '--recursive')
  end
  cli.run(args, { raw = true }, cb)
end

local function sibling_exists(drawer, parent_id, name, is_prefix, ignore_name)
  if not name or name == '' or name == ignore_name then
    return false
  end
  local children = drawer.get_cached(parent_id) or {}
  for _, child in ipairs(children) do
    if is_prefix and child.kind == 'prefix' and child.name == name then
      return true
    end
    if not is_prefix and child.kind == 'object' and child.name == name then
      return true
    end
  end
  return false
end

function M.create(node, drawer, picker_ref)
  if not ensure_writable() then
    return
  end
  local win = drawer.list_win(picker_ref)

  if node.kind == 'service' then
    inline_input.open({
      prompt = 'New S3 bucket',
      win = win,
      row_offset = 1,
      exists = function(val)
        for _, child in ipairs(drawer.get_cached('s3::root') or {}) do
          if child.name == val then
            return true
          end
        end
        return false
      end,
      on_confirm = function(name)
        M.ops.create_bucket(name, function(err)
          if err then
            notify(err.message, vim.log.levels.ERROR)
            return
          end
          notify('Created bucket s3://' .. name)
          drawer.refresh_node_id('s3::root')
        end)
      end,
    })
    return
  end

  local bucket, prefix, refresh_id = target_location(node)
  if not bucket then
    return
  end

  inline_input.open({
    prompt = ('New folder in %s/%s'):format(bucket, prefix),
    win = win,
    row_offset = 1,
    exists = function(val)
      local clean = val:gsub('^/+', ''):gsub('/+$', '')
      return sibling_exists(drawer, refresh_id, clean, true)
    end,
    on_confirm = function(input)
      local folder = input:gsub('^/+', ''):gsub('/+$', '')
      if folder == '' then
        return
      end
      local key = prefix .. folder .. '/'
      M.ops.create_object(bucket, key, function(err)
        if err then
          notify(err.message, vim.log.levels.ERROR)
          return
        end
        notify(('Created folder s3://%s/%s'):format(bucket, key))
        drawer.refresh_node_id(refresh_id)
      end)
    end,
  })
end

function M.create_file(node, drawer, picker_ref)
  if not ensure_writable() then
    return
  end
  local bucket, prefix, refresh_id = target_location(node)
  if not bucket then
    notify('Select a bucket or folder to create a file in', vim.log.levels.WARN)
    return
  end

  inline_input.open({
    prompt = ('New file in %s/%s'):format(bucket, prefix),
    win = drawer.list_win(picker_ref),
    row_offset = 1,
    exists = function(val)
      local clean = val:gsub('^/+', '')
      return sibling_exists(drawer, refresh_id, clean, false)
    end,
    on_confirm = function(input)
      local rel = input:gsub('^/+', '')
      if rel == '' or rel:sub(-1) == '/' then
        return
      end
      local key = prefix .. rel
      M.ops.create_object(bucket, key, function(err)
        if err then
          notify(err.message, vim.log.levels.ERROR)
          return
        end
        notify(('Created s3://%s/%s'):format(bucket, key))
        for _, id in ipairs(M.ancestor_node_ids(bucket, key)) do
          drawer.refresh_node_id(id)
        end
        local base = key:match('([^/]+)$') or key
        M.edit({ kind = 'object', bucket = bucket, key = key, name = base, size = 0 }, drawer)
      end)
    end,
  })
end

function M.rename(node, drawer, picker_ref)
  if not ensure_writable() then
    return
  end
  if node.kind ~= 'object' and node.kind ~= 'prefix' then
    return
  end

  local is_prefix = node.kind == 'prefix'
  local prefix = is_prefix and ((node.prefix:gsub('/$', '')):match('^(.*/)') or '')
    or ((node.key or ''):match('^(.*/)') or '')
  local parent_id = prefix ~= '' and ('s3::prefix::' .. node.bucket .. '/' .. prefix)
    or ('s3::bucket::' .. node.bucket)

  inline_input.open({
    prompt = 'Rename',
    default = node.name,
    win = drawer.list_win(picker_ref),
    row_offset = 0,
    exists = function(val)
      local clean = val:gsub('^/+', ''):gsub('/+$', '')
      return sibling_exists(drawer, parent_id, clean, is_prefix, node.name)
    end,
    on_confirm = function(input)
      local name = input:gsub('^/+', ''):gsub('/+$', '')
      if name == '' or name == node.name then
        return
      end
      local dst_key = is_prefix and (prefix .. name .. '/') or (prefix .. name)
      local dst_uri = 's3://' .. node.bucket .. '/' .. dst_key
      M.ops.move(s3_uri(node), dst_uri, is_prefix, function(err)
        if err then
          notify(err.message, vim.log.levels.ERROR)
          return
        end
        notify(('Renamed -> %s'):format(dst_uri))
        for _, id in ipairs(M.ancestor_node_ids(node.bucket, dst_key)) do
          drawer.refresh_node_id(id)
        end
      end)
    end,
  })
end

--- Run async operations over `items` with bounded concurrency.
---@param items table[]
---@param concurrency integer
---@param worker fun(item: any, cb: fun(err: table|nil))
---@param on_done fun(ok_count: integer, errors: string[])
function M.run_batch(items, concurrency, worker, on_done)
  local total = #(items or {})
  if total == 0 then
    on_done(0, {})
    return
  end
  local limit = math.max(1, concurrency or 4)
  local next_idx = 1
  local finished = 0
  local ok_count = 0
  local errors = {}

  local function pump()
    while next_idx <= total and (next_idx - 1 - finished) < limit do
      local idx = next_idx
      next_idx = next_idx + 1
      worker(items[idx], function(err)
        finished = finished + 1
        if err then
          table.insert(errors, err.message or tostring(err))
        else
          ok_count = ok_count + 1
        end
        if finished >= total then
          on_done(ok_count, errors)
        else
          pump()
        end
      end)
    end
  end

  pump()
end

function M.upload(node, drawer)
  if not ensure_writable() then
    return
  end
  local bucket, prefix, refresh_id = target_location(node)
  if not bucket then
    notify('Select a bucket or folder to upload into', vim.log.levels.WARN)
    return
  end

  drawer.pick_local({
    title = ('UP %s/%s (<C-x> multi)'):format(bucket, prefix),
    cwd = vim.fn.getcwd(),
    multi = true,
    on_select = function(selections, list_win, done)
      if type(selections) ~= 'table' or #selections == 0 then
        done()
        return
      end

      -- Multi-file / multi-folder upload
      if #selections > 1 then
        local collisions = 0
        for _, sel in ipairs(selections) do
          local base = vim.fn.fnamemodify(sel.path:gsub('/+$', ''), ':t')
          if sibling_exists(drawer, refresh_id, base, sel.is_dir) then
            collisions = collisions + 1
          end
        end
        local warn = collisions > 0 and (' (%d will overwrite existing!)'):format(collisions) or ''
        local choice = vim.fn.confirm(
          ('Upload %d items to s3://%s/%s?%s'):format(#selections, bucket, prefix, warn),
          '&Yes\n&No',
          2
        )
        done()
        if choice ~= 1 then
          return
        end
        notify(('Uploading %d items -> s3://%s/%s ...'):format(#selections, bucket, prefix))
        M.run_batch(selections, 4, function(sel, cb)
          local clean = sel.path:gsub('/+$', '')
          local base = vim.fn.fnamemodify(clean, ':t')
          local dest_key = sel.is_dir and (prefix .. base .. '/') or (prefix .. base)
          M.ops.upload(clean, bucket, dest_key, sel.is_dir, cb)
        end, function(ok_cnt, errs)
          if #errs > 0 then
            notify(('Uploaded %d/%d (%d failed: %s)'):format(ok_cnt, #selections, #errs, errs[1]), vim.log.levels.WARN)
          else
            notify(('Uploaded %d/%d items -> s3://%s/%s'):format(ok_cnt, #selections, bucket, prefix))
          end
          for _, id in ipairs(M.ancestor_node_ids(bucket, prefix .. 'x')) do
            drawer.refresh_node_id(id)
          end
        end)
        return
      end

      -- Single item: keep inline rename + live overwrite warning
      local sel = selections[1]
      local clean = sel.path:gsub('/+$', '')
      local base = vim.fn.fnamemodify(clean, ':t')
      inline_input.open({
        prompt = ('Upload to %s/%s'):format(bucket, prefix),
        default = base,
        win = list_win,
        row_offset = 0,
        exists = function(val)
          local name = val:gsub('^/+', ''):gsub('/+$', '')
          return sibling_exists(drawer, refresh_id, name, sel.is_dir)
        end,
        on_cancel = done,
        on_confirm = function(input)
          local name = input:gsub('^/+', ''):gsub('/+$', '')
          done()
          if name == '' then
            return
          end
          local dest_key = sel.is_dir and (prefix .. name .. '/') or (prefix .. name)
          notify(('Uploading %s -> s3://%s/%s ...'):format(base, bucket, dest_key))
          M.ops.upload(clean, bucket, dest_key, sel.is_dir, function(err)
            if err then
              notify(err.message, vim.log.levels.ERROR)
              return
            end
            notify(('Uploaded s3://%s/%s'):format(bucket, dest_key))
            for _, id in ipairs(M.ancestor_node_ids(bucket, dest_key)) do
              drawer.refresh_node_id(id)
            end
          end)
        end,
      })
    end,
  })
end

function M.download(node, drawer, picker)
  local targets = {}
  for _, n in ipairs(drawer.selected_nodes(picker, node)) do
    if n.kind == 'object' or n.kind == 'prefix' or n.kind == 'bucket' then
      table.insert(targets, n)
    end
  end
  if #targets == 0 then
    return
  end

  local start_dir = (config.get().s3.download_dir or vim.fn.getcwd()):gsub('/+$', '')

  -- Multi-download: pick local directory once and download all selected items concurrently
  if #targets > 1 then
    drawer.pick_local({
      title = ('DL %d items -> pick folder'):format(#targets),
      cwd = start_dir,
      allow_mkdir = true,
      on_select = function(sel, _, done)
        local dir = sel.is_dir and sel.path:gsub('/+$', '') or vim.fn.fnamemodify(sel.path, ':h')
        local choice = vim.fn.confirm(
          ('Download %d S3 items into %s/?'):format(#targets, dir),
          '&Yes\n&No',
          1
        )
        done()
        if choice ~= 1 then
          return
        end
        vim.fn.mkdir(dir, 'p')
        notify(('Downloading %d items -> %s/ ...'):format(#targets, dir))
        M.run_batch(targets, 4, function(n, cb)
          local name = n.kind == 'bucket' and n.bucket or n.name
          local dest = dir .. '/' .. name
          local key_or_prefix = n.kind == 'object' and n.key or (n.kind == 'prefix' and n.prefix or '')
          M.ops.download(n.bucket, key_or_prefix, dest, n.kind ~= 'object', cb)
        end, function(ok_cnt, errs)
          drawer.clear_selected(picker)
          if #errs > 0 then
            notify(('Downloaded %d/%d (%d failed: %s)'):format(ok_cnt, #targets, #errs, errs[1]), vim.log.levels.WARN)
          else
            notify(('Downloaded %d/%d items -> %s/'):format(ok_cnt, #targets, dir))
          end
        end)
      end,
    })
    return
  end

  local single = targets[1]
  drawer.pick_local({
    title = ('DL %s'):format(single.name),
    cwd = start_dir,
    allow_mkdir = true,
    on_select = function(sel, list_win, done)
      local dir = sel.is_dir and sel.path:gsub('/+$', '') or vim.fn.fnamemodify(sel.path, ':h')
      local default_name = single.kind == 'bucket' and single.bucket or single.name
      inline_input.open({
        prompt = ('Save in %s/'):format(vim.fn.fnamemodify(dir, ':t')),
        default = default_name,
        win = list_win,
        row_offset = 0,
        exists = function(val)
          local clean = val:gsub('^/+', ''):gsub('/+$', '')
          return clean ~= '' and vim.uv.fs_stat(dir .. '/' .. clean) ~= nil
        end,
        on_cancel = done,
        on_confirm = function(input)
          local name = input:gsub('^/+', ''):gsub('/+$', '')
          done()
          if name == '' then
            return
          end
          vim.fn.mkdir(dir, 'p')
          local dest = dir .. '/' .. name
          local key_or_prefix = single.kind == 'object' and single.key
            or (single.kind == 'prefix' and single.prefix or '')
          local recursive = single.kind ~= 'object'

          notify(('Downloading %s -> %s ...'):format(s3_uri(single), dest))
          M.ops.download(single.bucket, key_or_prefix, dest, recursive, function(err)
            if err then
              notify(err.message, vim.log.levels.ERROR)
              return
            end
            notify('Downloaded to ' .. dest)
          end)
        end,
      })
    end,
  })
end

function M.delete(node, drawer, picker)
  if not ensure_writable() then
    return
  end

  local targets = {}
  for _, n in ipairs(drawer.selected_nodes(picker, node)) do
    if n.kind == 'object' or n.kind == 'prefix' then
      table.insert(targets, n)
    end
  end
  if #targets > 1 then
    local choice = vim.fn.confirm(
      ('Delete %d selected S3 items (including any folders recursively)?'):format(#targets),
      '&Yes\n&No',
      2
    )
    if choice ~= 1 then
      return
    end
    notify(('Deleting %d items...'):format(#targets))
    local parents = {}
    M.run_batch(targets, 4, function(n, cb)
      if n.kind == 'prefix' then
        local trimmed = n.prefix:gsub('/$', '')
        local pfx = trimmed:match('^(.*/)') or ''
        local pid = pfx ~= '' and ('s3::prefix::' .. n.bucket .. '/' .. pfx) or ('s3::bucket::' .. n.bucket)
        parents[pid] = true
        M.ops.delete_prefix(n.bucket, n.prefix, cb)
      else
        parents[parent_id_for_key(n.bucket, n.key)] = true
        M.ops.delete_object(n.bucket, n.key, cb)
      end
    end, function(ok_cnt, errs)
      drawer.clear_selected(picker)
      if #errs > 0 then
        notify(('Deleted %d/%d (%d failed: %s)'):format(ok_cnt, #targets, #errs, errs[1]), vim.log.levels.WARN)
      else
        notify(('Deleted %d/%d items'):format(ok_cnt, #targets))
      end
      for pid in pairs(parents) do
        drawer.refresh_node_id(pid)
      end
    end)
    return
  end

  if node.kind == 'object' then
    local choice = vim.fn.confirm(('Delete %s?'):format(s3_uri(node)), '&Yes\n&No', 2)
    if choice ~= 1 then
      return
    end
    M.ops.delete_object(node.bucket, node.key, function(err)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      notify('Deleted ' .. s3_uri(node))
      drawer.refresh_node_id(parent_id_for_key(node.bucket, node.key))
    end)
    return
  end

  if node.kind == 'prefix' then
    local choice = vim.fn.confirm(
      ('Recursively delete %s and ALL objects inside?'):format(s3_uri(node)),
      '&Yes\n&No',
      2
    )
    if choice ~= 1 then
      return
    end
    local trimmed = node.prefix:gsub('/$', '')
    local parent_prefix = trimmed:match('^(.*/)') or ''
    local parent_id = parent_prefix ~= '' and ('s3::prefix::' .. node.bucket .. '/' .. parent_prefix)
      or ('s3::bucket::' .. node.bucket)
    M.ops.delete_prefix(node.bucket, node.prefix, function(err)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      notify('Deleted prefix ' .. s3_uri(node))
      drawer.refresh_node_id(parent_id)
    end)
    return
  end

  if node.kind == 'bucket' then
    vim.ui.input({ prompt = ('Type bucket name `%s` to delete: '):format(node.bucket) }, function(input)
      if vim.trim(input or '') ~= node.bucket then
        notify('Bucket deletion cancelled', vim.log.levels.INFO)
        return
      end
      M.ops.delete_bucket(node.bucket, false, function(err)
        if not err then
          notify('Deleted bucket s3://' .. node.bucket)
          drawer.refresh_node_id('s3::root')
          return
        end
        if err.raw and err.raw:lower():find('bucketnotempty', 1, true) then
          local force = vim.fn.confirm(
            ('Bucket `%s` is not empty. Force delete bucket AND all objects?'):format(node.bucket),
            '&Yes\n&No',
            2
          )
          if force ~= 1 then
            return
          end
          M.ops.delete_bucket(node.bucket, true, function(ferr)
            if ferr then
              notify(ferr.message, vim.log.levels.ERROR)
              return
            end
            notify('Force-deleted bucket s3://' .. node.bucket)
            drawer.refresh_node_id('s3::root')
          end)
        else
          notify(err.message, vim.log.levels.ERROR)
        end
      end)
    end)
  end
end

--- Return bucket + every intermediate prefix node ID for a key so new folders always refresh.
---@param bucket string
---@param key string
---@return string[]
function M.ancestor_node_ids(bucket, key)
  local ids = { 's3::bucket::' .. bucket }
  local clean = (key or ''):gsub('/+$', '')
  local parent = clean:match('^(.*/)') or ''
  local acc = ''
  for part in parent:gmatch('([^/]+)/') do
    acc = acc .. part .. '/'
    table.insert(ids, 's3::prefix::' .. bucket .. '/' .. acc)
  end
  return ids
end

local function refresh_ancestors(drawer, bucket, key)
  for _, id in ipairs(M.ancestor_node_ids(bucket, key)) do
    drawer.refresh_node_id(id)
  end
end

local function pick_destination(action_label, node, drawer, on_select)
  local is_prefix = node.kind == 'prefix'
  local expand_ids = { 's3::root' }
  vim.list_extend(expand_ids, M.ancestor_node_ids(node.bucket, is_prefix and node.prefix or node.key))
  local focus_id = expand_ids[#expand_ids]

  drawer.pick_s3_destination({
    title = ('%s [%s]'):format(action_label:upper(), node.name),
    expand_ids = expand_ids,
    focus_id = focus_id,
    on_create = function(target_node, picker_ref)
      M.create(target_node, drawer, picker_ref)
    end,
    on_select = function(picked, list_win, done)
      local dst_bucket, dst_prefix, parent_id = target_location(picked)
      if not dst_bucket then
        done()
        return
      end
      local default_name = picked.kind == 'object' and picked.name or node.name
      local row_offset = picked.kind == 'object' and 0 or 1

      inline_input.open({
        prompt = ('%s -> %s/%s'):format(action_label, dst_bucket, dst_prefix),
        default = default_name,
        win = list_win,
        row_offset = row_offset,
        exists = function(val)
          local clean = val:gsub('^/+', ''):gsub('/+$', '')
          return sibling_exists(drawer, parent_id, clean, is_prefix)
        end,
        on_cancel = done,
        on_confirm = function(input)
          local name = input:gsub('^/+', ''):gsub('/+$', '')
          done()
          if name == '' then
            return
          end
          local dst_key = is_prefix and (dst_prefix .. name .. '/') or (dst_prefix .. name)
          local dst_uri = 's3://' .. dst_bucket .. '/' .. dst_key
          on_select(dst_bucket, dst_key, dst_uri)
        end,
      })
    end,
  })
end

local function batch_transfer(verb, op_fn, targets, drawer, picker)
  local first = targets[1]
  local expand_ids = { 's3::root' }
  vim.list_extend(expand_ids, M.ancestor_node_ids(first.bucket, first.kind == 'prefix' and first.prefix or first.key))
  drawer.pick_s3_destination({
    title = ('%s %d items -> pick folder'):format(verb:upper(), #targets),
    expand_ids = expand_ids,
    focus_id = expand_ids[#expand_ids],
    on_create = function(target_node, picker_ref)
      M.create(target_node, drawer, picker_ref)
    end,
    on_select = function(picked, _, done)
      local dst_bucket, dst_prefix = target_location(picked)
      done()
      if not dst_bucket then
        return
      end
      local choice = vim.fn.confirm(
        ('%s %d items to s3://%s/%s?'):format(verb, #targets, dst_bucket, dst_prefix),
        '&Yes\n&No',
        1
      )
      if choice ~= 1 then
        return
      end
      notify(('%s %d items -> s3://%s/%s ...'):format(verb, #targets, dst_bucket, dst_prefix))
      M.run_batch(targets, 4, function(n, cb)
        local is_pfx = n.kind == 'prefix'
        local dst_key = is_pfx and (dst_prefix .. n.name .. '/') or (dst_prefix .. n.name)
        local dst_uri = 's3://' .. dst_bucket .. '/' .. dst_key
        if dst_uri == s3_uri(n) then
          cb(nil)
          return
        end
        op_fn(s3_uri(n), dst_uri, is_pfx, cb)
      end, function(ok_cnt, errs)
        drawer.clear_selected(picker)
        if #errs > 0 then
          notify(('%s %d/%d (%d failed: %s)'):format(verb, ok_cnt, #targets, #errs, errs[1]), vim.log.levels.WARN)
        else
          notify(('%s %d/%d items -> s3://%s/%s'):format(verb, ok_cnt, #targets, dst_bucket, dst_prefix))
        end
        for _, n in ipairs(targets) do
          refresh_ancestors(drawer, n.bucket, n.kind == 'prefix' and n.prefix or n.key)
        end
        refresh_ancestors(drawer, dst_bucket, dst_prefix .. 'x')
      end)
    end,
  })
end

function M.move(node, drawer, picker)
  if not ensure_writable() then
    return
  end
  local targets = {}
  for _, n in ipairs(drawer.selected_nodes(picker, node)) do
    if n.kind == 'object' or n.kind == 'prefix' then
      table.insert(targets, n)
    end
  end
  if #targets == 0 then
    return
  end
  if #targets > 1 then
    batch_transfer('Move', M.ops.move, targets, drawer, picker)
    return
  end

  local single = targets[1]
  local is_prefix = single.kind == 'prefix'
  pick_destination('Move', single, drawer, function(dst_bucket, dst_key, dst_uri)
    if dst_uri == s3_uri(single) then
      return
    end
    M.ops.move(s3_uri(single), dst_uri, is_prefix, function(err)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      notify(('Moved -> %s'):format(dst_uri))
      refresh_ancestors(drawer, single.bucket, is_prefix and single.prefix or single.key)
      refresh_ancestors(drawer, dst_bucket, dst_key)
    end)
  end)
end

function M.copy(node, drawer, picker)
  if not ensure_writable() then
    return
  end
  local targets = {}
  for _, n in ipairs(drawer.selected_nodes(picker, node)) do
    if n.kind == 'object' or n.kind == 'prefix' then
      table.insert(targets, n)
    end
  end
  if #targets == 0 then
    return
  end
  if #targets > 1 then
    batch_transfer('Copy', M.ops.copy, targets, drawer, picker)
    return
  end

  local single = targets[1]
  if single.kind ~= 'object' then
    return
  end

  pick_destination('Copy', single, drawer, function(dst_bucket, dst_key, dst_uri)
    if dst_uri == s3_uri(single) then
      return
    end
    M.ops.copy(s3_uri(single), dst_uri, false, function(err)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      notify(('Copied -> %s'):format(dst_uri))
      refresh_ancestors(drawer, dst_bucket, dst_key)
    end)
  end)
end

return M
