local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')

local M = {}

local command_registered = false

local function register_commands()
  if command_registered then
    return
  end
  command_registered = true

  vim.api.nvim_create_user_command('AwsExplorer', function(opts)
    local sub = opts.fargs[1] or 'status'
    if sub == 'health' then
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
        vim.notify('Switched AWS profile to ' .. target, vim.log.levels.INFO, { title = 'AWS Explorer' })
        return
      end
      local profiles = cli.list_profiles()
      vim.ui.select(profiles, { prompt = 'Select AWS Profile / Preset' }, function(choice)
        if choice then
          state.set_profile(choice)
          vim.notify('Switched AWS profile to ' .. choice, vim.log.levels.INFO, { title = 'AWS Explorer' })
        end
      end)
    elseif sub == 'buckets' then
      -- Phase 0 smoke-test subcommand to verify live async CLI + Floci connectivity
      cli.run({ 's3api', 'list-buckets' }, function(err, data)
        if err then
          vim.notify(err.message, vim.log.levels.ERROR, { title = 'AWS Explorer' })
          return
        end
        local names = {}
        for _, b in ipairs(data.Buckets or {}) do
          table.insert(names, b.Name)
        end
        vim.notify(
          #names > 0 and ('S3 Buckets: ' .. table.concat(names, ', ')) or 'No S3 buckets found',
          vim.log.levels.INFO,
          { title = 'AWS Explorer' }
        )
      end)
    else
      vim.notify('Unknown subcommand: ' .. sub, vim.log.levels.WARN, { title = 'AWS Explorer' })
    end
  end, {
    nargs = '*',
    complete = function(_, line)
      local parts = vim.split(line, '%s+', { trimempty = true })
      if #parts <= 2 then
        return { 'status', 'health', 'profile', 'buckets' }
      end
      if parts[2] == 'profile' then
        return cli.list_profiles()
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
