local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')
local icons = require('aws-explorer.ui.icons')
local popup = require('aws-explorer.ui.popup')
local picker = require('aws-explorer.ui.picker')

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

function M.create(node, drawer)
  if not ensure_writable() then
    return
  end

  if node.kind == 'service' then
    vim.ui.input({ prompt = 'New S3 bucket name: ' }, function(input)
      local name = input and vim.trim(input) or ''
      if name == '' then
        return
      end
      M.ops.create_bucket(name, function(err)
        if err then
          notify(err.message, vim.log.levels.ERROR)
          return
        end
        notify('Created bucket s3://' .. name)
        drawer.refresh_node_id('s3::root')
      end)
    end)
    return
  end

  local bucket, prefix, refresh_id = target_location(node)
  if not bucket then
    return
  end

  vim.ui.input({ prompt = ('New folder in s3://%s/%s: '):format(bucket, prefix) }, function(input)
    local folder = input and vim.trim(input):gsub('^/+', ''):gsub('/+$', '') or ''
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
  end)
end

function M.create_file(node, drawer)
  if not ensure_writable() then
    return
  end
  local bucket, prefix, refresh_id = target_location(node)
  if not bucket then
    notify('Select a bucket or folder to create a file in', vim.log.levels.WARN)
    return
  end

  vim.ui.input({ prompt = ('New file in s3://%s/%s: '):format(bucket, prefix) }, function(input)
    local rel = input and vim.trim(input):gsub('^/+', '') or ''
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
      drawer.refresh_node_id(refresh_id)
      local base = key:match('([^/]+)$') or key
      M.edit({ kind = 'object', bucket = bucket, key = key, name = base, size = 0 }, drawer)
    end)
  end)
end

local function list_local_entries(dir, dirs_only)
  local dirs, files = {}, {}
  local handle = vim.uv.fs_scandir(dir)
  if handle then
    while true do
      local name, ftype = vim.uv.fs_scandir_next(handle)
      if not name then
        break
      end
      local full = (dir == '/' and '' or dir) .. '/' .. name
      if ftype == 'directory' then
        table.insert(dirs, {
          label = icons.glyphs.folder_closed .. ' ' .. name .. '/',
          value = full,
          is_dir = true,
        })
      elseif not dirs_only then
        local icon = icons.for_file(name)
        table.insert(files, {
          label = icon .. ' ' .. name,
          value = full,
          is_dir = false,
        })
      end
    end
  end
  table.sort(dirs, function(a, b)
    return a.value < b.value
  end)
  table.sort(files, function(a, b)
    return a.value < b.value
  end)
  vim.list_extend(dirs, files)
  return dirs
end

local function local_parent_path(path)
  local clean = path:gsub('/+$', '')
  if clean == '' or clean == '/' then
    return nil
  end
  local parent = vim.fn.fnamemodify(clean, ':h')
  return parent ~= clean and parent or nil
end

function M.upload(node, drawer)
  if not ensure_writable() then
    return
  end
  local bucket, prefix = target_location(node)
  if not bucket then
    notify('Select a bucket or folder to upload into', vim.log.levels.WARN)
    return
  end

  local start_dir = vim.fn.getcwd():gsub('/+$', '')
  picker.browse({
    title = ('Upload to s3://%s/%s'):format(bucket, prefix),
    start_path = start_dir,
    select_current_label = function(path)
      return '[✓] Upload this folder (' .. vim.fn.fnamemodify(path, ':t') .. '/)'
    end,
    load = function(dir, cb)
      cb(nil, list_local_entries(dir, false))
    end,
    parent_path = local_parent_path,
    on_select = function(item)
      local clean = item.value:gsub('/+$', '')
      local is_dir = item.is_dir == true
      local base = vim.fn.fnamemodify(clean, ':t')

      vim.ui.input({
        prompt = ('Upload %s to s3://%s/%s — name: '):format(base, bucket, prefix),
        default = base,
      }, function(input)
        local name = input and vim.trim(input):gsub('^/+', ''):gsub('/+$', '') or ''
        if name == '' then
          return
        end
        local dest_key = is_dir and (prefix .. name .. '/') or (prefix .. name)
        notify(('Uploading %s -> s3://%s/%s ...'):format(base, bucket, dest_key))

        M.ops.upload(clean, bucket, dest_key, is_dir, function(err)
          if err then
            notify(err.message, vim.log.levels.ERROR)
            return
          end
          notify(('Uploaded s3://%s/%s'):format(bucket, dest_key))
          for _, id in ipairs(M.ancestor_node_ids(bucket, dest_key)) do
            drawer.refresh_node_id(id)
          end
        end)
      end)
    end,
  })
