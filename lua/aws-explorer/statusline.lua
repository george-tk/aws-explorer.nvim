local state = require('aws-explorer.state')
local identity = require('aws-explorer.identity')
local icons = require('aws-explorer.ui.icons')

local M = {}

---@return { profile?: string, region?: string, role?: string, account_id?: string, is_local: boolean, read_only: boolean, sso_session?: string }
function M.status()
  local ctx = state.context()
  local id = identity.peek(ctx.target_key)
  return {
    kind = ctx.kind,
    profile = ctx.profile,
    display_name = ctx.display_name,
    region = ctx.region,
    role = (id and id.role) or ctx.sso_role_name,
    account_id = (id and id.account_id) or ctx.sso_account_id,
    account_name = ctx.sso_account_name,
    is_local = ctx.is_local == true,
    read_only = ctx.read_only == true,
    sso_session = ctx.sso_session,
  }
end

--- Formatted string ready for lualine / statusline components.
---@return string
function M.component()
  local s = M.status()
  local name = s.display_name or s.profile
  if not name or name == '' then
    return ''
  end
  local parts = { icons.glyphs.aws, name }
  if s.kind ~= 'sso_role' and s.role and s.role ~= '' and s.role ~= name then
    table.insert(parts, '· ' .. s.role)
  end
  if s.region and s.region ~= '' then
    table.insert(parts, '(' .. s.region .. ')')
  end
  if s.is_local then
    table.insert(parts, icons.glyphs.local_badge)
  elseif s.read_only then
    table.insert(parts, '󰌾')
  end
  return table.concat(parts, ' ')
end

return M
