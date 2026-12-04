local config = require('aws-explorer.config')

local M = {}

local inflight_logins = {}
local role_creds_cache = {}
local inflight_role_creds = {}

local function normalize_url(url)
  if type(url) ~= 'string' then
    return ''
  end
  return vim.trim(url):gsub('#/?$', ''):gsub('/+$', ''):lower()
end

--- Parse ISO-8601 UTC timestamp (e.g. `2026-12-03T22:30:00Z` or `...UTC`) to UTC epoch seconds.
---@param ts? string
---@return integer|nil
function M.parse_iso8601(ts)
  if type(ts) ~= 'string' then
    return nil
  end
  local y, mo, d, h, mi, s = ts:match('^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)')
  if not y then
    return nil
  end
  local local_t = os.time({
    year = tonumber(y),
    month = tonumber(mo),
    day = tonumber(d),
    hour = tonumber(h),
    min = tonumber(mi),
    sec = tonumber(s),
    isdst = false,
  })
  local now = os.time()
  local utc_offset = os.difftime(now, os.time(os.date('!*t', now)))
  return math.floor(local_t + utc_offset)
end

---@param secs? integer
---@return string
function M.format_remaining(secs)
  if type(secs) ~= 'number' or secs <= 0 then
    return 'expired'
  end
  local hours = math.floor(secs / 3600)
  local mins = math.floor((secs % 3600) / 60)
  if hours > 0 then
    return ('%dh %dm left'):format(hours, mins)
  end
  return ('%dm left'):format(math.max(1, mins))
end

--- Find the freshest valid cached SSO access token matching `start_url`.
---@param start_url string
---@param cache_dir? string
---@param now_epoch? integer
---@return { accessToken: string, expiresAt: string, expires_epoch: integer, remaining_secs: integer, region?: string, startUrl: string }|nil
function M.find_cached_token(start_url, cache_dir, now_epoch)
  local want = normalize_url(start_url)
  if want == '' then
    return nil
  end
  local dir = cache_dir or vim.fn.expand('~/.aws/sso/cache')
  if vim.fn.isdirectory(dir) ~= 1 then
    return nil
  end

  local now = now_epoch or os.time()
  local best = nil
  for _, file in ipairs(vim.fn.glob(dir .. '/*.json', false, true)) do
    local ok_r, lines = pcall(vim.fn.readfile, file)
    if ok_r and lines and #lines > 0 then
      local ok_j, data = pcall(vim.json.decode, table.concat(lines, '\n'))
      if
        ok_j
        and type(data) == 'table'
        and type(data.accessToken) == 'string'
        and data.accessToken ~= ''
        and normalize_url(data.startUrl) == want
      then
        local exp = M.parse_iso8601(data.expiresAt)
        if exp and exp > now + 30 then
          if not best or exp > best.expires_epoch then
            best = {
              accessToken = data.accessToken,
              expiresAt = data.expiresAt,
              expires_epoch = exp,
              remaining_secs = exp - now,
              region = data.region,
              startUrl = data.startUrl,
            }
          end
        end
      end
    end
  end
  return best
end

--- Run `aws sso login` with concurrent-request deduplication.
--- Opens a floating Snacks.terminal (auto-closes on exit 0) so the user can see
--- the verification URL/code if the browser does not auto-open.
---@param opts { profile?: string, session?: string }
---@param cb fun(ok: boolean, err?: string)
function M.login(opts, cb)
  opts = opts or {}
  local key = (opts.session and ('session:' .. opts.session))
    or (opts.profile and ('profile:' .. opts.profile))
    or 'default'

  if inflight_logins[key] then
    table.insert(inflight_logins[key], cb)
    return
  end
  inflight_logins[key] = { cb }

  local function finish(ok, err_msg)
    local waiters = inflight_logins[key] or {}
    inflight_logins[key] = nil
    if ok then
      local ok_id, identity = pcall(require, 'aws-explorer.identity')
      if ok_id and identity and identity.invalidate then
        identity.invalidate(opts.profile)
      end
    end
    for _, fn in ipairs(waiters) do
      pcall(fn, ok, err_msg)
    end
  end

  local cli = require('aws-explorer.cli')
  local cmd = { cli.resolve_bin(), 'sso', 'login' }
  if opts.session and opts.session ~= '' then
    vim.list_extend(cmd, { '--sso-session', opts.session })
  elseif opts.profile and opts.profile ~= '' then
    vim.list_extend(cmd, { '--profile', opts.profile })
  end

  local ok_snacks, Snacks = pcall(require, 'snacks')
  if ok_snacks and Snacks and Snacks.terminal and Snacks.terminal.open and #vim.api.nvim_list_uis() > 0 then
    local label = opts.session or opts.profile or 'AWS SSO'
    local settled = false
    local term = Snacks.terminal.open(cmd, {
      interactive = true,
      auto_close = false,
      env = { AWS_PAGER = '' },
      win = {
        position = 'float',
        width = 0.62,
        height = 0.42,
        border = 'rounded',
        title = (' AWS SSO Login (%s) '):format(label),
        title_pos = 'center',
      },
    })
    if term and term.buf and vim.api.nvim_buf_is_valid(term.buf) then
      local group = vim.api.nvim_create_augroup('AwsExplorerSsoLogin_' .. term.buf, { clear = true })
      vim.api.nvim_create_autocmd('TermClose', {
        group = group,
        buffer = term.buf,
        once = true,
        callback = function()
          local exit_code = vim.v.event and vim.v.event.status or 1
          settled = true
          vim.schedule(function()
            if exit_code == 0 then
              pcall(function()
                term:close()
              end)
              vim.notify('AWS SSO login succeeded (' .. label .. ')', vim.log.levels.INFO, { title = 'AWS Explorer' })
              finish(true)
            else
              finish(false, 'aws sso login exited with code ' .. tostring(exit_code))
            end
          end)
        end,
      })
      vim.api.nvim_create_autocmd('BufWipeout', {
        group = group,
        buffer = term.buf,
        once = true,
        callback = function()
          if not settled then
            settled = true
            vim.schedule(function()
              finish(false, 'AWS SSO login cancelled')
            end)
          end
        end,
      })
      return
    end
  end

  -- Headless / fallback path
  vim.system(cmd, { text = true, env = { AWS_PAGER = '' }, timeout = 120000 }, function(res)
    vim.schedule(function()
      if res.code == 0 then
        finish(true)
      else
        finish(false, vim.trim(res.stderr or '') ~= '' and vim.trim(res.stderr) or ('aws sso login failed (' .. res.code .. ')'))
      end
    end)
  end)
