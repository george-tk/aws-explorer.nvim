local config = require('aws-explorer.config')

local M = {}

local registry = {}
local order = {}

local BUILTIN = {
  s3 = 'aws-explorer.services.s3',
  sqs = 'aws-explorer.services.sqs',
  secretsmanager = 'aws-explorer.services.secretsmanager',
  ec2 = 'aws-explorer.services.ec2',
  cloudwatch = 'aws-explorer.services.cloudwatch',
}

---@param service table
function M.register(service)
  if not registry[service.id] then
    table.insert(order, service.id)
  end
  registry[service.id] = service
end

---@return table[]
function M.all()
  local list = {}
  for _, id in ipairs(order) do
    table.insert(list, registry[id])
  end
  return list
end

---@param id string
---@return table|nil
function M.get(id)
  return registry[id]
end

function M.reset()
  registry = {}
  order = {}
end

function M.load_defaults()
  local wanted = config.get().services or { 's3', 'sqs' }
  for _, id in ipairs(wanted) do
    if not registry[id] and BUILTIN[id] then
      M.register(require(BUILTIN[id]))
    end
  end
end

return M
