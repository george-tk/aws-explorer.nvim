local aws = require('aws-explorer')
local state = require('aws-explorer.state')
local cw = require('aws-explorer.services.cloudwatch')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

T['node builders format log groups, streams, and ALARM-first alarms'] = function()
  local lg = cw.make_log_group_node({
    logGroupName = '/aws/lambda/orders',
    retentionInDays = 30,
    storedBytes = 2048,
    creationTime = 1700000000000,
  })
  eq(lg.kind, 'log_group')
  eq(lg.retention_label, '30d')
  eq(lg.stored_label, '2.0 KB')

  local a_alarm = cw.make_alarm_node({ AlarmName = 'z-high-cpu', StateValue = 'ALARM', MetricName = 'CPUUtilization' })
  local a_ok = cw.make_alarm_node({ AlarmName = 'a-healthy', StateValue = 'OK', MetricName = 'CPUUtilization' })
  eq(a_alarm.state_label, '● ALARM')
  eq(a_ok.state_label, '● OK')
  assert(a_alarm.state_rank < a_ok.state_rank, 'ALARM must sort before OK')
end

T['keymaps never shadow hjkl or S sort and read_only blocks mutations'] = function()
  for _, km in ipairs(cw.keymaps or {}) do
    assert(
      not vim.tbl_contains({ 'h', 'j', 'k', 'l', 'S' }, km.key),
      'CloudWatch keymap must not shadow ' .. tostring(km.key)
    )
  end

  aws.setup({
    profile = 'ro_cw_test',
    profiles = { ro_cw_test = { region = 'eu-west-2', read_only = true } },
  })
  assert(state.context().read_only == true)

  local called = false
  local orig_put = cw.ops.put_retention_policy
  local orig_del = cw.ops.delete_log_group
  cw.ops.put_retention_policy = function() called = true end
  cw.ops.delete_log_group = function() called = true end

  local lg = { kind = 'log_group', group_name = '/test/group' }
  cw.set_retention(lg)
  cw.delete(lg)

  cw.ops.put_retention_policy = orig_put
  cw.ops.delete_log_group = orig_del
  eq(called, false, 'read_only must block retention and delete')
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

T['CloudWatch describe_log_groups and describe_alarms work against local Floci'] = function()
  if not floci_reachable() then
    print('  (skipped: Floci not reachable at localhost:4566)')
    return
  end

  aws.setup({
    profile = 'floci_cw_test',
    profiles = {
      floci_cw_test = {
        endpoint_url = 'http://localhost:4566',
        region = 'us-east-1',
        env = { AWS_ACCESS_KEY_ID = 'test', AWS_SECRET_ACCESS_KEY = 'test' },
      },
    },
  })

  local err, data = wait_cb(function(cb)
    cw.ops.describe_log_groups(cb)
  end)
  assert(err == nil, 'describe_log_groups failed: ' .. tostring(err and err.message))
  assert(type(data and data.logGroups) == 'table', 'expected logGroups array')

  local aerr, adata = wait_cb(function(cb)
    cw.ops.describe_alarms(cb)
  end)
  assert(aerr == nil, 'describe_alarms failed: ' .. tostring(aerr and aerr.message))
  assert(type(adata and adata.MetricAlarms) == 'table', 'expected MetricAlarms array')
end

return T
