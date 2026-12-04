local config = require('aws-explorer.config')
local aws_config = require('aws-explorer.aws_config')

local M = {}

---@class AwsExplorerContext
---@field kind 'profile'|'sso_role'
---@field profile? string
---@field display_name? string
---@field target_key? string
---@field aws_profile? string
---@field region? string
---@field endpoint_url? string
---@field sso_session? string
---@field sso_account_id? string
---@field sso_account_name? string
---@field sso_role_name? string
---@field env table<string, string>
---@field read_only boolean
---@field is_preset boolean
---@field is_local boolean

local state = {
  kind = 'profile',
  profile = nil,
  display_name = nil,
  target_key = nil,
  aws_profile = nil,
  region = nil,
  endpoint_url = nil,
  sso_session = nil,
  sso_account_id = nil,
  sso_account_name = nil,
  sso_role_name = nil,
  env = {},
  read_only = false,
  is_preset = false,
  is_local = false,
  read_only_overrides = {},
  portal_aliases = {},
  account_sort = 'alpha', -- 'alpha' | 'recent'
  account_last_used = {},
}

local function state_file()
  return vim.fn.stdpath('state') .. '/aws-explorer-state.json'
end

local function load_persisted()
  if config.get().persist_state == false then
    return {}
  end
  local path = state_file()
  if vim.fn.filereadable(path) ~= 1 then
    return {}
  end
  local ok, decoded = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), '\n'))
  return (ok and type(decoded) == 'table') and decoded or {}
end

local function save_persisted()
  if config.get().persist_state == false then
    return
  end
  local path = state_file()
  local dir = vim.fn.fnamemodify(path, ':h')
  if vim.fn.isdirectory(dir) ~= 1 then
    pcall(vim.fn.mkdir, dir, 'p')
  end
  local payload = {
    kind = state.kind,
    profile = state.profile,
    region = state.region,
    sso_session = state.sso_session,
    sso_account_id = state.sso_account_id,
    sso_account_name = state.sso_account_name,
    sso_role_name = state.sso_role_name,
    read_only_overrides = state.read_only_overrides,
    portal_aliases = state.portal_aliases,
    account_sort = state.account_sort,
    account_last_used = state.account_last_used,
  }
  pcall(vim.fn.writefile, { vim.json.encode(payload) }, path)
end

function M.get_account_sort()
  return state.account_sort == 'recent' and 'recent' or 'alpha'
end

function M.toggle_account_sort()
  state.account_sort = (state.account_sort == 'recent') and 'alpha' or 'recent'
  save_persisted()
  return state.account_sort
end

---@param account_id string
---@return integer
function M.account_last_used(account_id)
  return (account_id and state.account_last_used[account_id]) or 0
end

local function normalize_url(url)
  if type(url) ~= 'string' then
    return ''
  end
  return vim.trim(url):gsub('#/?$', ''):gsub('/+$', ''):lower()
end

---@param start_url? string
---@return string|nil
function M.get_portal_alias(start_url)
  local key = normalize_url(start_url)
  if key == '' then
    return nil
  end
  local alias = state.portal_aliases[key]
  return (type(alias) == 'string' and alias ~= '') and alias or nil
end

---@param start_url string
---@param alias string
function M.set_portal_alias(start_url, alias)
  local key = normalize_url(start_url)
  if key == '' then
    return
  end
  local clean = vim.trim(alias or '')
  state.portal_aliases[key] = clean ~= '' and clean or nil
  save_persisted()
end

function M.sso_role_key(session_name, account_id, role_name)
  return ('sso:%s:%s:%s'):format(session_name or '', account_id or '', role_name or '')
end

local function apply_sso_role(opts, cfg)
  local acct_label = opts.account_name or opts.account_id or 'account'
  local role_label = opts.role_name or 'role'
  local tkey = M.sso_role_key(opts.sso_session, opts.account_id, opts.role_name)

  state.kind = 'sso_role'
  state.profile = nil
  state.aws_profile = nil
  state.display_name = acct_label .. ' · ' .. role_label
  state.target_key = tkey
  state.sso_session = opts.sso_session
  state.sso_account_id = opts.account_id
  state.sso_account_name = opts.account_name or opts.account_id
  state.sso_role_name = opts.role_name
  state.region = opts.region or cfg.region or (cfg.sso and cfg.sso.default_region) or 'eu-west-2'
  state.endpoint_url = nil
  state.env = {}
  state.is_preset = false
  state.is_local = false
  state.read_only = state.read_only_overrides[tkey] == true
end

local function resolve_initial_profile(cfg, persisted, disk)
  if cfg.profile and cfg.profile ~= '' then
    return cfg.profile
  end

  local function exists(name)
    if not name or name == '' then
      return false
    end
    return (cfg.profiles and cfg.profiles[name] ~= nil) or (disk.profiles and disk.profiles[name] ~= nil)
  end

  if exists(persisted.profile) then
    return persisted.profile
  end
  if vim.env.AWS_PROFILE and vim.env.AWS_PROFILE ~= '' then
    return vim.env.AWS_PROFILE
  end

  local disk_names = vim.tbl_keys(disk.profiles or {})
  table.sort(disk_names)
  if #disk_names > 0 then
    return disk_names[1]
  end

  local preset_names = vim.tbl_keys(cfg.profiles or {})
  table.sort(preset_names)
  if #preset_names > 0 then
    return preset_names[1]
  end

  return nil
end

