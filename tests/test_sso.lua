local aws = require('aws-explorer')
local sso = require('aws-explorer.sso')
local identity = require('aws-explorer.identity')
local state = require('aws-explorer.state')
local statusline = require('aws-explorer.statusline')
local profiles_ui = require('aws-explorer.ui.profiles')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

T['sso.find_cached_token selects freshest non-expired token with normalized startUrl'] = function()
  local tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp, 'p')
  local ok, err = pcall(function()
    vim.fn.writefile({
      vim.json.encode({
        startUrl = 'https://example.awsapps.com/start#/',
        region = 'eu-west-2',
        accessToken = 'expired-tok',
        expiresAt = '2020-01-01T00:00:00Z',
      }),
    }, tmp .. '/old.json')

    vim.fn.writefile({
      vim.json.encode({
        startUrl = 'https://example.awsapps.com/start',
        region = 'eu-west-2',
        accessToken = 'fresh-tok',
        expiresAt = '2099-01-01T00:00:00Z',
      }),
    }, tmp .. '/fresh.json')

    local tok = sso.find_cached_token('https://example.awsapps.com/start#/', tmp, 1700000000)
    assert(tok ~= nil, 'expected valid token')
    eq(tok.accessToken, 'fresh-tok')
    eq(tok.region, 'eu-west-2')
  end)
  vim.fn.delete(tmp, 'rf')
  if not ok then
    error(err, 2)
  end
end

T['identity.parse_role extracts clean role name from SSO, IAM role, and user ARNs'] = function()
  eq(
    identity.parse_role('arn:aws:sts::111122223333:assumed-role/AWSReservedSSO_DeveloperAccess_9f8a7b6c/alice@example.com'),
    'DeveloperAccess'
  )
  eq(identity.parse_role('arn:aws:sts::111122223333:assumed-role/CustomAdminRole/session'), 'CustomAdminRole')
  eq(identity.parse_role('arn:aws:iam::111122223333:user/ci-bot'), 'ci-bot')
end

T['state.toggle_read_only and statusline.component reflect active profile state'] = function()
  aws.setup({
    persist_state = false,
    profile = 'floci',
    profiles = {
      floci = { endpoint_url = 'http://localhost:4566', region = 'us-east-1' },
    },
  })
  eq(state.context().read_only, false)
  eq(state.toggle_read_only('floci'), true)
  eq(state.context().read_only, true)

  local comp = statusline.component()
  assert(comp:find('floci', 1, true) and comp:find('us-east-1', 1, true), 'statusline missing profile/region: ' .. comp)

  local items = profiles_ui.build_items()
  local has_floci, has_add_sso, has_add_local = false, false, false
  for _, it in ipairs(items) do
    if it.node.kind == 'profile' and it.node.name == 'floci' then
      has_floci = true
    elseif it.node.kind == 'add_sso' then
      has_add_sso = true
    elseif it.node.kind == 'add_local' then
      has_add_local = true
    end
  end
  assert(has_floci and has_add_sso and has_add_local, 'profiles_ui should list floci, add_sso, and add_local')
end

T['state.set_sso_role activates ephemeral role target and sso role cred cache respects expiry'] = function()
  aws.setup({ persist_state = false })
  state.set_sso_role({
    sso_session = 'demo-sso',
    account_id = '111122223333',
    account_name = 'nonprod-acct',
    role_name = 'DeveloperAccess',
    region = 'eu-west-2',
  })

  local ctx = state.context()
  eq(ctx.kind, 'sso_role')
  eq(ctx.aws_profile, nil, 'ephemeral sso_role must not pass --profile')
  eq(ctx.display_name, 'nonprod-acct · DeveloperAccess')
  eq(ctx.read_only, false)
  eq(state.toggle_read_only(ctx.target_key), true)
  eq(state.context().read_only, true)

  local comp = statusline.component()
  assert(comp:find('nonprod-acct · DeveloperAccess', 1, true), 'statusline should show account · role: ' .. comp)

  sso.invalidate_role_credentials()
  sso._set_role_credentials_cache('demo-sso', '111122223333', 'DeveloperAccess', {
    access_key_id = 'ASIATEST',
    secret_access_key = 'SECRET',
    session_token = 'TOKEN',
    expiration = 2000,
  })
  assert(sso.peek_role_credentials('demo-sso', '111122223333', 'DeveloperAccess', 1900) ~= nil)
  assert(sso.peek_role_credentials('demo-sso', '111122223333', 'DeveloperAccess', 1950) == nil, '<60s should expire')
  sso.invalidate_role_credentials()

  state.set_portal_alias('https://example.awsapps.com/start#/', 'Work Portal')
  eq(state.get_portal_alias('https://example.awsapps.com/start'), 'Work Portal')

  eq(state.get_account_sort(), 'alpha')
  eq(state.toggle_account_sort(), 'recent')
  assert(state.account_last_used('111122223333') > 0, 'set_sso_role should stamp account_last_used')
end

return T
