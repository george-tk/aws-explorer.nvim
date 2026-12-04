local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')

local M = {}

local TTL_SECS = 300
local cache = {}

--- Extract a concise role or user name from an AWS STS/IAM ARN.
---@param arn? string
---@return string|nil
function M.parse_role(arn)
  if type(arn) ~= 'string' then
    return nil
  end
  local sso_role = arn:match(':assumed%-role/AWSReservedSSO_([^_/]+)_[^/]+/')
  if sso_role then
    return sso_role
  end
  local role = arn:match(':assumed%-role/([^/]+)/')
  if role then
    return role
  end
  local user = arn:match(':user/(.+)$')
  if user then
    return user
  end
  return nil
end

---@param profile? string
---@return table|nil
function M.peek(profile)
  local key = profile or state.context().profile or 'default'
  local entry = cache[key]
  if entry and entry.expires_at > os.time() then
    return entry.data
  end
  return nil
end

---@param profile? string
function M.invalidate(profile)
  if profile then
    cache[profile] = nil
  else
    cache = {}
  end
end

---@param cb fun(err?: table, info?: table)
---@param opts? { force?: boolean }
function M.get(cb, opts)
  opts = opts or {}
  local ctx = state.context()
  local key = ctx.profile or 'default'

  if ctx.is_local then
    cb(nil, {
      profile = ctx.profile,
      region = ctx.region,
      endpoint_url = ctx.endpoint_url,
      is_local = true,
    })
    return
  end

  if not opts.force then
    local cached = M.peek(key)
    if cached then
      cb(nil, cached)
      return
    end
  end

  cli.run({ 'sts', 'get-caller-identity' }, function(err, data)
    if err then
      cb(err, nil)
      return
    end
    local info = {
      profile = ctx.profile,
      region = ctx.region,
      account_id = data and data.Account or ctx.sso_account_id,
      arn = data and data.Arn or nil,
      user_id = data and data.UserId or nil,
      role = M.parse_role(data and data.Arn) or ctx.sso_role_name,
      sso_session = ctx.sso_session,
      is_local = false,
    }
    cache[key] = {
      data = info,
      expires_at = os.time() + TTL_SECS,
    }
    cb(nil, info)
  end)
end

return M
