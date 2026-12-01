local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')
local icons = require('aws-explorer.ui.icons')
local popup = require('aws-explorer.ui.popup')

local M = {
  id = 's3',
  name = 'S3',
}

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
    popup.show('S3 Bucket: ' .. node.bucket, {
      'Name:     ' .. node.bucket,
      'Created:  ' .. tostring(node.created or 'unknown'),
      'URI:      ' .. s3_uri(node),
      'ARN:      ' .. s3_arn(node),
    })
    return
  end

  if node.kind == 'object' then
    cli.run({ 's3api', 'head-object', '--bucket', node.bucket, '--key', node.key }, function(err, data)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      data = data or {}
      local size = data.ContentLength or node.size
      popup.show('S3 Object: ' .. node.name, {
        'Bucket:        ' .. node.bucket,
        'Key:           ' .. node.key,
        'Size:          ' .. (size and (icons.format_bytes(size) .. ' (' .. tostring(size) .. ' bytes)') or 'unknown'),
        'Content-Type:  ' .. tostring(data.ContentType or 'unknown'),
        'Last Modified: ' .. tostring(data.LastModified or node.last_modified or 'unknown'),
        'ETag:          ' .. tostring(data.ETag or node.etag or 'unknown'),
        'Storage Class: ' .. tostring(data.StorageClass or node.storage_class or 'STANDARD'),
        'URI:           ' .. s3_uri(node),
        'ARN:           ' .. s3_arn(node),
      })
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
  if state.context().read_only then
    notify('Profile is read-only; upload blocked', vim.log.levels.WARN)
    return
  end

  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local payload = table.concat(lines, '\n') .. '\n'
  local uri = 's3://' .. bucket .. '/' .. key
  local cmd, env = cli.build_cmd({ 's3', 'cp', '-', uri }, { raw = true })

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
      if drawer and drawer.is_open and drawer.is_open() then
        local prefix = key:match('^(.*/)') or ''
        local parent_id = prefix ~= '' and ('s3::prefix::' .. bucket .. '/' .. prefix) or ('s3::bucket::' .. bucket)
        drawer.invalidate(parent_id)
      end
    end)
  end)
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

function M.open(node, drawer)
  if node.kind == 'object' then
    M.preview(node, drawer)
  end
end

return M
