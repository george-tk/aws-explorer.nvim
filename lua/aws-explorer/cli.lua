local config = require('aws-explorer.config')
local state = require('aws-explorer.state')

local M = {}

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
---@param cb fun(err: table|nil, data: any, result: vim.SystemCompleted)
---@return vim.SystemObj
function M.run(args, opts, cb)
  if type(opts) == 'function' then
    cb = opts
    opts = {}
  end
  opts = opts or {}

  local cmd, env = M.build_cmd(args, opts)
  local timeout = opts.timeout_ms or config.get().timeout_ms or 30000

  return vim.system(cmd, { text = true, env = env, timeout = timeout }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        cb(M.classify_error(res.stderr, res.code), nil, res)
        return
      end

      if opts.raw then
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

---@param path string
---@param is_config boolean
---@param out table<string, boolean>
local function parse_ini_profiles(path, is_config, out)
  if vim.fn.filereadable(path) ~= 1 then
    return
  end
  for _, line in ipairs(vim.fn.readfile(path)) do
    local section = line:match('^%s*%[(.-)%]%s*$')
    if section then
      if is_config then
        local name = section:match('^profile%s+(.+)$') or (section == 'default' and 'default' or nil)
        if name then
          out[vim.trim(name)] = true
        end
      else
        out[vim.trim(section)] = true
      end
    end
  end
end

---@return string[]
function M.list_profiles()
  local seen = {}
  for name in pairs(config.get().profiles or {}) do
    seen[name] = true
  end

  local cfg_path = vim.env.AWS_CONFIG_FILE or vim.fn.expand('~/.aws/config')
  local cred_path = vim.env.AWS_SHARED_CREDENTIALS_FILE or vim.fn.expand('~/.aws/credentials')
  parse_ini_profiles(cfg_path, true, seen)
  parse_ini_profiles(cred_path, false, seen)

  local names = vim.tbl_keys(seen)
  table.sort(names)
  return names
end

return M
