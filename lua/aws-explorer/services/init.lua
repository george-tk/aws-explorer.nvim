local M = {}

local registry = {}
local order = {}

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

function M.load_defaults()
  if not registry['s3'] then
    M.register(require('aws-explorer.services.s3'))
  end
end

return M
