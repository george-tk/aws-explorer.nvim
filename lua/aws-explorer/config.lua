local M = {}

---@class AwsExplorerProfilePreset
---@field endpoint_url? string
---@field region? string
---@field aws_profile? string
---@field read_only? boolean
---@field env? table<string, string>

---@class AwsExplorerConfig
---@field aws_bin string
---@field profile? string
---@field region? string
---@field endpoint_url? string
---@field timeout_ms integer
---@field profiles table<string, AwsExplorerProfilePreset>
---@field ui { drawer: { position: 'left'|'right', width: integer } }
---@field s3 { page_size: integer, download_dir?: string, max_edit_bytes: integer }

M.defaults = {
  aws_bin = 'aws',
  profile = nil,
  region = nil,
  endpoint_url = nil,
  timeout_ms = 30000,
  profiles = {},
  ui = {
    drawer = {
      position = 'right',
      width = 38,
    },
  },
  s3 = {
    page_size = 100,
    download_dir = nil,
    max_edit_bytes = 5 * 1024 * 1024,
  },
}

---@type AwsExplorerConfig
local current = vim.deepcopy(M.defaults)

---@param opts? table
---@return AwsExplorerConfig
function M.setup(opts)
  current = vim.tbl_deep_extend('force', vim.deepcopy(M.defaults), opts or {})
  return current
end

---@return AwsExplorerConfig
function M.get()
  return current
end

return M