local function apply_profile(name, cfg, disk)
  disk = disk or aws_config.load()
  local preset = name and cfg.profiles and cfg.profiles[name] or nil
  local disk_prof = name and disk.profiles and disk.profiles[name] or nil

  state.kind = 'profile'
  if preset then
    state.profile = name
    state.display_name = name
    state.target_key = name
    state.aws_profile = preset.aws_profile
    state.region = preset.region or cfg.region or vim.env.AWS_REGION or vim.env.AWS_DEFAULT_REGION
    state.endpoint_url = preset.endpoint_url or cfg.endpoint_url
    state.sso_session = nil
    state.sso_account_id = nil
    state.sso_account_name = nil
    state.sso_role_name = nil
    state.env = vim.deepcopy(preset.env or {})
    state.is_preset = true
    state.is_local = (state.endpoint_url ~= nil and state.endpoint_url ~= '')
    if state.read_only_overrides[name] ~= nil then
      state.read_only = state.read_only_overrides[name] == true
    else
      state.read_only = preset.read_only == true
    end
  else
    state.profile = name or vim.env.AWS_PROFILE
    state.display_name = state.profile
    state.target_key = state.profile
    state.aws_profile = state.profile
    state.region = (disk_prof and disk_prof.region)
      or cfg.region
      or vim.env.AWS_REGION
      or vim.env.AWS_DEFAULT_REGION
    state.endpoint_url = (disk_prof and disk_prof.endpoint_url) or cfg.endpoint_url or vim.env.AWS_ENDPOINT_URL
    state.sso_session = disk_prof and disk_prof.sso_session or nil
    state.sso_account_id = disk_prof and disk_prof.sso_account_id or nil
    state.sso_account_name = nil
    state.sso_role_name = disk_prof and disk_prof.sso_role_name or nil
    state.env = {}
    state.is_preset = false
    state.is_local = (state.endpoint_url ~= nil and state.endpoint_url ~= '')
    state.read_only = state.profile and state.read_only_overrides[state.profile] == true or false
  end
end

function M.init(cfg)
  cfg = cfg or config.get()
  local persisted = load_persisted()
  local disk = aws_config.load()
  state.read_only_overrides = type(persisted.read_only_overrides) == 'table' and persisted.read_only_overrides or {}
  state.portal_aliases = type(persisted.portal_aliases) == 'table' and persisted.portal_aliases or {}
  state.account_sort = persisted.account_sort == 'recent' and 'recent' or 'alpha'
  state.account_last_used = type(persisted.account_last_used) == 'table' and persisted.account_last_used or {}

  if
    not (cfg.profile and cfg.profile ~= '')
    and persisted.kind == 'sso_role'
    and persisted.sso_session
    and persisted.sso_account_id
    and persisted.sso_role_name
    and disk.sso_sessions
    and disk.sso_sessions[persisted.sso_session]
  then
    apply_sso_role({
      sso_session = persisted.sso_session,
      account_id = persisted.sso_account_id,
      account_name = persisted.sso_account_name,
      role_name = persisted.sso_role_name,
      region = persisted.region or disk.sso_sessions[persisted.sso_session].sso_region,
    }, cfg)
    return
  end

  local initial = resolve_initial_profile(cfg, persisted, disk)
  apply_profile(initial, cfg, disk)
  if persisted.kind ~= 'sso_role' and persisted.profile == state.profile and persisted.region and not cfg.region then
    state.region = persisted.region
  end
end

---@param name? string
function M.set_profile(name)
  apply_profile(name, config.get())
  save_persisted()
end

---@param opts { sso_session: string, account_id: string, account_name?: string, role_name: string, region?: string }
function M.set_sso_role(opts)
  if opts and opts.account_id then
    state.account_last_used[opts.account_id] = os.time()
  end
  apply_sso_role(opts, config.get())
  save_persisted()
end

---@param region string
function M.set_region(region)
  state.region = region
  save_persisted()
end

---@param target_key? string
---@return boolean read_only
function M.is_read_only(target_key)
  local key = target_key or state.target_key or state.profile
  if not key then
    return false
  end
  if state.read_only_overrides[key] ~= nil then
    return state.read_only_overrides[key] == true
  end
  local preset = config.get().profiles and config.get().profiles[key]
  return preset and preset.read_only == true or false
end

---@param target_key? string
---@return boolean new_value
function M.toggle_read_only(target_key)
  local key = target_key or state.target_key or state.profile
  if not key then
    return false
  end
  local next_val = not M.is_read_only(key)
  state.read_only_overrides[key] = next_val
  if key == state.target_key or key == state.profile then
    state.read_only = next_val
  end
  save_persisted()
  return next_val
end

---@return AwsExplorerContext
function M.context()
  return {
    kind = state.kind,
    profile = state.profile,
    display_name = state.display_name or state.profile,
    target_key = state.target_key or state.profile,
    aws_profile = state.aws_profile,
    region = state.region,
    endpoint_url = state.endpoint_url,
    sso_session = state.sso_session,
    sso_account_id = state.sso_account_id,
    sso_account_name = state.sso_account_name,
    sso_role_name = state.sso_role_name,
    env = vim.deepcopy(state.env),
    read_only = state.read_only,
    is_preset = state.is_preset,
    is_local = state.is_local,
  }
end

function M.clear_cache() end

function M.reset()
  state.read_only_overrides = {}
  state.portal_aliases = {}
  state.account_sort = 'alpha'
  state.account_last_used = {}
  M.init(config.get())
end

return M
