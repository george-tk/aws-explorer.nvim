local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local aws_config = require('aws-explorer.aws_config')
local sso = require('aws-explorer.sso')
local icons = require('aws-explorer.ui.icons')
local inline_input = require('aws-explorer.ui.inline_input')
local popup = require('aws-explorer.ui.popup')

local M = {}

local expanded = {}
local accounts_cache = {}
local roles_cache = {}
local loading = {}
local errors = {}

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = 'AWS Explorer' })
end

local function sanitize_name(s)
  return (s or ''):lower():gsub('[^%w_%-]+', '-'):gsub('^%-+', ''):gsub('%-+$', '')
end

function M.reset()
  expanded = {}
  accounts_cache = {}
  roles_cache = {}
  loading = {}
  errors = {}
end

function M.is_expanded(id)
  return expanded[id] == true
end

local function fetch_session_accounts(sess, sid, refresh)
  if loading[sid] then
    return
  end
  loading[sid] = true
  errors[sid] = nil
  refresh(sid)
  sso.list_accounts(sess, function(err, accts)
    loading[sid] = nil
    if err then
      errors[sid] = err
    else
      accounts_cache[sid] = accts or {}
      errors[sid] = nil
    end
    refresh(sid)
  end)
end

--- Auto-expand configured SSO portals when opening `P` so Accounts appear immediately.
---@param refresh fun(focus_id?: string)
function M.on_open(refresh)
  for _, sess in ipairs(aws_config.unique_sso_sessions()) do
    local sid = 'sso::session::' .. sess.name
    expanded[sid] = true
    if not accounts_cache[sid] and not loading[sid] then
      local tok = sso.find_cached_token(sess.sso_start_url)
      if tok then
        fetch_session_accounts(sess, sid, refresh)
      end
    end
  end
end

