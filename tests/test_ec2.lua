local aws = require('aws-explorer')
local state = require('aws-explorer.state')
local ec2 = require('aws-explorer.services.ec2')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

T['make_instance_node and make_sg_node parse EC2 metadata and rules cleanly'] = function()
  local inst = ec2.make_instance_node({
    InstanceId = 'i-0123456789abcdef0',
    InstanceType = 't3.medium',
    State = { Name = 'running' },
    PrivateIpAddress = '10.0.1.42',
    PublicIpAddress = '54.12.34.56',
    Placement = { AvailabilityZone = 'eu-west-2a' },
    Tags = { { Key = 'Name', Value = 'web-prod-01' } },
  })
  eq(inst.kind, 'instance')
  eq(inst.name, 'web-prod-01')
  eq(inst.state_label, '● running')
  eq(inst.state_hl, 'DiagnosticOk')
  eq(inst.instance_type, 't3.medium')
  eq(inst.ip, '10.0.1.42')

  local sg = ec2.make_sg_node({
    GroupId = 'sg-12345',
    GroupName = 'web-sg',
    VpcId = 'vpc-999',
    Description = 'Web ingress',
    IpPermissions = {
      { IpProtocol = 'tcp', FromPort = 443, ToPort = 443, IpRanges = { { CidrIp = '0.0.0.0/0', Description = 'HTTPS' } } },
    },
    IpPermissionsEgress = {},
  })
  eq(sg.kind, 'security_group')
  eq(sg.rules_summary, '1 in · 0 out')

  local rule_lines = ec2.format_sg_rules(sg.ingress, 'inbound')
  local joined = table.concat(rule_lines, '\n')
  assert(joined:find('443', 1, true) ~= nil, 'expected port 443')
  assert(joined:find('0.0.0.0/0', 1, true) ~= nil, 'expected CIDR')
end

T['keymaps never shadow hjkl or S sort and build_ssm_args builds valid CLI args'] = function()
  for _, km in ipairs(ec2.keymaps or {}) do
    assert(
      not vim.tbl_contains({ 'h', 'j', 'k', 'l', 'S' }, km.key),
      'EC2 keymap must not shadow ' .. tostring(km.key)
    )
  end

  local basic = ec2.build_ssm_args('i-abc123')
  eq(basic, { 'ssm', 'start-session', '--target', 'i-abc123' })

  local fwd = ec2.build_ssm_args('i-abc123', {
    document = 'AWS-StartPortForwardingSession',
    parameters = { portNumber = { '5432' }, localPortNumber = { '5432' } },
  })
  assert(vim.tbl_contains(fwd, '--document-name'))
  assert(vim.tbl_contains(fwd, 'AWS-StartPortForwardingSession'))
  assert(vim.tbl_contains(fwd, '--parameters'))

  local series = ec2.build_instance_series('i-abc123')
  assert(#series >= 6, 'expected full EC2 metric suite')
  eq(series[1].metric, 'CPUUtilization')
end

T['read_only profile blocks EC2 power and terminate mutations'] = function()
  aws.setup({
    profile = 'ro_ec2_test',
    profiles = { ro_ec2_test = { region = 'eu-west-2', read_only = true } },
  })
  assert(state.context().read_only == true)

  local called = false
  local orig_start = ec2.ops.start_instances
  local orig_term = ec2.ops.terminate_instances
  ec2.ops.start_instances = function() called = true end
  ec2.ops.terminate_instances = function() called = true end

  local node = { kind = 'instance', instance_id = 'i-test', name = 'web-prod-01' }
  ec2.power(node)
  ec2.delete(node)

  ec2.ops.start_instances = orig_start
  ec2.ops.terminate_instances = orig_term
  eq(called, false, 'read_only must block EC2 power and terminate')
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

T['EC2 describe_instances and describe_security_groups work against local Floci'] = function()
  if not floci_reachable() then
    print('  (skipped: Floci not reachable at localhost:4566)')
    return
  end

  aws.setup({
    profile = 'floci_ec2_test',
    profiles = {
      floci_ec2_test = {
        endpoint_url = 'http://localhost:4566',
        region = 'us-east-1',
        env = { AWS_ACCESS_KEY_ID = 'test', AWS_SECRET_ACCESS_KEY = 'test' },
      },
    },
  })

  local err, data = wait_cb(function(cb)
    ec2.ops.describe_instances(cb)
  end)
  assert(err == nil, 'describe_instances failed: ' .. tostring(err and err.message))
  assert(type(data and data.Reservations) == 'table', 'expected Reservations array')

  local serr, sgdata = wait_cb(function(cb)
    ec2.ops.describe_security_groups(cb)
  end)
  assert(serr == nil, 'describe_security_groups failed: ' .. tostring(serr and serr.message))
  assert(type(sgdata and sgdata.SecurityGroups) == 'table', 'expected SecurityGroups array')
end

return T
