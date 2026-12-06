local M = {}

M.glyphs = {
  aws = '󰸏',
  profile = '󰀄',
  region = '󰖟',
  local_badge = '󱘖',
  expanded = '',
  collapsed = '',
  loading = '󰔟',
  error = '󰅚',
  empty = '󰟢',
  more = '󰇘',
  s3 = '󰆼',
  bucket = '󰋊',
  folder_closed = '',
  folder_open = '',
  file = '󰈔',
  sqs = '󰞯',
  queue = '󰉋',
  queue_fifo = '󰒠',
  queue_dlq = '󱚝',
  metrics = '󰄨',
  messages = '󰍡',
  history = '󰋚',
  pin = '󰐃',
  secrets = '󰌋',
  secret = '󰟵',
  rotation = '󰑐',
  ec2 = '󰒋',
  instance = '󰇅',
  security_group = '󰒃',
  terminal = '',
  cloudwatch = '󰈈',
  log_group = '󰌱',
  log_stream = '󰦨',
  alarm = '󰀠',
}

local ext_icons = {
  json = { '', 'AwsExplorerIconJson' },
  yaml = { '', 'AwsExplorerIconConfig' },
  yml = { '', 'AwsExplorerIconConfig' },
  toml = { '', 'AwsExplorerIconConfig' },
  md = { '', 'AwsExplorerIconDoc' },
  txt = { '󰈙', 'AwsExplorerIconFile' },
  log = { '󰌱', 'AwsExplorerIconLog' },
  csv = { '󰈛', 'AwsExplorerIconData' },
  tsv = { '󰈛', 'AwsExplorerIconData' },
  sql = { '', 'AwsExplorerIconData' },
  xml = { '󰗀', 'AwsExplorerIconConfig' },
  html = { '', 'AwsExplorerIconCode' },
  js = { '', 'AwsExplorerIconCode' },
  ts = { '', 'AwsExplorerIconCode' },
  py = { '', 'AwsExplorerIconCode' },
  lua = { '', 'AwsExplorerIconCode' },
  sh = { '', 'AwsExplorerIconCode' },
  zip = { '', 'AwsExplorerIconArchive' },
  gz = { '', 'AwsExplorerIconArchive' },
  tar = { '', 'AwsExplorerIconArchive' },
  png = { '󰋩', 'AwsExplorerIconMedia' },
  jpg = { '󰋩', 'AwsExplorerIconMedia' },
  jpeg = { '󰋩', 'AwsExplorerIconMedia' },
  svg = { '󰋩', 'AwsExplorerIconMedia' },
  pdf = { '', 'AwsExplorerIconDoc' },
}

---@param filename string
---@return string icon
---@return string hl
function M.for_file(filename)
  local ok_dev, devicons = pcall(require, 'nvim-web-devicons')
  if ok_dev and devicons and devicons.get_icon then
    local ext = filename:match('%.([^./]+)$') or ''
    local icon, hl = devicons.get_icon(filename, ext, { default = false })
    if icon then
      return icon, hl or 'AwsExplorerIconFile'
    end
  end

  local ext = (filename:match('%.([^./]+)$') or ''):lower()
  local entry = ext_icons[ext]
  if entry then
    return entry[1], entry[2]
  end
  return M.glyphs.file, 'AwsExplorerIconFile'
end

---@param bytes? integer
---@return string
function M.format_bytes(bytes)
  if type(bytes) ~= 'number' or bytes < 0 then
    return ''
  end
  if bytes < 1024 then
    return string.format('%d B', bytes)
  elseif bytes < 1024 * 1024 then
    return string.format('%.1f KB', bytes / 1024)
  elseif bytes < 1024 * 1024 * 1024 then
    return string.format('%.1f MB', bytes / (1024 * 1024))
  end
  return string.format('%.2f GB', bytes / (1024 * 1024 * 1024))
end

return M