--- Build clean AWS Access Portal-style items:
---   1. Local profiles (floci, etc.)
---   2. SSO Portals -> Accounts -> Roles (ephemeral STS sessions, no ~/.aws/config spam)
---   3. Action rows (Add SSO Portal / Add Local Profile)
---   4. Collapsed "Static Profiles" node (only if non-SSO static profiles exist)
---@return table[]
function M.build_items()
  local cfg = config.get()
  local ctx = state.context()
  local disk = aws_config.load()
  local items = {}

  -- 1. Local profiles (setup presets + ~/.aws/config entries with endpoint_url)
  local local_seen = {}
  local local_names = {}
  for name, preset in pairs(cfg.profiles or {}) do
    if preset.endpoint_url and preset.endpoint_url ~= '' then
      local_seen[name] = { region = preset.region or 'us-east-1', endpoint_url = preset.endpoint_url }
      table.insert(local_names, name)
    end
  end
  for name, prof in pairs(disk.profiles or {}) do
    if prof.is_local and not local_seen[name] then
      local_seen[name] = { region = prof.region or 'us-east-1', endpoint_url = prof.endpoint_url }
      table.insert(local_names, name)
    end
  end
  table.sort(local_names)
  for _, name in ipairs(local_names) do
    local info = local_seen[name]
    local active = (ctx.kind == 'profile' and ctx.profile == name)
    local ro = state.is_read_only(name)
    local badge = (active and '● ' or '') .. (ro and '󰌾 ' or '')
    table.insert(items, {
      text = name .. ' local ' .. (info.region or ''),
      depth = 0,
      node = {
        id = 'prof::' .. name,
        kind = 'profile',
        name = name,
        target_key = name,
        label = badge .. name,
        icon = icons.glyphs.local_badge,
        icon_hl = 'AwsExplorerLocalBadge',
        hl = active and 'AwsExplorerService' or 'AwsExplorerFile',
        meta = 'local · ' .. (info.region or 'us-east-1'),
        is_local = true,
        expandable = false,
      },
    })
  end

  -- 2. SSO Portals -> Accounts -> Roles (deduplicated by sso_start_url)
  for _, sess in ipairs(aws_config.unique_sso_sessions()) do
    local sname = sess.name
    local display = state.get_portal_alias(sess.sso_start_url) or sname
    local sid = 'sso::session::' .. sname
    local tok = sso.find_cached_token(sess.sso_start_url)
    local smeta = tok and ('● ' .. sso.format_remaining(tok.remaining_secs)) or '○ login'

    table.insert(items, {
      text = 'sso ' .. display .. ' ' .. sname,
      depth = 0,
      node = {
        id = sid,
        kind = 'sso_session',
        name = sname,
        label = display,
        session = sess,
        icon = '󰢁',
        icon_hl = tok and 'AwsExplorerLocalBadge' or 'AwsExplorerMeta',
        hl = 'AwsExplorerBucket',
        meta = smeta,
        expandable = true,
      },
    })

    if expanded[sid] then
      if loading[sid] then
        table.insert(items, {
          text = 'loading',
          depth = 1,
          parent_id = sid,
          node = {
            id = sid .. '::loading',
            kind = 'loading',
            label = 'loading accounts...',
            icon = icons.glyphs.loading,
            icon_hl = 'AwsExplorerLoading',
            hl = 'AwsExplorerLoading',
          },
        })
      elseif errors[sid] then
        table.insert(items, {
          text = 'error ' .. errors[sid],
          depth = 1,
          parent_id = sid,
          node = {
            id = sid .. '::error',
            kind = 'error',
            label = errors[sid]:gsub('\n', ' '),
            icon = icons.glyphs.error,
            icon_hl = 'AwsExplorerError',
            hl = 'AwsExplorerError',
          },
        })
      elseif not accounts_cache[sid] then
        table.insert(items, {
          text = 'login ' .. sname,
          depth = 1,
          parent_id = sid,
          node = {
            id = sid .. '::login_hint',
            kind = 'sso_login_hint',
            session = sess,
            label = 'Press l to sign in & load accounts',
            icon = '󰌆',
            icon_hl = 'AwsExplorerMore',
            hl = 'AwsExplorerMore',
            expandable = false,
          },
        })
      else
        local accts = vim.deepcopy(accounts_cache[sid] or {})
        local sort_mode = state.get_account_sort()
        table.sort(accts, function(a, b)
          if sort_mode == 'recent' then
            local ta = state.account_last_used(a.accountId)
            local tb = state.account_last_used(b.accountId)
            if ta ~= tb then
              return ta > tb
            end
          end
          return (a.accountName or a.accountId or ''):lower() < (b.accountName or b.accountId or ''):lower()
        end)

        for _, acct in ipairs(accts) do
          local aid = 'sso::acct::' .. sname .. '::' .. acct.accountId
          table.insert(items, {
            text = table.concat({ display, acct.accountName or '', acct.accountId or '' }, ' '),
            depth = 1,
            parent_id = sid,
            node = {
              id = aid,
              kind = 'sso_account',
              name = acct.accountName or acct.accountId,
              label = acct.accountName or acct.accountId,
              account_id = acct.accountId,
              email = acct.emailAddress,
              portal_label = display,
              session = sess,
              meta = acct.accountId or '',
              icon = '󰌾',
              icon_hl = 'AwsExplorerFolder',
              hl = 'AwsExplorerFolder',
              expandable = true,
            },
          })

          if expanded[aid] then
            if loading[aid] then
              table.insert(items, {
                text = 'loading',
                depth = 2,
                parent_id = aid,
                node = {
                  id = aid .. '::loading',
                  kind = 'loading',
                  label = 'loading roles...',
                  icon = icons.glyphs.loading,
                  icon_hl = 'AwsExplorerLoading',
                  hl = 'AwsExplorerLoading',
                },
              })
            elseif errors[aid] then
              table.insert(items, {
                text = 'error ' .. errors[aid],
                depth = 2,
                parent_id = aid,
                node = {
                  id = aid .. '::error',
                  kind = 'error',
                  label = errors[aid]:gsub('\n', ' '),
                  icon = icons.glyphs.error,
                  icon_hl = 'AwsExplorerError',
                  hl = 'AwsExplorerError',
                },
              })
            else
              for _, r in ipairs(roles_cache[aid] or {}) do
                local tkey = state.sso_role_key(sname, acct.accountId, r.roleName)
                local active = (ctx.kind == 'sso_role' and ctx.target_key == tkey)
                local ro = state.is_read_only(tkey)
                local badge = (active and '● ' or '') .. (ro and '󰌾 ' or '')
                local role_region = sess.sso_region or cfg.sso.default_region or 'eu-west-2'
                table.insert(items, {
                  text = table.concat({ sname, acct.accountName or '', r.roleName or '' }, ' '),
                  depth = 2,
                  parent_id = aid,
                  node = {
                    id = 'sso::role::' .. sname .. '::' .. acct.accountId .. '::' .. r.roleName,
                    kind = 'sso_role',
                    name = r.roleName,
                    target_key = tkey,
                    label = badge .. r.roleName,
                    role_name = r.roleName,
                    account_id = acct.accountId,
                    account_name = acct.accountName or acct.accountId,
                    region = role_region,
                    session = sess,
                    icon = icons.glyphs.profile,
                    icon_hl = active and 'AwsExplorerService' or 'AwsExplorerFile',
                    hl = active and 'AwsExplorerService' or 'AwsExplorerFile',
                    meta = role_region,
                    expandable = false,
                  },
                })
              end
            end
          end
        end
      end
    end
  end

  -- 3. Action rows
  table.insert(items, {
    text = 'add sso portal session',
    depth = 0,
    node = {
      id = 'action::add_sso',
      kind = 'add_sso',
      label = 'Add SSO Portal...',
      icon = '󰐕',
      icon_hl = 'AwsExplorerMore',
      hl = 'AwsExplorerMore',
      expandable = false,
    },
  })
  table.insert(items, {
    text = 'add local floci profile endpoint',
    depth = 0,
    node = {
      id = 'action::add_local',
      kind = 'add_local',
      label = 'Add Local Profile (Floci)...',
      icon = '󰐕',
      icon_hl = 'AwsExplorerLocalBadge',
      hl = 'AwsExplorerLocalBadge',
      expandable = false,
    },
  })

  return items
