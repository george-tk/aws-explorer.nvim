local config = require('aws-explorer.config')
local state = require('aws-explorer.state')

local M = {}

local active_terminals = {}

local function has_flag(args, flag)
  for _, arg in ipairs(args) do
    if arg == flag or vim.startswith(arg, flag .. '=') then
      return true
    end
  end
  return false
end

---@return string
function M.resolve_bin()
  local bin = config.get().aws_bin or 'aws'
  if vim.fn.executable(bin) == 1 then
    return bin
  end
  if bin == 'aws' then
    for _, candidate in ipairs({
      vim.fn.expand('~/.local/bin/aws'),
      '/usr/local/bin/aws',
      '/opt/homebrew/bin/aws',
    }) do
      if vim.fn.executable(candidate) == 1 then
        return candidate
      end
    end
  end
  return bin
end

---@param args string[]
---@param opts? { raw?: boolean, profile?: string, region?: string, endpoint_url?: string, env?: table<string, string>, timeout_ms?: integer }
---@return string[] cmd
---@return table<string, string> env
function M.build_cmd(args, opts)
  opts = opts or {}
  local ctx = state.context()

  local cmd = { M.resolve_bin() }
  vim.list_extend(cmd, args)

  local aws_profile = opts.profile ~= nil and opts.profile or ctx.aws_profile
  if aws_profile and aws_profile ~= '' and not has_flag(args, '--profile') then
    vim.list_extend(cmd, { '--profile', aws_profile })
  end

  local region = opts.region ~= nil and opts.region or ctx.region
  if region and region ~= '' and not has_flag(args, '--region') then
    vim.list_extend(cmd, { '--region', region })
  end

  local endpoint_url = opts.endpoint_url ~= nil and opts.endpoint_url or ctx.endpoint_url
  if endpoint_url and endpoint_url ~= '' and not has_flag(args, '--endpoint-url') then
    vim.list_extend(cmd, { '--endpoint-url', endpoint_url })
  end

  if not opts.raw and not has_flag(args, '--output') then
    vim.list_extend(cmd, { '--output', 'json' })
  end

  local env = vim.tbl_extend('force', { AWS_PAGER = '' }, ctx.env or {}, opts.env or {})
  return cmd, env
end

---@param stderr string
---@param code integer
---@return { kind: string, message: string, raw: string, code: integer }
function M.classify_error(stderr, code)
  local raw = vim.trim(stderr or '')
  local lower = raw:lower()

  if
    lower:find('token has expired', 1, true)
    or lower:find('error when retrieving token from sso', 1, true)
    or lower:find('error loading sso token', 1, true)
    or lower:find('sso session associated with this profile has expired', 1, true)
    or lower:find('expiredtoken', 1, true)
  then
    return {
      kind = 'sso_expired',
      message = 'AWS session/SSO token expired. Run `aws sso login` to refresh.',
      raw = raw,
      code = code,
    }
  end

  if lower:find('unable to locate credentials', 1, true) then
    return {
      kind = 'no_credentials',
      message = 'Unable to locate AWS credentials. Check your profile or preset.',
      raw = raw,
      code = code,
    }
  end

  if lower:find('could not connect to the endpoint url', 1, true) then
    return {
      kind = 'connection_refused',
      message = raw,
      raw = raw,
      code = code,
    }
  end

  return {
    kind = 'cli_error',
    message = raw ~= '' and raw or ('aws cli exited with code ' .. tostring(code)),
    raw = raw,
    code = code,
  }
end

