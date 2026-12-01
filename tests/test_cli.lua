local aws = require('aws-explorer')
local cli = require('aws-explorer.cli')
local state = require('aws-explorer.state')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

T['build_cmd injects preset endpoint, region, env, and json output'] = function()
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

  local cmd, env = cli.build_cmd({ 's3api', 'list-buckets' })
  eq(cmd, {
    'aws',
    's3api',
    'list-buckets',
    '--region',
    'us-east-1',
    '--endpoint-url',
    'http://localhost:4566',
    '--output',
    'json',
  })
  eq(env.AWS_PAGER, '')
  eq(env.AWS_ACCESS_KEY_ID, 'test')
  eq(env.AWS_SECRET_ACCESS_KEY, 'test')
end

T['build_cmd omits --output json when raw = true and keeps explicit --profile'] = function()
  aws.setup({ profile = 'prod', region = 'eu-west-1' })
  local cmd = cli.build_cmd({ 's3', 'cp', 's3://b/k', '-' }, { raw = true })
  eq(cmd, {
    'aws',
    's3',
    'cp',
    's3://b/k',
    '-',
    '--profile',
    'prod',
    '--region',
    'eu-west-1',
  })
end

T['classify_error detects SSO expiry, missing creds, and connection refused'] = function()
  eq(cli.classify_error('Error when retrieving token from sso: Token has expired', 255).kind, 'sso_expired')
  eq(cli.classify_error('Unable to locate credentials', 255).kind, 'no_credentials')
  eq(cli.classify_error('Could not connect to the endpoint URL: "http://localhost:4566/"', 255).kind, 'connection_refused')
  eq(cli.classify_error('AccessDenied', 254).kind, 'cli_error')
end

T['state.set_profile switches between preset and standard profile'] = function()
  aws.setup({
    profile = 'floci',
    profiles = {
      floci = { endpoint_url = 'http://localhost:4566', region = 'us-east-1', read_only = true },
    },
  })
  eq(state.context().is_preset, true)
  eq(state.context().read_only, true)

  state.set_profile('staging')
  eq(state.context().is_preset, false)
  eq(state.context().aws_profile, 'staging')
  eq(state.context().read_only, false)
end

return T
