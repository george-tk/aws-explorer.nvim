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
---@field persist_state boolean
---@field profiles table<string, AwsExplorerProfilePreset>
---@field sso { auto_login: boolean, default_region: string }
---@field ui { drawer: { position: 'left'|'right', width: integer } }
---@field services string[]
---@field s3 { page_size: integer, download_dir?: string, max_edit_bytes: integer, max_preview_bytes: integer }
---@field sqs { max_messages: integer, wait_time_seconds: integer, history_limit: integer }
---@field secretsmanager { include_deleted: boolean, clipboard_clear_secs: integer }
---@field ec2 { ssh_user: string, metrics_refresh_secs: integer, terminal_opener?: fun(cmd: string[], opts: table): table|nil }

M.defaults = {
  aws_bin = 'aws',
  profile = nil,
  region = nil,
  endpoint_url = nil,
  timeout_ms = 30000,
  persist_state = true,
  profiles = {},
  services = { 's3', 'sqs', 'secretsmanager', 'ec2', 'cloudwatch' },
  sso = {
    auto_login = true,
    default_region = 'eu-west-2',
  },
  ui = {
    drawer = {
      position = 'right',
      width = 38,
      wide_width = 0.55,
    },
  },
  s3 = {
    page_size = 1000,
    download_dir = nil,
    max_edit_bytes = 5 * 1024 * 1024,
    max_preview_bytes = 128 * 1024,
  },
  sqs = {
    max_messages = 10,
    wait_time_seconds = 1,
    history_limit = 25,
  },
  secretsmanager = {
    include_deleted = true,
    clipboard_clear_secs = 30,
  },
  ec2 = {
    ssh_user = 'ec2-user',
    metrics_refresh_secs = 30,
    terminal_opener = nil,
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
