local aws = require('aws-explorer')
local cli = require('aws-explorer.cli')
local s3 = require('aws-explorer.services.s3')

local T = {}

local function await_op(fn)
  local done, got_err, got_data = false, nil, nil
  fn(function(err, data)
    got_err, got_data, done = err, data, true
  end)
  assert(vim.wait(10000, function()
    return done
  end, 20), 'async operation timed out')
  return got_err, got_data
end

local function setup_floci()
  aws.setup({
    profile = 'floci',
    profiles = {
      floci = {
        endpoint_url = 'http://localhost:4566',
        region = 'us-east-1',
        env = { AWS_ACCESS_KEY_ID = 'test', AWS_SECRET_ACCESS_KEY = 'test' },
      },
    },
  })
end

T['validate_bucket_name enforces S3 naming rules'] = function()
  assert(s3.validate_bucket_name('my-test-bucket-123') == true)
  assert(s3.validate_bucket_name('ab') == false)
  assert(s3.validate_bucket_name('Bad_Upper') == false)
  assert(s3.validate_bucket_name('bad..dots') == false)
  assert(s3.validate_bucket_name('-leading-hyphen') == false)
end

T['ancestor_node_ids includes bucket and every intermediate prefix'] = function()
  assert(
    vim.deep_equal(s3.ancestor_node_ids('app-assets', 'a/b/file.json'), {
      's3::bucket::app-assets',
      's3::prefix::app-assets/a/',
      's3::prefix::app-assets/a/b/',
    }),
    'expected bucket + intermediate prefixes'
  )
  assert(
    vim.deep_equal(s3.ancestor_node_ids('app-assets', 'root.txt'), {
      's3::bucket::app-assets',
    }),
    'expected bucket only for root object'
  )
end

T['search_scope narrows search to S3 root (broad), bucket, prefix, or object parent'] = function()
  local root_s = s3.search_scope({ kind = 'service' })
  assert(root_s.kind == 'service' and root_s.broad == true)

  local bkt_s = s3.search_scope({ kind = 'bucket', bucket = 'app-assets' })
  assert(bkt_s.kind == 'bucket' and bkt_s.bucket == 'app-assets' and bkt_s.broad == false)

  local pfx_s = s3.search_scope({ kind = 'prefix', bucket = 'app-assets', prefix = 'config/', name = 'config' })
  assert(pfx_s.kind == 'prefix' and pfx_s.prefix == 'config/' and pfx_s.broad == false)

  local obj_s = s3.search_scope({ kind = 'object', bucket = 'app-assets', key = 'config/app.json' })
  assert(obj_s.kind == 'prefix' and obj_s.prefix == 'config/' and obj_s.broad == false)
end

T['full S3 CRUD lifecycle against local Floci'] = function()
  setup_floci()

  -- Probe Floci; skip cleanly if container is not running
  local probe_err = await_op(function(cb)
    cli.run({ 's3api', 'list-buckets' }, { timeout_ms = 2000 }, cb)
  end)
  if probe_err then
    print('  (skipped: Floci not reachable at localhost:4566)')
    return
  end

  local bucket = 'aws-explorer-it-' .. tostring(os.time())
  local tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp, 'p')
  local src_file = tmp .. '/sample.txt'
  local dl_file = tmp .. '/downloaded.txt'
  vim.fn.writefile({ 'hello from aws-explorer.nvim', 'line 2' }, src_file)

  local ok, run_err = pcall(function()
    -- 1. Create bucket
    local err = await_op(function(cb)
      s3.ops.create_bucket(bucket, cb)
    end)
    assert(err == nil, 'create_bucket failed: ' .. vim.inspect(err))

    -- 2. Create folder marker
    err = await_op(function(cb)
      s3.ops.create_object(bucket, 'docs/', cb)
    end)
    assert(err == nil, 'create folder failed: ' .. vim.inspect(err))

    -- 3. Upload local file
    err = await_op(function(cb)
      s3.ops.upload(src_file, bucket, 'docs/sample.txt', false, cb)
    end)
    assert(err == nil, 'upload failed: ' .. vim.inspect(err))

    -- 4. Copy object
    err = await_op(function(cb)
      s3.ops.copy('s3://' .. bucket .. '/docs/sample.txt', 's3://' .. bucket .. '/docs/copied.txt', false, cb)
    end)
    assert(err == nil, 'copy failed: ' .. vim.inspect(err))

    -- 5. Move / rename copied object
    err = await_op(function(cb)
      s3.ops.move('s3://' .. bucket .. '/docs/copied.txt', 's3://' .. bucket .. '/docs/renamed.txt', false, cb)
    end)
    assert(err == nil, 'move failed: ' .. vim.inspect(err))

    -- 6. Download renamed object and verify contents
    err = await_op(function(cb)
      s3.ops.download(bucket, 'docs/renamed.txt', dl_file, false, cb)
    end)
    assert(err == nil, 'download failed: ' .. vim.inspect(err))
    local lines = vim.fn.readfile(dl_file)
    assert(vim.deep_equal(lines, { 'hello from aws-explorer.nvim', 'line 2' }), 'downloaded content mismatch')

    -- 7. Delete single object
    err = await_op(function(cb)
      s3.ops.delete_object(bucket, 'docs/renamed.txt', cb)
    end)
    assert(err == nil, 'delete_object failed: ' .. vim.inspect(err))

    -- 8. Delete prefix recursively
    err = await_op(function(cb)
      s3.ops.delete_prefix(bucket, 'docs/', cb)
    end)
    assert(err == nil, 'delete_prefix failed: ' .. vim.inspect(err))

    -- 9. Delete now-empty bucket
    err = await_op(function(cb)
      s3.ops.delete_bucket(bucket, false, cb)
    end)
    assert(err == nil, 'delete_bucket failed: ' .. vim.inspect(err))
  end)

  -- Cleanup temp dir and bucket if anything failed midway
  vim.fn.delete(tmp, 'rf')
  if not ok then
    await_op(function(cb)
      s3.ops.delete_bucket(bucket, true, cb)
    end)
    error(run_err, 2)
  end