end

function M.download(node)
  if node.kind ~= 'object' and node.kind ~= 'prefix' and node.kind ~= 'bucket' then
    return
  end
  local start_dir = (config.get().s3.download_dir or vim.fn.getcwd()):gsub('/+$', '')
  picker.browse({
    title = 'Download ' .. node.name,
    start_path = start_dir,
    select_current_label = function(path)
      return '[✓] Download into ' .. path
    end,
    load = function(dir, cb)
      cb(nil, list_local_entries(dir, true))
    end,
    parent_path = local_parent_path,
    on_create_dir = function(dir, refresh)
      vim.ui.input({ prompt = 'New local folder in ' .. dir .. '/: ' }, function(input)
        local name = input and vim.trim(input):gsub('^/+', ''):gsub('/+$', '') or ''
        if name == '' then
          return
        end
        local created = dir .. '/' .. name
        vim.fn.mkdir(created, 'p')
        refresh(created)
      end)
    end,
    on_select = function(item)
      local dir = item.value:gsub('/+$', '')
      vim.fn.mkdir(dir, 'p')

      local key_or_prefix, dest, recursive
      if node.kind == 'object' then
        key_or_prefix = node.key
        dest = dir .. '/' .. node.name
        recursive = false
      elseif node.kind == 'prefix' then
        key_or_prefix = node.prefix
        dest = dir .. '/' .. node.name
        recursive = true
      else
        key_or_prefix = ''
        dest = dir .. '/' .. node.bucket
        recursive = true
      end

      notify(('Downloading %s -> %s ...'):format(s3_uri(node), dest))
      M.ops.download(node.bucket, key_or_prefix, dest, recursive, function(err)
        if err then
          notify(err.message, vim.log.levels.ERROR)
          return
        end
        notify('Downloaded to ' .. dest)
      end)
    end,
  })
end

function M.delete(node, drawer)
  if not ensure_writable() then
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

local function split_s3_browser_path(path)
  if not path or path == '' then
    return nil, ''
  end
  local bucket, prefix = path:match('^([^/]+)/(.*)$')
  if not bucket then
    return path, ''
  end
  return bucket, prefix
end

local function s3_browser_parent(path)
  if not path or path == '' then
    return nil
  end
  local bucket, prefix = split_s3_browser_path(path)
  if prefix == '' then
    return '' -- up from bucket root -> all S3 buckets
  end
  local trimmed = prefix:gsub('/$', '')
  local up_prefix = trimmed:match('^(.*/)') or ''
  return bucket .. '/' .. up_prefix
end

local function list_s3_browser_items(path, current_bucket, cb)
  if path == '' then
    cli.run({ 's3api', 'list-buckets' }, function(err, data)
      if err then
        cb(err.message, nil)
        return
      end
      local buckets = {}
      for _, b in ipairs((data and data.Buckets) or {}) do
        table.insert(buckets, b.Name)
      end
      table.sort(buckets, function(a, b)
        if a == current_bucket then
          return true
        end
        if b == current_bucket then
          return false
        end
        return a < b
      end)
      local items = {}
      for _, name in ipairs(buckets) do
        local suffix = name == current_bucket and ' (current)' or ''
        table.insert(items, {
          label = icons.glyphs.bucket .. ' ' .. name .. suffix,
          value = name .. '/',
          is_dir = true,
        })
      end
      cb(nil, items)
    end)
    return
  end

  local bucket, prefix = split_s3_browser_path(path)
  local args = { 's3api', 'list-objects-v2', '--bucket', bucket, '--delimiter', '/' }
  if prefix ~= '' then
    vim.list_extend(args, { '--prefix', prefix })
  end
  cli.run(args, function(err, data)
    if err then
      cb(err.message, nil)
      return
    end
    local items = {}
    local folders = {}
    for _, p in ipairs((data and data.CommonPrefixes) or {}) do
      if p.Prefix and p.Prefix ~= prefix then
        table.insert(folders, p.Prefix)
      end
    end
    table.sort(folders)
    for _, f in ipairs(folders) do
      local base = f:gsub('/$', ''):match('([^/]+)$') or f
      table.insert(items, {
        label = icons.glyphs.folder_closed .. ' ' .. base .. '/',
        value = bucket .. '/' .. f,
        is_dir = true,
      })
    end

    local files = {}
    for _, obj in ipairs((data and data.Contents) or {}) do
      if obj.Key and obj.Key ~= prefix then
        table.insert(files, obj)
      end
    end
    table.sort(files, function(a, b)
      return a.Key < b.Key
    end)
    for _, obj in ipairs(files) do
      local base = obj.Key:match('([^/]+)$') or obj.Key
      local icon = icons.for_file(base)
      table.insert(items, {
        label = icon .. ' ' .. base,
        value = bucket .. '/' .. prefix,
        is_dir = false,
        existing_name = base,
      })
    end
    cb(nil, items)
  end)
