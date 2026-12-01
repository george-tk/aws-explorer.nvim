local config = require('aws-explorer.config')

local M = {}

---@class AwsExplorerContext
---@field profile? string
---@field aws_profile? string
---@field region? string
---@field endpoint_url? string
---@field env table<string, string>
---@field read_only boolean
---@field is_preset boolean

local state = {
  profile = nil,
  aws_profile = nil,
  region = nil,
  endpoint_url = nil,
  env = {},
  read_only = false,
  is_preset = false,
  expanded = {},
  cache = {},
  loading = {},
}

local function apply_profile(name, cfg)
  local preset = name and cfg.profiles and cfg.profiles[name] or nil
  if preset then
    state.profile = name
    state.aws_profile = preset.aws_profile
    state.region = preset.region or cfg.region or vim.env.AWS_REGION or vim.env.AWS_DEFAULT_REGION
    state.endpoint_url = preset.endpoint_url or cfg.endpoint_url
    state.env = vim.deepcopy(preset.env or {})
    state.read_only = preset.read_only == true
    state.is_preset = true
  else
    state.profile = name or vim.env.AWS_PROFILE
    state.aws_profile = state.profile
    state.region = cfg.region or vim.env.AWS_REGION or vim.env.AWS_DEFAULT_REGION
    state.endpoint_url = cfg.endpoint_url or vim.env.AWS_ENDPOINT_URL
    state.env = {}
    state.read_only = false
    state.is_preset = false
  end
end

function M.init(cfg)
  cfg = cfg or config.get()
  state.expanded = {}
  state.cache = {}
  state.loading = {}
  apply_profile(cfg.profile, cfg)
end

---@param name? string
function M.set_profile(name)
  apply_profile(name, config.get())
  state.cache = {}
  state.loading = {}
end

---@param region string
function M.set_region(region)
  state.region = region
  state.cache = {}
  state.loading = {}
end

---@return AwsExplorerContext
function M.context()
  return {
    profile = state.profile,
    aws_profile = state.aws_profile,
    region = state.region,
    endpoint_url = state.endpoint_url,
    env = vim.deepcopy(state.env),
    read_only = state.read_only,
    is_preset = state.is_preset,
  }
end

function M.clear_cache()
  state.cache = {}
  state.loading = {}
end

function M.reset()
  M.init(config.get())
end

return M