end

T['format_iso_timestamp formats S3 ISO-8601 dates to YYYY-MM-DD HH:MM:SS'] = function()
  assert(s3.format_iso_timestamp('2026-12-06T08:14:22+00:00') == '2026-12-06 08:14:22')
  assert(s3.format_iso_timestamp('2026-12-06T08:14:22.000Z') == '2026-12-06 08:14:22')
  assert(s3.format_iso_timestamp(nil) == '—')
end

T['is_previewable guards binary extensions and oversized files'] = function()
  local ok1 = s3.is_previewable({ kind = 'object', name = 'manifest.json', size = 200 })
  assert(ok1 == true, 'small json should be previewable')

  local ok2, r2 = s3.is_previewable({ kind = 'object', name = 'orders.parquet.gz', size = 200 })
  assert(ok2 == false and r2:find('Binary', 1, true) ~= nil, 'gz should be blocked')

  local ok3, r3 = s3.is_previewable({ kind = 'object', name = 'huge.csv', size = 500 * 1024 })
  assert(ok3 == false and r3:find('limit', 1, true) ~= nil, 'file > 128KB should be blocked')
end

T['run_batch respects concurrency and drawer.selected_nodes deduplicates selections'] = function()
  local active, max_active = 0, 0
  local done_ok, done_errs = nil, nil
  s3.run_batch({ 'a', 'b', 'c', 'd', 'e' }, 2, function(item, cb)
    active = active + 1
    if active > max_active then
      max_active = active
    end
    vim.defer_fn(function()
      active = active - 1
      if item == 'c' then
        cb({ message = 'boom' })
      else
        cb(nil)
      end
    end, 10)
  end, function(ok_cnt, errs)
    done_ok = ok_cnt
    done_errs = errs
  end)

  vim.wait(1000, function()
    return done_ok ~= nil
  end, 10)
  assert(done_ok == 4, 'expected 4 successes, got ' .. tostring(done_ok))
  assert(#done_errs == 1 and done_errs[1] == 'boom', 'expected 1 error')
  assert(max_active <= 2, 'concurrency must not exceed 2, saw ' .. tostring(max_active))

  local drawer = require('aws-explorer.ui.drawer')
  local fake_picker = {
    closed = false,
    selected = function()
      return {
        { node = { id = 'n1', kind = 'object', name = 'a.txt' } },
        { node = { id = 'n1', kind = 'object', name = 'a.txt' } },
        { node = { id = 'n2', kind = 'loading' } },
        { node = { id = 'n3', kind = 'object', name = 'b.txt' } },
      }
    end,
  }
  local nodes = drawer.selected_nodes(fake_picker, { id = 'fallback', kind = 'object' })
  assert(#nodes == 2, 'expected 2 unique real nodes, got ' .. tostring(#nodes))
  assert(nodes[1].id == 'n1' and nodes[2].id == 'n3')
end

return T