---@param args string[]
---@param opts? table
---@param cb fun(err: table|nil, data: any, result: vim.SystemCompleted|nil)
---@return vim.SystemObj|nil
function M.run(args, opts, cb)
  if type(opts) == 'function' then
    cb = opts
    opts = {}
  end
  opts = opts or {}

  local ctx = state.context()

  local function exec_with_env(extra_env)
    local run_opts = extra_env
        and vim.tbl_extend('force', {}, opts, {
          env = vim.tbl_extend('force', {}, opts.env or {}, extra_env),
        })
      or opts

    local cmd, env = M.build_cmd(args, run_opts)
    local timeout = run_opts.timeout_ms or config.get().timeout_ms or 30000

    return vim.system(cmd, { text = true, env = env, timeout = timeout }, function(res)
      vim.schedule(function()
        if res.code ~= 0 then
          local err = M.classify_error(res.stderr, res.code)
          if err.kind == 'sso_expired' and not run_opts._retried and not run_opts.no_auto_login and not ctx.is_local then
            local sso = require('aws-explorer.sso')
            if ctx.kind == 'sso_role' and ctx.sso_session then
              sso.invalidate_role_credentials(ctx.sso_session, ctx.sso_account_id, ctx.sso_role_name)
              M.run(args, vim.tbl_extend('force', {}, opts, { _retried = true }), cb)
              return
            elseif ctx.aws_profile or ctx.sso_session then
              sso.ensure_login({ profile = ctx.aws_profile, session = ctx.sso_session }, function(ok)
                if not ok then
                  cb(err, nil, res)
                  return
                end
                M.run(args, vim.tbl_extend('force', {}, opts, { _retried = true }), cb)
              end)
              return
            end
          end
          cb(err, nil, res)
          return
        end

        if run_opts.raw then
          cb(nil, res.stdout or '', res)
          return
        end

        local stdout = vim.trim(res.stdout or '')
        if stdout == '' then
          cb(nil, {}, res)
          return
        end

        local ok, decoded = pcall(vim.json.decode, stdout)
        if not ok then
          cb({
            kind = 'json_decode',
            message = 'Failed to parse AWS CLI JSON output: ' .. tostring(decoded),
            raw = stdout,
            code = res.code,
          }, nil, res)
          return
        end

        cb(nil, decoded, res)
      end)
    end)
  end

  if ctx.kind == 'sso_role' and not opts.skip_role_creds and ctx.sso_session and ctx.sso_account_id and ctx.sso_role_name then
    local aws_config = require('aws-explorer.aws_config')
    local sso = require('aws-explorer.sso')
    local sess = aws_config.load().sso_sessions[ctx.sso_session]
    if not sess then
      cb({
        kind = 'cli_error',
        message = ('SSO session `%s` not found in ~/.aws/config'):format(ctx.sso_session),
        raw = '',
        code = 1,
      }, nil, nil)
      return nil
    end
    sso.get_role_credentials(sess, ctx.sso_account_id, ctx.sso_role_name, function(err_msg, role_env)
      if err_msg or not role_env then
        cb({
          kind = 'sso_expired',
          message = err_msg or 'Failed to obtain temporary SSO role credentials',
          raw = err_msg or '',
          code = 1,
        }, nil, nil)
        return
      end
      exec_with_env(role_env)
    end)
    return nil
  end

  return exec_with_env(nil)
end

---@return string[]
function M.list_profiles()
  local aws_config = require('aws-explorer.aws_config')
  local seen = {}
  for name in pairs(config.get().profiles or {}) do
    seen[name] = true
  end
  for name in pairs(aws_config.load().profiles or {}) do
    seen[name] = true
  end

  local names = vim.tbl_keys(seen)
  table.sort(names)
  return names
end

local function refocus_terminal(handle)
  if not handle then
    return false
  end
  if handle.win and vim.api.nvim_win_is_valid(handle.win) then
    vim.api.nvim_set_current_win(handle.win)
    vim.cmd('startinsert')
    return true
  end
  if handle.buf and vim.api.nvim_buf_is_valid(handle.buf) and handle.show then
    local ok = pcall(function()
      handle:show()
      if handle.win and vim.api.nvim_win_is_valid(handle.win) then
        vim.api.nvim_set_current_win(handle.win)
      end
      vim.cmd('startinsert')
    end)
    if ok then
      return true
    end
  end
  return false
end

--- Open an interactive terminal (bottom panel by default) with active AWS profile, region,
--- endpoint, and ephemeral SSO role credentials injected into its environment.
---@param args string[]|nil AWS CLI subcommand args (omit when opts.raw_cmd is set)
---@param opts? { raw_cmd?: string[], title?: string, session_key?: string, env?: table<string, string>, on_open?: fun(handle: table) }
function M.terminal(args, opts)
  opts = opts or {}

  if opts.session_key and active_terminals[opts.session_key] then
    if refocus_terminal(active_terminals[opts.session_key]) then
      if opts.on_open then
        opts.on_open(active_terminals[opts.session_key])
      end
      return
    end
    active_terminals[opts.session_key] = nil
  end

  local ctx = state.context()

  local function launch(extra_env)
    local cmd, env
    if opts.raw_cmd then
      cmd = vim.deepcopy(opts.raw_cmd)
      env = vim.tbl_extend('force', { AWS_PAGER = '' }, ctx.env or {}, opts.env or {}, extra_env or {})
      if ctx.region and ctx.region ~= '' then
        env.AWS_REGION = env.AWS_REGION or ctx.region
        env.AWS_DEFAULT_REGION = env.AWS_DEFAULT_REGION or ctx.region
      end
    else
      local run_opts = {
        raw = true,
        env = vim.tbl_extend('force', {}, opts.env or {}, extra_env or {}),
      }
      cmd, env = M.build_cmd(args or {}, run_opts)
    end

    local ec2_cfg = config.get().ec2 or {}
    local handle
    if type(ec2_cfg.terminal_opener) == 'function' then
      handle = ec2_cfg.terminal_opener(cmd, {
        env = env,
        title = opts.title,
        session_key = opts.session_key,
      })
    else
      local ok_snacks, Snacks = pcall(require, 'snacks')
      if not (ok_snacks and Snacks and Snacks.terminal and Snacks.terminal.open) then
        vim.notify('Snacks.terminal is required for interactive AWS sessions.', vim.log.levels.ERROR, { title = 'AWS Explorer' })
        return
      end
      handle = Snacks.terminal.open(cmd, {
        env = env,
        interactive = true,
        win = {
          position = 'bottom',
          height = 0.38,
          wo = {
            winbar = '',
            winfixheight = true,
            winfixbuf = true,
          },
          on_buf = function(term)
            if term and term.buf and vim.api.nvim_buf_is_valid(term.buf) then
              vim.b[term.buf].panel_zone = 'bottom'
              vim.b[term.buf].panel_type = 'terminal'
              if opts.title then
                vim.b[term.buf].aws_terminal_title = opts.title
              end
            end
          end,
        },
      })
    end

    if opts.session_key and handle then
      active_terminals[opts.session_key] = handle
    end
    if opts.on_open and handle then
      opts.on_open(handle)
    end
  end

  if ctx.kind == 'sso_role' and ctx.sso_session and ctx.sso_account_id and ctx.sso_role_name then
    local aws_config = require('aws-explorer.aws_config')
    local sso = require('aws-explorer.sso')
    local sess = aws_config.load().sso_sessions[ctx.sso_session]
    if not sess then
      vim.notify(('SSO session `%s` not found in ~/.aws/config'):format(ctx.sso_session), vim.log.levels.ERROR, { title = 'AWS Explorer' })
      return
    end
    sso.get_role_credentials(sess, ctx.sso_account_id, ctx.sso_role_name, function(err_msg, role_env)
      if err_msg or not role_env then
        vim.notify(err_msg or 'Failed to obtain temporary SSO role credentials', vim.log.levels.ERROR, { title = 'AWS Explorer' })
        return
      end
      launch(role_env)
    end)
    return
  end

  launch(nil)