end

--- Unified S3 floating browser for Move/Copy:
--- Starts in the node's current folder; h walks up (folder -> bucket -> all buckets);
--- l enters buckets/folders or selects `[✓] Select here` / existing file (with overwrite warning).
---@param action_label string
---@param node table
---@param on_select fun(dst_bucket: string, dst_key: string, dst_uri: string)
local function pick_destination(action_label, node, on_select)
  local is_prefix = node.kind == 'prefix'
  local cur_prefix = ''
  if is_prefix then
    local trimmed = (node.prefix or ''):gsub('/$', '')
    cur_prefix = trimmed:match('^(.*/)') or ''
  else
    cur_prefix = (node.key or ''):match('^(.*/)') or ''
  end

  local function prompt_name(bucket, prefix, existing_name)
    local location = 's3://' .. bucket .. '/' .. prefix
    local default_val = existing_name or node.name
    local prompt = existing_name
        and ('WARNING: keeping "%s" will OVERWRITE %s%s! Name: '):format(existing_name, location, existing_name)
      or ('%s to %s — name: '):format(action_label, location)

    vim.ui.input({
      prompt = prompt,
      default = default_val,
    }, function(input)
      local name = input and vim.trim(input):gsub('^/+', ''):gsub('/+$', '') or ''
      if name == '' then
        return
      end
      local dst_key = is_prefix and (prefix .. name .. '/') or (prefix .. name)
      local dst_uri = 's3://' .. bucket .. '/' .. dst_key
      on_select(bucket, dst_key, dst_uri)
    end)
  end

  picker.browse({
    title = action_label,
    start_path = node.bucket .. '/' .. cur_prefix,
    format_title = function(path)
      return path == '' and 'S3 Buckets' or ('s3://' .. path)
    end,
    select_current_label = function(path)
      if path == '' then
        return nil
      end
      return '[✓] Select here (s3://' .. path .. ')'
    end,
    load = function(path, cb)
      list_s3_browser_items(path, node.bucket, cb)
    end,
    parent_path = s3_browser_parent,
    on_create_dir = function(path, refresh)
      if path == '' then
        vim.ui.input({ prompt = 'New S3 bucket name: ' }, function(input)
          local name = input and vim.trim(input) or ''
          if name == '' then
            return
          end
          M.ops.create_bucket(name, function(err)
            if err then
              notify(err.message, vim.log.levels.ERROR)
              return
            end
            refresh(name .. '/')
          end)
        end)
        return
      end
      local bucket, prefix = split_s3_browser_path(path)
      vim.ui.input({ prompt = ('New folder in s3://%s/%s: '):format(bucket, prefix) }, function(folder_in)
        local clean = folder_in and vim.trim(folder_in):gsub('^/+', ''):gsub('/+$', '') or ''
        if clean == '' then
          return
        end
        local new_prefix = prefix .. clean .. '/'
        M.ops.create_object(bucket, new_prefix, function(err)
          if err then
            notify(err.message, vim.log.levels.ERROR)
            return
          end
          refresh(bucket .. '/' .. new_prefix)
        end)
      end)
    end,
    on_select = function(item)
      local bucket, prefix = split_s3_browser_path(item.value)
      if not bucket then
        return
      end
      prompt_name(bucket, prefix, item.existing_name)
    end,
  })
end

function M.move(node, drawer)
  if not ensure_writable() then
    return
  end
  if node.kind ~= 'object' and node.kind ~= 'prefix' then
    return
  end

  local is_prefix = node.kind == 'prefix'
  pick_destination('Move', node, function(dst_bucket, dst_key, dst_uri)
    if dst_uri == s3_uri(node) then
      return
    end
    M.ops.move(s3_uri(node), dst_uri, is_prefix, function(err)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      notify(('Moved -> %s'):format(dst_uri))
      refresh_ancestors(drawer, node.bucket, is_prefix and node.prefix or node.key)
      refresh_ancestors(drawer, dst_bucket, dst_key)
    end)
  end)
end

function M.copy(node, drawer)
  if not ensure_writable() then
    return
  end
  if node.kind ~= 'object' then
    return
  end

  pick_destination('Copy', node, function(dst_bucket, dst_key, dst_uri)
    if dst_uri == s3_uri(node) then
      return
    end
    M.ops.copy(s3_uri(node), dst_uri, false, function(err)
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
