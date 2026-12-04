local M = {}

function M.config_path()
  return vim.env.AWS_CONFIG_FILE or vim.fn.expand('~/.aws/config')
end

function M.credentials_path()
  return vim.env.AWS_SHARED_CREDENTIALS_FILE or vim.fn.expand('~/.aws/credentials')
end

---@param path string
---@return table<string, table<string, string>> sections
local function read_ini_sections(path)
  local sections = {}
  if vim.fn.filereadable(path) ~= 1 then
    return sections
  end
  local current = nil
  for _, line in ipairs(vim.fn.readfile(path)) do
    local header = line:match('^%s*%[(.-)%]%s*$')
    if header then
      current = vim.trim(header)
      sections[current] = sections[current] or {}
    elseif current and not line:match('^%s*[#;]') then
      local k, v = line:match('^%s*([%w_%-]+)%s*=%s*(.-)%s*$')
      if k and v then
        sections[current][k] = v
      end
    end
  end
  return sections
end

--- Upsert keys inside an INI section without clobbering unrelated sections or comments.
---@param path string
---@param section_header string
---@param kv_list { [1]: string, [2]: string }[]
local function upsert_ini_section(path, section_header, kv_list)
  local dir = vim.fn.fnamemodify(path, ':h')
  if vim.fn.isdirectory(dir) ~= 1 then
    vim.fn.mkdir(dir, 'p', 448) -- 0700
  end

  local lines = vim.fn.filereadable(path) == 1 and vim.fn.readfile(path) or {}
  local want = {}
  local order = {}
  for _, pair in ipairs(kv_list) do
    if pair[2] ~= nil and pair[2] ~= '' then
      want[pair[1]] = tostring(pair[2])
      table.insert(order, pair[1])
    end
  end

  local out = {}
  local in_target = false
  local found_target = false
  local written = {}

  local function flush_missing()
    for _, k in ipairs(order) do
      if not written[k] then
        table.insert(out, ('%s = %s'):format(k, want[k]))
        written[k] = true
      end
    end
  end

  for _, line in ipairs(lines) do
    local header = line:match('^%s*%[(.-)%]%s*$')
    if header then
      if in_target then
        flush_missing()
        in_target = false
      end
      if vim.trim(header) == section_header then
        in_target = true
        found_target = true
      end
      table.insert(out, line)
    elseif in_target then
      local k = line:match('^%s*([%w_%-]+)%s*=')
      if k and want[k] ~= nil then
        table.insert(out, ('%s = %s'):format(k, want[k]))
        written[k] = true
      else
        table.insert(out, line)
      end
    else
      table.insert(out, line)
    end
  end

  if in_target then
    flush_missing()
  elseif not found_target then
    if #out > 0 and out[#out] ~= '' then
      table.insert(out, '')
    end
    table.insert(out, '[' .. section_header .. ']')
    flush_missing()
  end

  vim.fn.writefile(out, path)
end

---@return { sso_sessions: table<string, table>, profiles: table<string, table> }
function M.load()
  local sso_sessions = {}
  local profiles = {}

  local cfg_sections = read_ini_sections(M.config_path())
  for header, kv in pairs(cfg_sections) do
    local sso_name = header:match('^sso%-session%s+(.+)$')
    if sso_name then
      sso_name = vim.trim(sso_name)
      sso_sessions[sso_name] = {
        name = sso_name,
        sso_start_url = kv.sso_start_url,
        sso_region = kv.sso_region,
        sso_registration_scopes = kv.sso_registration_scopes or 'sso:account:access',
      }
    else
      local prof_name = header:match('^profile%s+(.+)$') or (header == 'default' and 'default' or nil)
      if prof_name then
        prof_name = vim.trim(prof_name)
        profiles[prof_name] = {
          name = prof_name,
          sso_session = kv.sso_session,
          sso_start_url = kv.sso_start_url,
          sso_region = kv.sso_region,
          sso_account_id = kv.sso_account_id,
          sso_role_name = kv.sso_role_name,
          region = kv.region,
          endpoint_url = kv.endpoint_url,
          output = kv.output,
          is_local = kv.endpoint_url ~= nil and kv.endpoint_url ~= '',
          source = 'aws_config',
        }
      end
    end
  end

  local cred_sections = read_ini_sections(M.credentials_path())
  for header in pairs(cred_sections) do
    local prof_name = vim.trim(header)
    if prof_name ~= '' and not profiles[prof_name] then
      profiles[prof_name] = {
        name = prof_name,
        is_local = false,
        source = 'aws_credentials',
      }
    end
  end

  return {
    sso_sessions = sso_sessions,
    profiles = profiles,
  }
end

---@param url? string
---@return string
local function normalize_url(url)
  if type(url) ~= 'string' then
    return ''
  end
  return vim.trim(url):gsub('#/?$', ''):gsub('/+$', ''):lower()
end

--- Return deduplicated SSO portals (multiple [sso-session] blocks pointing to the
--- exact same sso_start_url collapse into one portal entry).
---@return table[]
function M.unique_sso_sessions()
  local data = M.load()
  local names = vim.tbl_keys(data.sso_sessions or {})
  table.sort(names)

  local by_url = {}
  local result = {}
  for _, name in ipairs(names) do
    local sess = data.sso_sessions[name]
    local key = normalize_url(sess.sso_start_url)
    if key == '' then
      key = 'name:' .. name
    end
    if not by_url[key] then
      by_url[key] = sess
      table.insert(result, sess)
    end
  end
  return result
end

---@param session_name string
---@param account_id string
---@param role_name string
---@return table|nil
function M.find_matching_profile(session_name, account_id, role_name)
  local data = M.load()
  for _, prof in pairs(data.profiles) do
    if
      prof.sso_account_id == account_id
      and prof.sso_role_name == role_name
      and (not session_name or prof.sso_session == session_name)
    then
      return prof
    end
  end
  return nil
end

---@param name string
---@param opts { sso_start_url: string, sso_region: string, sso_registration_scopes?: string }
function M.save_sso_session(name, opts)
  upsert_ini_section(M.config_path(), 'sso-session ' .. name, {
    { 'sso_start_url', opts.sso_start_url },
    { 'sso_region', opts.sso_region },
    { 'sso_registration_scopes', opts.sso_registration_scopes or 'sso:account:access' },
  })
end

---@param name string
---@param opts { sso_session: string, sso_account_id: string, sso_role_name: string, region?: string, output?: string }
function M.save_sso_profile(name, opts)
  local header = name == 'default' and 'default' or ('profile ' .. name)
  upsert_ini_section(M.config_path(), header, {
    { 'sso_session', opts.sso_session },
    { 'sso_account_id', opts.sso_account_id },
    { 'sso_role_name', opts.sso_role_name },
    { 'region', opts.region },
    { 'output', opts.output or 'json' },
  })
end

---@param name string
---@param opts { endpoint_url: string, region?: string, access_key?: string, secret_key?: string }
function M.save_local_profile(name, opts)
  local header = name == 'default' and 'default' or ('profile ' .. name)
  upsert_ini_section(M.config_path(), header, {
    { 'endpoint_url', opts.endpoint_url },
    { 'region', opts.region or 'us-east-1' },
    { 'output', 'json' },
  })
  upsert_ini_section(M.credentials_path(), name, {
    { 'aws_access_key_id', opts.access_key or 'test' },
    { 'aws_secret_access_key', opts.secret_key or 'test' },
  })
end

return M