end

--- Ensure SSO login when a profile's token expires, honoring `config.sso.auto_login`.
---@param opts { profile?: string, session?: string }
---@param cb fun(ok: boolean, err?: string)
function M.ensure_login(opts, cb)
  local sso_cfg = config.get().sso or {}
  if sso_cfg.auto_login == false then
    local label = opts.profile or opts.session or 'AWS'
    local choice = vim.fn.confirm(
      ('AWS SSO session expired for "%s". Login in browser now?'):format(label),
      '&Yes\n&No',
      1
    )
    if choice ~= 1 then
      cb(false, 'AWS SSO login declined')
      return
    end
  end
  M.login(opts, cb)
end

local function with_session_token(session, cb)
  local tok = M.find_cached_token(session.sso_start_url)
  if tok then
    cb(nil, tok)
    return
  end
  M.ensure_login({ session = session.name }, function(ok, err)
    if not ok then
      cb(err or 'SSO login failed', nil)
      return
    end
    local fresh = M.find_cached_token(session.sso_start_url)
    if not fresh then
      cb('SSO login completed but no valid access token was found in ~/.aws/sso/cache', nil)
      return
    end
    cb(nil, fresh)
  end)
end

---@param session { name: string, sso_start_url: string, sso_region?: string }
---@param cb fun(err?: string, accounts?: table[])
function M.list_accounts(session, cb)
  with_session_token(session, function(err, tok)
    if err then
      cb(err, nil)
      return
    end
    local cli = require('aws-explorer.cli')
    local region = session.sso_region or tok.region or config.get().sso.default_region or 'us-east-1'
    local cmd = {
      cli.resolve_bin(),
      'sso',
      'list-accounts',
      '--access-token',
      tok.accessToken,
      '--region',
      region,
      '--output',
      'json',
    }
    vim.system(cmd, { text = true, env = { AWS_PAGER = '' }, timeout = config.get().timeout_ms or 30000 }, function(res)
      vim.schedule(function()
        if res.code ~= 0 then
          cb(vim.trim(res.stderr or '') ~= '' and vim.trim(res.stderr) or 'sso list-accounts failed', nil)
          return
        end
        local ok_j, decoded = pcall(vim.json.decode, res.stdout or '{}')
        if not ok_j or type(decoded) ~= 'table' then
          cb('Failed to parse sso list-accounts output', nil)
          return
        end
        local accounts = decoded.accountList or {}
        table.sort(accounts, function(a, b)
          return (a.accountName or a.accountId or '') < (b.accountName or b.accountId or '')
        end)
        cb(nil, accounts)
      end)
    end)
  end)
end

---@param session { name: string, sso_start_url: string, sso_region?: string }
---@param account_id string
---@param cb fun(err?: string, roles?: table[])
function M.list_roles(session, account_id, cb)
  with_session_token(session, function(err, tok)
    if err then
      cb(err, nil)
      return
    end
    local cli = require('aws-explorer.cli')
    local region = session.sso_region or tok.region or config.get().sso.default_region or 'us-east-1'
    local cmd = {
      cli.resolve_bin(),
      'sso',
      'list-account-roles',
      '--access-token',
      tok.accessToken,
      '--account-id',
      account_id,
      '--region',
      region,
      '--output',
      'json',
    }
    vim.system(cmd, { text = true, env = { AWS_PAGER = '' }, timeout = config.get().timeout_ms or 30000 }, function(res)
      vim.schedule(function()
        if res.code ~= 0 then
          cb(vim.trim(res.stderr or '') ~= '' and vim.trim(res.stderr) or 'sso list-account-roles failed', nil)
          return
        end
        local ok_j, decoded = pcall(vim.json.decode, res.stdout or '{}')
        if not ok_j or type(decoded) ~= 'table' then
          cb('Failed to parse sso list-account-roles output', nil)
          return
        end
        local roles = decoded.roleList or {}
        table.sort(roles, function(a, b)
          return (a.roleName or '') < (b.roleName or '')
        end)
        cb(nil, roles)
      end)
    end)
  end)
