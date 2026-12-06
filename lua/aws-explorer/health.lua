local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')

local M = {}

function M.check()
  vim.health.start('aws-explorer.nvim')

  if vim.fn.has('nvim-0.10') == 1 then
    vim.health.ok('Neovim >= 0.10 detected (vim.system available)')
  else
    vim.health.error('Neovim >= 0.10 is required for async vim.system support')
  end

  local ok_snacks, Snacks = pcall(require, 'snacks')
  if ok_snacks and Snacks and Snacks.picker then
    vim.health.ok('snacks.nvim detected (Snacks.picker available)')
  else
    vim.health.error('folke/snacks.nvim is required for the AWS Explorer sidebar and pickers')
  end

  local aws_bin = cli.resolve_bin()
  if vim.fn.executable(aws_bin) == 1 then
    local res = vim.system({ aws_bin, '--version' }, { text = true, timeout = 5000 }):wait()
    local ver = vim.trim((res.stdout or '') ~= '' and res.stdout or (res.stderr or ''))
    if res.code == 0 then
      vim.health.ok(('AWS CLI found (%s): %s'):format(aws_bin, ver))
    else
      vim.health.warn('AWS CLI executable found but `--version` failed: ' .. ver)
    end
  else
    vim.health.error(('AWS CLI executable `%s` not found in PATH'):format(aws_bin), {
      'Install AWS CLI v2 or set `aws_bin` in require("aws-explorer").setup()',
    })
    return
  end

  if vim.fn.executable('session-manager-plugin') == 1 then
    vim.health.ok('AWS session-manager-plugin found (EC2 SSM sessions enabled)')
  else
    vim.health.warn('AWS session-manager-plugin not found in PATH (EC2 SSM shell/port-forward unavailable)', {
      'Install AWS Session Manager Plugin: https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html',
      'SSH and EC2 Instance Connect fallbacks remain available.',
    })
  end

  if vim.fn.executable('ssh') == 1 then
    vim.health.ok('ssh found in PATH')
  else
    vim.health.info('ssh not found in PATH')
  end

  local ctx = state.context()
  vim.health.info(
    ('Active context: profile=%s, region=%s, endpoint=%s'):format(
      ctx.profile or 'default',
      ctx.region or 'unset',
      ctx.endpoint_url or 'aws-default'
    )
  )

  local profiles = cli.list_profiles()
  if #profiles > 0 then
    vim.health.ok('Available profiles/presets: ' .. table.concat(profiles, ', '))
  else
    vim.health.warn('No AWS profiles or presets discovered in ~/.aws or setup()')
  end

  if ctx.endpoint_url and ctx.endpoint_url ~= '' then
    local cmd, env = cli.build_cmd({ 's3api', 'list-buckets' })
    local res = vim.system(cmd, { text = true, env = env, timeout = 5000 }):wait()
    if res.code == 0 then
      local ok, data = pcall(vim.json.decode, res.stdout or '{}')
      local count = ok and type(data.Buckets) == 'table' and #data.Buckets or 0
      vim.health.ok(('Endpoint %s reachable (%d S3 buckets)'):format(ctx.endpoint_url, count))
    else
      vim.health.warn(
        ('Endpoint %s unreachable: %s'):format(ctx.endpoint_url, vim.trim(res.stderr or '')),
        { 'Start Floci with `docker compose up -d` in the aws-explorer.nvim repo' }
      )
    end
  end
end

return M