end

--- Stream line-by-line stdout from a long-running AWS CLI command (e.g. `aws logs tail --follow`),
--- injecting active profile, region, endpoint, and ephemeral SSO role credentials.
---@param args string[]
---@param opts { on_lines: fun(lines: string[]), on_error?: fun(err: string), on_exit?: fun(code: integer), env?: table<string, string> }
---@return { stop: fun() }
function M.stream(args, opts)
  opts = opts or {}
  local ctx = state.context()
  local stopped = false
  local proc = nil
  local partial = ''

  local function stop()
    if stopped then
      return
    end
    stopped = true
    if proc and proc.kill then
      pcall(proc.kill, proc, 15)
    end
    proc = nil
  end

  local function start_with_env(extra_env)
    if stopped then
      return
    end
    local run_opts = {
      raw = true,
      env = vim.tbl_extend('force', {}, opts.env or {}, extra_env or {}),
    }
    local cmd, env = M.build_cmd(args, run_opts)
    local stderr_buf = {}

    proc = vim.system(cmd, {
      text = true,
      env = env,
      stdout = function(err, data)
        if stopped or err or not data then
          return
        end
        partial = partial .. data:gsub('\r\n', '\n')
        local chunks = vim.split(partial, '\n', { plain = true })
        partial = table.remove(chunks) or ''
        if #chunks > 0 and opts.on_lines then
          vim.schedule(function()
            if not stopped then
              opts.on_lines(chunks)
            end
          end)
        end
      end,
      stderr = function(_, data)
        if data and data ~= '' then
          table.insert(stderr_buf, data)
        end
      end,
    }, function(res)
      vim.schedule(function()
        if not stopped and partial ~= '' and opts.on_lines then
          opts.on_lines({ partial })
          partial = ''
        end
        if not stopped and res.code ~= 0 and opts.on_error then
          local msg = vim.trim(table.concat(stderr_buf, ''))
          opts.on_error(msg ~= '' and msg or ('aws stream exited with code ' .. tostring(res.code)))
        end
        if opts.on_exit then
          opts.on_exit(res.code)
        end
      end)
    end)
  end

  if ctx.kind == 'sso_role' and ctx.sso_session and ctx.sso_account_id and ctx.sso_role_name then
    local aws_config = require('aws-explorer.aws_config')
    local sso = require('aws-explorer.sso')
    local sess = aws_config.load().sso_sessions[ctx.sso_session]
    if not sess then
      if opts.on_error then
        opts.on_error(('SSO session `%s` not found in ~/.aws/config'):format(ctx.sso_session))
      end
      return { stop = stop }
    end
    sso.get_role_credentials(sess, ctx.sso_account_id, ctx.sso_role_name, function(err_msg, role_env)
      if stopped then
        return
      end
      if err_msg or not role_env then
        if opts.on_error then
          opts.on_error(err_msg or 'Failed to obtain temporary SSO role credentials')
        end
        return
      end
      start_with_env(role_env)
    end)
    return { stop = stop }
  end

  start_with_env(nil)
  return { stop = stop }
end

return M
