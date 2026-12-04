local aws_config = require('aws-explorer.aws_config')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

local function with_temp_aws_files(fn)
  local tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp, 'p')
  local orig_cfg = vim.env.AWS_CONFIG_FILE
  local orig_cred = vim.env.AWS_SHARED_CREDENTIALS_FILE
  vim.env.AWS_CONFIG_FILE = tmp .. '/config'
  vim.env.AWS_SHARED_CREDENTIALS_FILE = tmp .. '/credentials'

  local ok, err = pcall(fn, tmp)
  vim.env.AWS_CONFIG_FILE = orig_cfg
  vim.env.AWS_SHARED_CREDENTIALS_FILE = orig_cred
  vim.fn.delete(tmp, 'rf')
  if not ok then
    error(err, 2)
  end
end

T['aws_config parses sso-session, sso profiles, and local endpoint profiles'] = function()
  with_temp_aws_files(function(tmp)
    vim.fn.writefile({
      '# user comment',
      '[sso-session demo-sso]',
      'sso_start_url = https://example.awsapps.com/start#/',
      'sso_region = eu-west-2',
      '',
      '[profile nonprod-ro]',
      'sso_session = demo-sso',
      'sso_account_id = 111122223333',
      'sso_role_name = ReadOnlyRole',
      'region = eu-west-2',
      '',
      '[profile local-floci]',
      'endpoint_url = http://localhost:4566',
      'region = us-east-1',
    }, tmp .. '/config')

    local data = aws_config.load()
    eq(data.sso_sessions['demo-sso'].sso_start_url, 'https://example.awsapps.com/start#/')
    eq(data.profiles['nonprod-ro'].sso_account_id, '111122223333')
    eq(data.profiles['nonprod-ro'].sso_role_name, 'ReadOnlyRole')
    eq(data.profiles['nonprod-ro'].is_local, false)
    eq(data.profiles['local-floci'].is_local, true)

    local match = aws_config.find_matching_profile('demo-sso', '111122223333', 'ReadOnlyRole')
    assert(match and match.name == 'nonprod-ro', 'expected matching profile nonprod-ro')
  end)
end

T['aws_config save helpers write valid INI without clobbering existing sections'] = function()
  with_temp_aws_files(function(tmp)
    vim.fn.writefile({ '# keep this comment' }, tmp .. '/config')

    aws_config.save_sso_session('org-sso', {
      sso_start_url = 'https://example.awsapps.com/start#/',
      sso_region = 'eu-west-2',
    })
    aws_config.save_sso_profile('org-dev', {
      sso_session = 'org-sso',
      sso_account_id = '111122223333',
      sso_role_name = 'DeveloperAccess',
      region = 'eu-west-2',
    })
    aws_config.save_local_profile('floci', {
      endpoint_url = 'http://localhost:4566',
      region = 'us-east-1',
    })

    local raw = table.concat(vim.fn.readfile(tmp .. '/config'), '\n')
    assert(raw:find('# keep this comment', 1, true), 'existing comment should be preserved')

    local data = aws_config.load()
    eq(data.sso_sessions['org-sso'].sso_region, 'eu-west-2')
    eq(data.profiles['org-dev'].sso_role_name, 'DeveloperAccess')
    eq(data.profiles['floci'].endpoint_url, 'http://localhost:4566')
    eq(data.profiles['floci'].is_local, true)
  end)
end

T['unique_sso_sessions deduplicates multiple sso-session blocks sharing the same start URL'] = function()
  with_temp_aws_files(function(tmp)
    vim.fn.writefile({
      '[sso-session dup-a]',
      'sso_start_url = https://example.awsapps.com/start#/',
      'sso_region = eu-west-2',
      '',
      '[sso-session dup-b]',
      'sso_start_url = https://example.awsapps.com/start',
      'sso_region = eu-west-2',
      '',
      '[sso-session other-org]',
      'sso_start_url = https://other.awsapps.com/start#/',
      'sso_region = us-east-1',
    }, tmp .. '/config')

    local unique = aws_config.unique_sso_sessions()
    eq(#unique, 2, 'duplicate startUrl sessions should collapse to one portal')
    eq(unique[1].name, 'dup-a')
    eq(unique[2].name, 'other-org')
  end)
end

return T
