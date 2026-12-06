local aws = require('aws-explorer')
local state = require('aws-explorer.state')
local sm = require('aws-explorer.services.secretsmanager')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

T['build_secret_tree groups slash-prefixed secrets into virtual folders and keeps flat secrets at root'] = function()
  local tree = sm.build_secret_tree({
    { Name = 'prod/database/orders-rds', LastChangedDate = '2026-12-06T10:00:00Z' },
    { Name = 'prod/database/billing-rds', LastChangedDate = '2026-12-06T11:00:00Z' },
    { Name = 'prod/auth/jwt-key', LastChangedDate = '2026-12-06T09:00:00Z' },
    { Name = 'standalone-token', LastChangedDate = '2026-12-06T08:00:00Z' },
  })

  eq(#tree, 2, 'root should have prod/ folder and standalone-token')

  local prod_folder, standalone
  for _, n in ipairs(tree) do
    if n.kind == 'secret_folder' and n.name == 'prod' then
      prod_folder = n
    elseif n.kind == 'secret' and n.name == 'standalone-token' then
      standalone = n
    end
  end

  assert(prod_folder ~= nil, 'expected prod/ folder')
  assert(standalone ~= nil, 'expected standalone-token at root')
  eq(prod_folder.label, 'prod/')
  eq(prod_folder.prefix, 'prod/')
  eq(#prod_folder.children, 2, 'prod/ should have database/ and auth/')

  local db_folder
  for _, c in ipairs(prod_folder.children) do
    if c.name == 'database' then
      db_folder = c
    end
  end
  assert(db_folder ~= nil, 'expected prod/database/ folder')
  eq(db_folder.prefix, 'prod/database/')
  eq(#db_folder.children, 2)
  eq(db_folder.children[1].label, 'orders-rds')
  eq(db_folder.children[1].name, 'prod/database/orders-rds')

  -- Folders pin above secrets
  assert(sm.pin_top(prod_folder) < sm.pin_top(standalone), 'folders must pin above secrets')
end

T['mask_json_value and mask_secret_string preserve JSON keys and mask plaintext'] = function()
  local masked_tbl = sm.mask_json_value({
    host = 'db.internal',
    port = 5432,
    nested = { password = 'super-secret', flags = { true, 'abc' } },
  })
  eq(masked_tbl.host, '••••••••')
  eq(masked_tbl.port, '••••••••')
  eq(masked_tbl.nested.password, '••••••••')
  eq(masked_tbl.nested.flags, { '••••••••', '••••••••' })

  local json_res = sm.mask_secret_string('{"username":"alice","password":"hunter2"}')
  eq(json_res.is_json, true)
  eq(json_res.ft, 'json')
  local joined = table.concat(json_res.lines, '\n')
  assert(joined:find('"username"', 1, true) ~= nil, 'JSON key username must be visible')
  assert(joined:find('"password"', 1, true) ~= nil, 'JSON key password must be visible')
  assert(joined:find('alice', 1, true) == nil, 'JSON value alice must be masked')
  assert(joined:find('hunter2', 1, true) == nil, 'JSON value hunter2 must be masked')

  local plain_res = sm.mask_secret_string('my-raw-api-token')
  eq(plain_res.is_json, false)
  eq(plain_res.ft, 'text')
  assert(plain_res.lines[1]:find('16 chars', 1, true) ~= nil, 'plaintext mask should show char count')
  assert(plain_res.lines[1]:find('my-raw-api-token', 1, true) == nil, 'plaintext secret must be masked')
end

T['format_rotation and format_status handle active, deleted, and rotation states'] = function()
  eq(sm.format_rotation({}), 'Off')
  eq(sm.format_rotation({ RotationEnabled = true }), 'On ⟳')
  eq(sm.format_rotation({ RotationEnabled = true, RotationRules = { AutomaticallyAfterDays = 30 } }), '30d ⟳')

  local st1, hl1 = sm.format_status({})
  eq(st1, 'Active')
  eq(hl1, 'AwsExplorerMeta')

  local st2, hl2 = sm.format_status({ DeletedDate = '2026-12-13T00:00:00Z' })
  eq(st2, 'Deleted')
  eq(hl2, 'DiagnosticWarn')
end

T['read_only profile blocks Secrets Manager mutations'] = function()
  aws.setup({
    profile = 'ro_sm_test',
    profiles = { ro_sm_test = { region = 'eu-west-2', read_only = true } },
  })
  assert(state.context().read_only == true)

  local called = false
  local orig_create = sm.ops.create_secret
  local orig_put = sm.ops.put_secret_value
  local orig_update = sm.ops.update_secret
  local orig_delete = sm.ops.delete_secret
  local orig_rotate = sm.ops.rotate_secret
  local orig_restore = sm.ops.restore_secret

  sm.ops.create_secret = function() called = true end
  sm.ops.put_secret_value = function() called = true end
  sm.ops.update_secret = function() called = true end
  sm.ops.delete_secret = function() called = true end
  sm.ops.rotate_secret = function() called = true end
  sm.ops.restore_secret = function() called = true end

  local snode = { kind = 'secret', name = 'prod/db/creds', deleted_date = '2026-12-13T00:00:00Z' }
  local dummy_drawer = { list_win = function() return 0 end }
  sm.create(snode, dummy_drawer)
  sm.edit(snode, dummy_drawer)
  sm.edit_settings(snode, dummy_drawer)
  sm.delete(snode, dummy_drawer)
  sm.rotate(snode, dummy_drawer)
  sm.restore(snode, dummy_drawer)

  sm.ops.create_secret = orig_create
  sm.ops.put_secret_value = orig_put
  sm.ops.update_secret = orig_update
  sm.ops.delete_secret = orig_delete
  sm.ops.rotate_secret = orig_rotate
  sm.ops.restore_secret = orig_restore

  eq(called, false, 'read_only must block all mutating Secrets Manager actions')
end

T['keymaps never shadow hjkl and progressive l/h force-redraws preview'] = function()
  for _, km in ipairs(sm.keymaps or {}) do
    assert(not vim.tbl_contains({ 'h', 'j', 'k', 'l' }, km.key), 'service keymap must not shadow ' .. tostring(km.key))
  end

  sm.clear_preview_cache()
  local orig_get = sm.ops.get_secret_value
  sm.ops.get_secret_value = function(_, ver_or_cb, cb)
    local fn = type(ver_or_cb) == 'function' and ver_or_cb or cb
    fn(nil, { SecretString = '{"pass":"s3cr3t"}' })
  end

  local rendered_title, force_calls = nil, 0
  local node = { id = 'sm::secret::demo', kind = 'secret', name = 'demo', label = 'demo' }
  local fake_preview = {
    reset = function() end,
    set_title = function(_, t) rendered_title = t end,
    set_lines = function() end,
    highlight = function() end,
    show = function(self, _, opts)
      if opts and opts.force then
        force_calls = force_calls + 1
      end
      sm.preview_in_pane(node, { preview = self })
    end,
  }
  local fake_picker = { preview = fake_preview }

  -- 1st l -> masked
  sm.open(node, nil, fake_picker)
  assert(rendered_title and rendered_title:find('MASKED', 1, true) ~= nil, '1st l should render MASKED')
  eq(force_calls, 1)

  -- 2nd l -> unmasked
  sm.open(node, nil, fake_picker)
  assert(rendered_title and rendered_title:find('UNMASKED', 1, true) ~= nil, '2nd l should render UNMASKED')
  eq(force_calls, 2)

  -- h -> re-masked
  local handled = sm.on_collapse(node, nil, fake_picker)
  eq(handled, true)
  assert(rendered_title and rendered_title:find('MASKED', 1, true) ~= nil, 'h should re-mask')
  eq(force_calls, 3)

  sm.ops.get_secret_value = orig_get
  sm.clear_preview_cache()
end

local function floci_reachable()
  local res = vim.system({ 'curl', '-sf', '--max-time', '1', 'http://localhost:4566/' }):wait()
  return res.code == 0 or res.code == 22
end

local function wait_cb(fn, timeout_ms)
  local done, res_err, res_data = false, nil, nil
  fn(function(err, data)
    res_err = err
    res_data = data
    done = true
  end)
  local ok = vim.wait(timeout_ms or 5000, function()
    return done
  end, 20)
  assert(ok, 'timed out waiting for async callback')
  return res_err, res_data
end

T['full Secrets Manager CRUD lifecycle against local Floci'] = function()
  if not floci_reachable() then
    print('  (skipped: Floci not reachable at localhost:4566)')
    return
  end

  aws.setup({
    profile = 'floci_sm_test',
    profiles = {
      floci_sm_test = {
        endpoint_url = 'http://localhost:4566',
        region = 'us-east-1',
        env = { AWS_ACCESS_KEY_ID = 'test', AWS_SECRET_ACCESS_KEY = 'test' },
      },
    },
  })

  local name = 'test/aws-explorer-' .. tostring(os.time())
  local initial_val = '{"user":"tester","pass":"v1-secret"}'
  local updated_val = '{"user":"tester","pass":"v2-secret"}'

  local cerr, created = wait_cb(function(cb)
    sm.ops.create_secret(name, initial_val, 'integration test secret', cb)
  end)
  assert(cerr == nil, 'create_secret failed: ' .. tostring(cerr and cerr.message))
  assert(created and created.ARN, 'expected ARN from create_secret')

  local ok, run_err = pcall(function()
    local lerr, listed = wait_cb(function(cb)
      sm.ops.list_secrets(nil, cb)
    end)
    assert(lerr == nil, 'list_secrets failed: ' .. tostring(lerr and lerr.message))
    local found = false
    for _, s in ipairs((listed and listed.SecretList) or {}) do
      if s.Name == name then
        found = true
        break
      end
    end
    assert(found, 'created secret should appear in list_secrets')

    local gerr, got = wait_cb(function(cb)
      sm.ops.get_secret_value(name, cb)
    end)
    assert(gerr == nil, 'get_secret_value failed: ' .. tostring(gerr and gerr.message))
    eq(got.SecretString, initial_val)

    local perr = wait_cb(function(cb)
      sm.ops.put_secret_value(name, updated_val, cb)
    end)
    assert(perr == nil, 'put_secret_value failed: ' .. tostring(perr and perr.message))

    local gerr2, got2 = wait_cb(function(cb)
      sm.ops.get_secret_value(name, cb)
    end)
    assert(gerr2 == nil, 'get_secret_value after put failed: ' .. tostring(gerr2 and gerr2.message))
    eq(got2.SecretString, updated_val)

    local verr, versions = wait_cb(function(cb)
      sm.ops.list_versions(name, cb)
    end)
    assert(verr == nil, 'list_versions failed: ' .. tostring(verr and verr.message))
    assert(versions and versions.Versions and #versions.Versions >= 1, 'expected at least 1 version')
  end)

  wait_cb(function(cb)
    sm.ops.delete_secret(name, { force = true }, cb)
  end)

  if not ok then
    error(run_err, 2)
  end
end

return T
