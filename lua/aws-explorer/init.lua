local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')
local drawer = require('aws-explorer.ui.drawer')

local M = {}

local command_registered = false

function M.open(service_id)
  return drawer.open(service_id)
end

function M.close()
  drawer.close()
end

function M.toggle()
  drawer.toggle()
end

local function register_commands()
  if command_registered then
    return
  end
  command_registered = true

  vim.api.nvim_create_user_command('AwsExplorer', function(opts)
    local sub = opts.fargs[1] or 'toggle'
    if sub == 'toggle' then
      drawer.toggle()
    elseif sub == 'open' then
      drawer.open(opts.fargs[2])
    elseif sub == 's3' or sub == 'sqs' or sub == 'secretsmanager' or sub == 'ec2' or sub == 'cloudwatch' then
      drawer.open(sub)
    elseif sub == 'logs' then
      drawer.open('cloudwatch')
    elseif sub == 'logview' then
      require('aws-explorer.ui.log_viewer').open_buffer(vim.api.nvim_get_current_buf())
    elseif sub == 'secrets' then
      drawer.open('secretsmanager')
    elseif sub == 'close' then
      drawer.close()
    elseif sub == 'health' then
      vim.cmd('checkhealth aws-explorer')
    elseif sub == 'status' then
      local ctx = state.context()
      vim.notify(
        ('profile=%s | region=%s | endpoint=%s'):format(
          ctx.profile or 'default',
          ctx.region or 'unset',
          ctx.endpoint_url or 'aws'
        ),
        vim.log.levels.INFO,
        { title = 'AWS Explorer' }
      )
    elseif sub == 'profile' then
      local target = opts.fargs[2]
      if target then
        state.set_profile(target)
        drawer.actions.refresh_all()
        vim.notify('Switched AWS profile to ' .. target, vim.log.levels.INFO, { title = 'AWS Explorer' })
        return
      end
      drawer.actions.switch_profile()
    elseif sub == 'region' then
      local target = opts.fargs[2]
      if target then
        state.set_region(target)
        drawer.actions.refresh_all()
        vim.notify('Switched AWS region to ' .. target, vim.log.levels.INFO, { title = 'AWS Explorer' })
        return
      end
      drawer.actions.switch_region()
    elseif sub == 'login' then
      drawer.actions.sso_login()
    elseif sub == 'whoami' then
      drawer.actions.whoami()
    elseif sub == 'sso' and opts.fargs[2] == 'add' then
      local p = drawer.open()
      require('aws-explorer.ui.profiles').add_sso_wizard(drawer.list_win(p), function()
        drawer.actions.refresh_all(p)
      end)
    else
      vim.notify('Unknown subcommand: ' .. sub, vim.log.levels.WARN, { title = 'AWS Explorer' })
    end
  end, {
    nargs = '*',
    complete = function(_, line)
      local parts = vim.split(line, '%s+', { trimempty = true })
      if #parts <= 2 then
        return { 'toggle', 'open', 'close', 's3', 'sqs', 'secrets', 'secretsmanager', 'ec2', 'cloudwatch', 'logs', 'logview', 'profile', 'region', 'login', 'whoami', 'sso', 'status', 'health' }
      end
      if parts[2] == 'profile' then
        return cli.list_profiles()
      end
      if parts[2] == 'sso' then
        return { 'add' }
      end
      return {}
    end,
    desc = 'AWS Explorer commands',
  })
end

---@param opts? table
function M.setup(opts)
  local cfg = config.setup(opts)
  state.init(cfg)
  register_commands()
end

return M