end

function M.add_sso_wizard(list_win, on_done)
  inline_input.open({
    prompt = 'SSO Session Name (e.g. work)',
    win = list_win,
    on_confirm = function(session_name)
      local sname = sanitize_name(session_name)
      if sname == '' then
        return
      end
      inline_input.open({
        prompt = 'SSO Start URL (https://...awsapps.com/start#/)',
        win = list_win,
        on_confirm = function(start_url)
          if start_url == '' then
            return
          end
          inline_input.open({
            prompt = 'SSO Region',
            default = config.get().sso.default_region or 'eu-west-2',
            win = list_win,
            on_confirm = function(region)
              aws_config.save_sso_session(sname, {
                sso_start_url = start_url,
                sso_region = region,
              })
              state.set_portal_alias(start_url, sname)
              notify('Saved SSO portal `' .. sname .. '` to ~/.aws/config')
              sso.login({ session = sname }, function(ok, err)
                if not ok then
                  notify(err or 'SSO login failed', vim.log.levels.ERROR)
                end
                if on_done then
                  on_done(sname, ok)
                end
              end)
            end,
          })
        end,
      })
    end,
  })
end

function M.add_local_wizard(list_win, on_done)
  inline_input.open({
    prompt = 'Local Profile Name',
    default = 'floci',
    win = list_win,
    on_confirm = function(name)
      local pname = sanitize_name(name)
      if pname == '' then
        return
      end
      inline_input.open({
        prompt = 'Endpoint URL',
        default = 'http://localhost:4566',
        win = list_win,
        on_confirm = function(url)
          inline_input.open({
            prompt = 'Region',
            default = 'us-east-1',
            win = list_win,
            on_confirm = function(region)
              aws_config.save_local_profile(pname, {
                endpoint_url = url,
                region = region,
              })
              notify('Saved local profile `' .. pname .. '` to ~/.aws/config')
              if on_done then
                on_done(pname)
              end
            end,
          })
        end,
      })
    end,
  })
end

--- Handle `l` / `<M-l>` on a node inside the Accounts & Roles switcher.
---@param node table
---@param ctx { list_win: integer, refresh: fun(focus_id?: string), activate_profile: fun(name: string), activate_sso_role: fun(opts: table) }
function M.handle_select(node, ctx)
  if not node then
    return
  end

  if node.kind == 'profile' then
    ctx.activate_profile(node.name)
    return
  end

  if node.kind == 'static_group' then
    expanded[node.id] = not expanded[node.id] or nil
    ctx.refresh(node.id)
    return
  end

  if node.kind == 'add_sso' then
    M.add_sso_wizard(ctx.list_win, function(sname, ok)
      if ok and sname then
        local sid = 'sso::session::' .. sname
        expanded[sid] = true
        accounts_cache[sid] = nil
        local disk = aws_config.load()
        local sess = disk.sso_sessions[sname]
        if sess then
          fetch_session_accounts(sess, sid, ctx.refresh)
          return
        end
      end
      ctx.refresh()
    end)
    return
  end

  if node.kind == 'add_local' then
    M.add_local_wizard(ctx.list_win, function(pname)
      ctx.activate_profile(pname)
    end)
    return
  end

  if node.kind == 'sso_login_hint' and node.session then
    local sid = 'sso::session::' .. node.session.name
    fetch_session_accounts(node.session, sid, ctx.refresh)
    return
  end

  if node.kind == 'sso_session' then
    if expanded[node.id] then
      expanded[node.id] = nil
      ctx.refresh(node.id)
      return
    end
    expanded[node.id] = true
    if accounts_cache[node.id] then
      ctx.refresh(node.id)
      return
    end
    fetch_session_accounts(node.session, node.id, ctx.refresh)
    return
  end

  if node.kind == 'sso_account' then
    if expanded[node.id] then
      expanded[node.id] = nil
      ctx.refresh(node.id)
      return
    end
    expanded[node.id] = true
    if roles_cache[node.id] then
      ctx.refresh(node.id)
      return
    end
    loading[node.id] = true
    errors[node.id] = nil
    ctx.refresh(node.id)
    sso.list_roles(node.session, node.account_id, function(err, roles)
      loading[node.id] = nil
      if err then
        errors[node.id] = err
      else
        roles_cache[node.id] = roles or {}
        errors[node.id] = nil
      end
      ctx.refresh(node.id)
    end)
    return
  end

  if node.kind == 'sso_role' then
    -- Ephemeral STS role session: instant activation, zero ~/.aws/config writes!
    ctx.activate_sso_role({
      sso_session = node.session.name,
      account_id = node.account_id,
      account_name = node.account_name,
      role_name = node.role_name,
      region = node.region,
    })
  end