end

local function role_cred_key(session_name, account_id, role_name)
  return ('%s:%s:%s'):format(session_name or '', account_id or '', role_name or '')
end

---@param session_name string
---@param account_id string
---@param role_name string
---@param now_epoch? integer
---@return { access_key_id: string, secret_access_key: string, session_token: string, expiration: integer, remaining_secs: integer }|nil
function M.peek_role_credentials(session_name, account_id, role_name, now_epoch)
  local key = role_cred_key(session_name, account_id, role_name)
  local entry = role_creds_cache[key]
  local now = now_epoch or os.time()
  if entry and entry.expiration > now + 60 then
    return {
      access_key_id = entry.access_key_id,
      secret_access_key = entry.secret_access_key,
      session_token = entry.session_token,
      expiration = entry.expiration,
      remaining_secs = entry.expiration - now,
    }
  end
  return nil
end

---@param session_name? string
---@param account_id? string
---@param role_name? string
function M.invalidate_role_credentials(session_name, account_id, role_name)
  if session_name and account_id and role_name then
    role_creds_cache[role_cred_key(session_name, account_id, role_name)] = nil
  else
    role_creds_cache = {}
  end
end

---@param session_name string
---@param account_id string
---@param role_name string
---@param creds { access_key_id: string, secret_access_key: string, session_token: string, expiration: integer }
function M._set_role_credentials_cache(session_name, account_id, role_name, creds)
  role_creds_cache[role_cred_key(session_name, account_id, role_name)] = creds
end

--- Mint or return cached temporary STS credentials via `aws sso get-role-credentials`.
--- Deduplicates concurrent calls and automatically triggers `aws sso login` if the portal token expired.
---@param session { name: string, sso_start_url: string, sso_region?: string }
---@param account_id string
---@param role_name string
---@param cb fun(err?: string, env?: table<string, string>, creds?: table)
function M.get_role_credentials(session, account_id, role_name, cb)
  local cached = M.peek_role_credentials(session.name, account_id, role_name)
  if cached then
    cb(nil, {
      AWS_ACCESS_KEY_ID = cached.access_key_id,
      AWS_SECRET_ACCESS_KEY = cached.secret_access_key,
      AWS_SESSION_TOKEN = cached.session_token,
    }, cached)
    return
  end

  local key = role_cred_key(session.name, account_id, role_name)
  if inflight_role_creds[key] then
    table.insert(inflight_role_creds[key], cb)
    return
  end
  inflight_role_creds[key] = { cb }

  local function finish(err, env, creds)
    local waiters = inflight_role_creds[key] or {}
    inflight_role_creds[key] = nil
    for _, fn in ipairs(waiters) do
      pcall(fn, err, env, creds)
    end
  end

  with_session_token(session, function(err, tok)
    if err then
      finish(err, nil, nil)
      return
    end
    local cli = require('aws-explorer.cli')
    local region = session.sso_region or tok.region or config.get().sso.default_region or 'us-east-1'
    local cmd = {
      cli.resolve_bin(),
      'sso',
      'get-role-credentials',
      '--access-token',
      tok.accessToken,
      '--account-id',
      account_id,
      '--role-name',
      role_name,
      '--region',
      region,
      '--output',
      'json',
    }
    vim.system(cmd, { text = true, env = { AWS_PAGER = '' }, timeout = config.get().timeout_ms or 30000 }, function(res)
      vim.schedule(function()
        if res.code ~= 0 then
          local msg = vim.trim(res.stderr or '')
          finish(msg ~= '' and msg or ('sso get-role-credentials failed (' .. res.code .. ')'), nil, nil)
          return
        end
        local ok_j, decoded = pcall(vim.json.decode, res.stdout or '{}')
        local rc = ok_j and type(decoded) == 'table' and decoded.roleCredentials or nil
        if not (rc and rc.accessKeyId and rc.secretAccessKey and rc.sessionToken) then
          finish('Invalid response from aws sso get-role-credentials', nil, nil)
          return
        end
        local exp_sec = type(rc.expiration) == 'number' and math.floor(rc.expiration / 1000) or (os.time() + 3600)
        local entry = {
          access_key_id = rc.accessKeyId,
          secret_access_key = rc.secretAccessKey,
          session_token = rc.sessionToken,
          expiration = exp_sec,
        }
        role_creds_cache[key] = entry
        finish(nil, {
          AWS_ACCESS_KEY_ID = entry.access_key_id,
          AWS_SECRET_ACCESS_KEY = entry.secret_access_key,
          AWS_SESSION_TOKEN = entry.session_token,
        }, entry)
      end)
    end)
  end)
end

return M