end

function M.inspect(node)
  if not node then
    return
  end
  if node.kind == 'sso_account' then
    local lu = state.account_last_used(node.account_id)
    popup.show('AWS Account: ' .. node.name, {
      'Account Name: ' .. tostring(node.name),
      'Account ID:   ' .. tostring(node.account_id or 'unknown'),
      'Email:        ' .. tostring(node.email or 'unknown'),
      'SSO Portal:   ' .. tostring(node.portal_label or (node.session and node.session.name) or 'unknown'),
      'Last Used:    ' .. (lu > 0 and os.date('%Y-%m-%d %H:%M:%S', lu) or 'never'),
    })
  elseif node.kind == 'sso_role' then
    local rc = node.session
        and sso.peek_role_credentials(node.session.name, node.account_id, node.role_name)
      or nil
    local ro = state.is_read_only(node.target_key)
    popup.show('IAM Role: ' .. node.role_name, {
      'Role:         ' .. tostring(node.role_name),
      'Account:      ' .. tostring(node.account_name),
      'Account ID:   ' .. tostring(node.account_id),
      'Region:       ' .. tostring(node.region),
      'Read-Only:    ' .. (ro and 'yes (󰌾)' or 'no'),
      'Role Creds:   ' .. (rc and sso.format_remaining(rc.remaining_secs) or 'fetched on select'),
    })
  elseif node.kind == 'sso_session' and node.session then
    local tok = sso.find_cached_token(node.session.sso_start_url)
    popup.show('SSO Portal: ' .. (node.label or node.name), {
      'Display Name:   ' .. tostring(node.label or node.name),
      'Config Session: ' .. tostring(node.name),
      'Start URL:      ' .. tostring(node.session.sso_start_url or 'unknown'),
      'SSO Region:     ' .. tostring(node.session.sso_region or 'unknown'),
      'Portal Token:   ' .. (tok and sso.format_remaining(tok.remaining_secs) or 'expired / not logged in'),
      'Account Sort:   ' .. (state.get_account_sort() == 'recent' and 'Recently Used (s)' or 'Alphabetical (s)'),
    })
  elseif node.kind == 'profile' then
    local ro = state.is_read_only(node.target_key)
    popup.show('Profile: ' .. node.name, {
      'Name:       ' .. tostring(node.name),
      'Type:       ' .. (node.is_local and 'Local Emulator' or 'AWS Profile'),
      'Details:    ' .. tostring(node.meta or ''),
      'Read-Only:  ' .. (ro and 'yes (󰌾)' or 'no'),
    })
  end
end

function M.rename_portal(node, list_win, refresh)
  if not (node and node.kind == 'sso_session' and node.session and node.session.sso_start_url) then
    return
  end
  inline_input.open({
    prompt = 'Portal display name',
    default = node.label or node.name,
    win = list_win,
    row_offset = 0,
    on_confirm = function(val)
      state.set_portal_alias(node.session.sso_start_url, val)
      refresh(node.id)
    end,
  })
end

function M.collapse(node_id)
  if expanded[node_id] then
    expanded[node_id] = nil
    return true
  end
  return false
end

function M.force_login(node, refresh)
  if not node then
    return
  end
  local opts = nil
  if node.kind == 'sso_session' or node.kind == 'sso_account' or node.kind == 'sso_role' or node.kind == 'sso_login_hint' then
    opts = { session = node.session and node.session.name }
  elseif node.kind == 'profile' and not node.is_local then
    opts = { profile = node.name }
  end
  if not opts then
    notify('Local profiles do not require SSO login', vim.log.levels.INFO)
    return
  end
  sso.login(opts, function(ok, err)
    if not ok then
      notify(err or 'SSO login failed', vim.log.levels.ERROR)
    end
    sso.invalidate_role_credentials()
    accounts_cache = {}
    roles_cache = {}
    if opts.session then
      local disk = aws_config.load()
      local sess = disk.sso_sessions[opts.session]
      if sess then
        local sid = 'sso::session::' .. opts.session
        expanded[sid] = true
        fetch_session_accounts(sess, sid, refresh)
        return
      end
    end
    refresh(node.id)
  end)
end

return M
