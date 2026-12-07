local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')
local icons = require('aws-explorer.ui.icons')
local popup = require('aws-explorer.ui.popup')
local metrics_ui = require('aws-explorer.ui.metrics')
local json_ui = require('aws-explorer.ui.json')
local card = require('aws-explorer.ui.card')

local M = {
  id = 'ec2',
  name = 'EC2',
  keymaps = {
    { key = 's', desc = 'SSM Shell Session (bottom terminal)', fn = 'ssm_session' },
    { key = 'M', desc = 'Live Metrics Dashboard (Braille charts)', fn = 'metrics' },
    { key = 'c', desc = 'Connect / Run (SSM, top, SSH, RunCmd)', fn = 'connect_menu' },
    { key = 'f', desc = 'SSM Port Forward & Tunnels', fn = 'port_forward' },
    { key = 'b', desc = 'Power actions (Start / Stop / Reboot)', fn = 'power', mutating = true },
    { key = 'o', desc = 'Console output', fn = 'console_output' },
  },
  default_sort = { id = 'state', desc = false },
  default_preview = true,
}

local ssh_users = {} -- [instance_id] = username
local active_tunnels = {} -- { id, label, instance_id, local_port, remote, job }
local active_metrics = nil -- { node_id: string, ctrl: table }

local function stop_active_metrics()
  if active_metrics and active_metrics.ctrl and active_metrics.ctrl.stop then
    pcall(active_metrics.ctrl.stop)
  end
  active_metrics = nil
end

function M.clear_preview_cache()
  stop_active_metrics()
end

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = 'AWS Explorer (EC2)' })
end

local function ensure_writable()
  if state.context().read_only then
    notify('Active profile is read-only (󰌾). Mutation blocked.', vim.log.levels.WARN)
    return false
  end
  return true
end

local function yank(text, label)
  vim.fn.setreg('+', text)
  vim.fn.setreg('"', text)
  notify(('Yanked %s: %s'):format(label, text))
end

local function active_tunnel_count(instance_id)
  local n = 0
  for _, t in ipairs(active_tunnels) do
    if t.instance_id == instance_id then
      n = n + 1
    end
  end
  return n
end

local function show_output_in_preview(picker, title, lines, ft)
  local ok_d, drawer = pcall(require, 'aws-explorer.ui.drawer')
  if ok_d and drawer.show_in_preview(picker, title, lines, { ft = ft or 'log', wrap = true, focus = true }) then
    return
  end
  popup.show(title, lines, { ft = ft or 'log' })
end

-------------------------------------------------------------------------------
-- Pure Formatters & Node Builders
-------------------------------------------------------------------------------

local STATE_META = {
  running = { icon = '●', label = '● running', hl = 'DiagnosticOk', rank = '1' },
  pending = { icon = '◐', label = '◐ pending', hl = 'DiagnosticWarn', rank = '2' },
  stopping = { icon = '◐', label = '◐ stopping', hl = 'DiagnosticWarn', rank = '3' },
  ['shutting-down'] = { icon = '◐', label = '◐ shutting', hl = 'DiagnosticWarn', rank = '4' },
  stopped = { icon = '○', label = '○ stopped', hl = 'Comment', rank = '5' },
  terminated = { icon = '✕', label = '✕ terminated', hl = 'DiagnosticError', rank = '6' },
}

---@param state_name? string
---@return { icon: string, label: string, hl: string, rank: string }
function M.format_state(state_name)
  local key = tostring(state_name or 'unknown'):lower()
  return STATE_META[key] or { icon = '?', label = '? ' .. key, hl = 'Comment', rank = '9' }
end

---@param tags? table[]
---@return string|nil
function M.tag_value(tags, key)
  for _, t in ipairs(tags or {}) do
    if t.Key == key and t.Value and t.Value ~= '' then
      return t.Value
    end
  end
  return nil
end

---@param inst table
---@return table
function M.make_instance_node(inst)
  local id = inst.InstanceId or 'unknown'
  local name_tag = M.tag_value(inst.Tags, 'Name')
  local state_name = (inst.State and inst.State.Name) or 'unknown'
  local sm = M.format_state(state_name)
  local ip = inst.PrivateIpAddress or inst.PublicIpAddress or '—'
  local az = (inst.Placement and inst.Placement.AvailabilityZone) or ''
  local region = az ~= '' and az:sub(1, -2) or (state.context().region or 'us-east-1')
  return {
    id = 'ec2::instance::' .. id,
    service = 'ec2',
    kind = 'instance',
    instance_id = id,
    name = name_tag or id,
    label = name_tag and (name_tag .. ' (' .. id .. ')') or id,
    state_name = state_name,
    state_label = sm.label,
    state_hl = sm.hl,
    state_rank = sm.rank .. '_' .. (name_tag or id):lower(),
    instance_type = inst.InstanceType or '—',
    ip = ip,
    private_ip = inst.PrivateIpAddress,
    public_ip = inst.PublicIpAddress,
    az = az,
    vpc_id = inst.VpcId,
    subnet_id = inst.SubnetId,
    key_name = inst.KeyName,
    launch_time = inst.LaunchTime,
    iam_profile = inst.IamInstanceProfile and inst.IamInstanceProfile.Arn or nil,
    security_groups = inst.SecurityGroups or {},
    tags = inst.Tags or {},
    arn = ('arn:aws:ec2:%s::instance/%s'):format(region, id),
    raw = inst,
    icon = icons.glyphs.instance,
    icon_hl = sm.hl,
    hl = state_name == 'terminated' and 'Comment' or 'AwsExplorerFile',
    expandable = false,
  }
end

---@param sg table
---@return table
function M.make_sg_node(sg)
  local id = sg.GroupId or 'unknown'
  local name = sg.GroupName or id
  local in_cnt = #(sg.IpPermissions or {})
  local out_cnt = #(sg.IpPermissionsEgress or {})
  local region = state.context().region or 'us-east-1'
  return {
    id = 'ec2::sg::' .. id,
    service = 'ec2',
    kind = 'security_group',
    group_id = id,
    name = name,
    label = name .. ' (' .. id .. ')',
    description = sg.Description,
    vpc_id = sg.VpcId,
    ingress = sg.IpPermissions or {},
    egress = sg.IpPermissionsEgress or {},
    rules_summary = ('%d in · %d out'):format(in_cnt, out_cnt),
    arn = ('arn:aws:ec2:%s::security-group/%s'):format(region, id),
    raw = sg,
    icon = icons.glyphs.security_group,
    icon_hl = 'AwsExplorerIconConfig',
    hl = 'AwsExplorerFile',
    expandable = false,
  }
end

---@param perms table[]
---@param dir string
---@return string[]
function M.format_sg_rules(perms, dir)
  if type(perms) ~= 'table' or #perms == 0 then
    return { ('  (no %s rules)'):format(dir) }
  end
  local lines = {
    string.format('  %-8s  %-13s  %-22s  %s', 'Proto', 'Ports', dir == 'inbound' and 'Source' or 'Destination', 'Description'),
    '  ' .. string.rep('─', 74),
  }
  for _, p in ipairs(perms) do
    local proto = p.IpProtocol == '-1' and 'ALL' or tostring(p.IpProtocol or 'ALL')
    local ports = 'ALL'
    if p.FromPort ~= nil and p.ToPort ~= nil then
      ports = (p.FromPort == p.ToPort) and tostring(p.FromPort) or (tostring(p.FromPort) .. '-' .. tostring(p.ToPort))
    end
    local targets = {}
    for _, r in ipairs(p.IpRanges or {}) do
      table.insert(targets, { target = r.CidrIp or '', desc = r.Description or '' })
    end
    for _, r in ipairs(p.Ipv6Ranges or {}) do
      table.insert(targets, { target = r.CidrIpv6 or '', desc = r.Description or '' })
    end
    for _, g in ipairs(p.UserIdGroupPairs or {}) do
      table.insert(targets, { target = g.GroupId or '', desc = g.Description or '' })
    end
    if #targets == 0 then
      table.insert(targets, { target = '—', desc = '' })
    end
    for _, t in ipairs(targets) do
      table.insert(lines, string.format('  %-8s  %-13s  %-22s  %s', proto, ports, t.target:sub(1, 22), t.desc))
    end
  end
  return lines
end

--- Build EC2 CloudWatch metric series definitions for a given InstanceId.
---@param instance_id string
---@return table[]
function M.build_instance_series(instance_id)
  local dim = { { Name = 'InstanceId', Value = instance_id } }
  return {
    { id = 'cpu', short = 'CPU %', label = 'CPU Utilization', namespace = 'AWS/EC2', metric = 'CPUUtilization', dimensions = dim, stat = 'Average', unit = '%', min = 0 },
    { id = 'net_in', short = 'Net In', label = 'Network In', namespace = 'AWS/EC2', metric = 'NetworkIn', dimensions = dim, stat = 'Sum', unit = 'B', min = 0 },
    { id = 'net_out', short = 'Net Out', label = 'Network Out', namespace = 'AWS/EC2', metric = 'NetworkOut', dimensions = dim, stat = 'Sum', unit = 'B', min = 0 },
    { id = 'ebs_read', short = 'EBS Rd', label = 'EBS Read Bytes', namespace = 'AWS/EC2', metric = 'EBSReadBytes', dimensions = dim, stat = 'Sum', unit = 'B', min = 0 },
    { id = 'ebs_write', short = 'EBS Wr', label = 'EBS Write Bytes', namespace = 'AWS/EC2', metric = 'EBSWriteBytes', dimensions = dim, stat = 'Sum', unit = 'B', min = 0 },
    { id = 'status', short = 'Status', label = 'Status Check Failed', namespace = 'AWS/EC2', metric = 'StatusCheckFailed', dimensions = dim, stat = 'Maximum', min = 0, warn_above = 1, err_above = 1 },
  }
end

--- Build SSM start-session command arguments.
---@param instance_id string
---@param opts? { document?: string, parameters?: table }
---@return string[]
function M.build_ssm_args(instance_id, opts)
  opts = opts or {}
  local args = { 'ssm', 'start-session', '--target', instance_id }
  if opts.document and opts.document ~= '' then
    vim.list_extend(args, { '--document-name', opts.document })
  end
  if opts.parameters then
    vim.list_extend(args, { '--parameters', vim.json.encode(opts.parameters) })
  end
  return args
end

-------------------------------------------------------------------------------
-- Multi-Column Table Definitions (Unified Right Panel)
-------------------------------------------------------------------------------

M.columns = {
  {
    id = 'name',
    label = 'Name',
    sort_key = function(node)
      return (node.name or node.label or ''):lower()
    end,
  },
  {
    id = 'state',
    label = 'State',
    width = 12,
    sort_key = function(node)
      return node.state_rank or '9'
    end,
    format = function(node)
      if node.kind == 'instance' then
        return node.state_label or '—', node.state_hl or 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
  {
    id = 'type',
    label = 'Type',
    width = 12,
    sort_key = function(node)
      return node.instance_type or node.vpc_id or ''
    end,
    format = function(node)
      if node.kind == 'instance' then
        return node.instance_type or '—', 'AwsExplorerMeta'
      elseif node.kind == 'security_group' then
        return node.vpc_id or '—', 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
  {
    id = 'ip',
    label = 'IP / Rules',
    width = 15,
    sort_key = function(node)
      return node.ip or node.rules_summary or ''
    end,
    format = function(node)
      if node.kind == 'instance' then
        local tcnt = active_tunnel_count(node.instance_id)
        if tcnt > 0 then
          return (node.ip or '—') .. ' ⇄' .. tostring(tcnt), 'DiagnosticInfo'
        end
        return node.ip or '—', 'AwsExplorerMeta'
      elseif node.kind == 'security_group' then
        return node.rules_summary or '—', 'AwsExplorerMeta'
      end
      return '—', 'Comment'
    end,
  },
}

function M.pin_top(node)
  if node.kind == 'instance' then
    return 1
  elseif node.kind == 'sg_folder' then
    return 2
  end
  return 3
end

-------------------------------------------------------------------------------
-- Root Node, Programmatic Ops & Tree Fetching
-------------------------------------------------------------------------------

function M.root_node()
  return {
    id = 'ec2::root',
    service = 'ec2',
    kind = 'service',
    name = 'EC2',
    label = 'EC2',
    icon = icons.glyphs.ec2,
    icon_hl = 'AwsExplorerService',
    hl = 'AwsExplorerService',
    expandable = true,
  }
end

M.ops = {}

function M.ops.describe_instances(cb)
  cli.run({ 'ec2', 'describe-instances' }, cb)
end

function M.ops.describe_security_groups(cb)
  cli.run({ 'ec2', 'describe-security-groups' }, cb)
end

function M.ops.start_instances(instance_id, cb)
  cli.run({ 'ec2', 'start-instances', '--instance-ids', instance_id }, cb)
end

function M.ops.stop_instances(instance_id, cb)
  cli.run({ 'ec2', 'stop-instances', '--instance-ids', instance_id }, cb)
end

function M.ops.reboot_instances(instance_id, cb)
  cli.run({ 'ec2', 'reboot-instances', '--instance-ids', instance_id }, cb)
end

function M.ops.terminate_instances(instance_id, cb)
  cli.run({ 'ec2', 'terminate-instances', '--instance-ids', instance_id }, cb)
end

function M.ops.get_console_output(instance_id, cb)
  cli.run({ 'ec2', 'get-console-output', '--instance-id', instance_id, '--latest' }, cb)
end

function M.ops.list_cwagent_metrics(instance_id, cb)
  cli.run({
    'cloudwatch',
    'list-metrics',
    '--namespace',
    'CWAgent',
    '--dimensions',
    ('Name=InstanceId,Value=%s'):format(instance_id),
  }, cb)
end

function M.ops.send_command(instance_id, command_str, cb)
  local params = vim.json.encode({ commands = { command_str } })
  cli.run({
    'ssm',
    'send-command',
    '--instance-ids',
    instance_id,
    '--document-name',
    'AWS-RunShellScript',
    '--parameters',
    params,
  }, cb)
end

function M.ops.get_command_invocation(command_id, instance_id, cb)
  cli.run({
    'ssm',
    'get-command-invocation',
    '--command-id',
    command_id,
    '--instance-id',
    instance_id,
  }, cb)
end

function M.fetch_children(node, cb)
  if node.kind == 'sg_folder' then
    M.ops.describe_security_groups(function(err, data)
      if err then
        cb(err)
        return
      end
      local out = {}
      for _, sg in ipairs((data and data.SecurityGroups) or {}) do
        table.insert(out, M.make_sg_node(sg))
      end
      table.sort(out, function(a, b)
        return a.name:lower() < b.name:lower()
      end)
      cb(nil, out)
    end)
    return
  end

  if node.kind ~= 'service' then
    cb(nil, {})
    return
  end

  M.ops.describe_instances(function(err, data)
    if err then
      cb(err)
      return
    end
    local items = {}
    for _, res in ipairs((data and data.Reservations) or {}) do
      for _, inst in ipairs(res.Instances or {}) do
        table.insert(items, M.make_instance_node(inst))
      end
    end
    table.insert(items, {
      id = 'ec2::sg_folder',
      service = 'ec2',
      kind = 'sg_folder',
      name = 'Security Groups',
      label = 'Security Groups',
      icon = icons.glyphs.security_group,
      icon_hl = 'AwsExplorerFolder',
      hl = 'AwsExplorerFolder',
      expandable = true,
    })
    cb(nil, items)
  end)
end

-------------------------------------------------------------------------------
-- Bottom Preview Pane
-------------------------------------------------------------------------------

local function paint_preview(ctx, title, lines, ft)
  if not (ctx and ctx.preview) then
    return
  end
  if not ft or ft == '' then
    card.paint(ctx, title, lines)
    return
  end
  pcall(function()
    ctx.preview:reset()
    ctx.preview:set_title(title)
    ctx.preview:set_lines(lines)
    ctx.preview:highlight({ ft = ft })
  end)
end

function M.preview_in_pane(node, ctx)
  stop_active_metrics()
  if not node then
    paint_preview(ctx, 'Preview', { '' })
    return
  end

  if node.kind == 'sg_folder' then
    paint_preview(ctx, 'Security Groups', {
      'Expand with `l` to inspect VPC Security Groups and inbound/outbound rules.',
    })
    return
  end

  if node.kind == 'security_group' then
    local lines = {
      'Group Name:  ' .. node.name,
      'Group ID:    ' .. node.group_id,
      'VPC:         ' .. tostring(node.vpc_id or '—'),
      'Description: ' .. tostring(node.description or '—'),
      '',
      'Inbound Rules:',
    }
    vim.list_extend(lines, M.format_sg_rules(node.ingress, 'inbound'))
    table.insert(lines, '')
    table.insert(lines, 'Outbound Rules:')
    vim.list_extend(lines, M.format_sg_rules(node.egress, 'outbound'))
    paint_preview(ctx, 'SG: ' .. node.name, lines)
    return
  end

  if node.kind ~= 'instance' then
    paint_preview(ctx, 'Preview', { '' })
    return
  end

  local sgs = {}
  for _, g in ipairs(node.security_groups or {}) do
    table.insert(sgs, ('%s (%s)'):format(g.GroupName or '', g.GroupId or ''))
  end
  local lines = {
    'Name:          ' .. node.name,
    'Instance ID:   ' .. node.instance_id,
    'State:         ' .. node.state_label,
    'Type:          ' .. node.instance_type,
    'AZ:            ' .. tostring(node.az ~= '' and node.az or '—'),
    'Private IP:    ' .. tostring(node.private_ip or '—'),
    'Public IP:     ' .. tostring(node.public_ip or '—'),
    'VPC / Subnet:  ' .. tostring(node.vpc_id or '—') .. ' / ' .. tostring(node.subnet_id or '—'),
    'Key Pair:      ' .. tostring(node.key_name or '—'),
    'Launch Time:   ' .. tostring(node.launch_time or '—'),
  }
  if node.iam_profile then
    table.insert(lines, 'IAM Profile:   ' .. node.iam_profile)
  end
  if #sgs > 0 then
    table.insert(lines, 'Sec Groups:    ' .. table.concat(sgs, ', '))
  end
  if #(node.tags or {}) > 0 then
    table.insert(lines, '')
    table.insert(lines, 'Tags:')
    for _, t in ipairs(node.tags) do
      table.insert(lines, ('  %s = %s'):format(tostring(t.Key), tostring(t.Value)))
    end
  end
  table.insert(lines, '')
  table.insert(lines, 'Keys: [l/M] Live Metrics  [s] SSM Shell  [c] Connect/Run  [f] Port Forward  [b] Power  [o] Console')
  paint_preview(ctx, node.name .. ' · ' .. node.state_label, lines)
end

-------------------------------------------------------------------------------
-- Primary Action (`l` / `<CR>`): Live Metrics Dashboard
-------------------------------------------------------------------------------

function M.metrics(node, _, picker)
  if not node or node.kind ~= 'instance' then
    notify('Select an EC2 instance to view live metrics.', vim.log.levels.WARN)
    return
  end
  stop_active_metrics()
  local ec2_cfg = config.get().ec2 or {}
  local series = M.build_instance_series(node.instance_id)

  local opts = {
    title = ('EC2 · %s (%s · %s)'):format(node.name, node.instance_id, node.instance_type),
    series = series,
    window_idx = 2, -- 1h default
    auto_refresh = true,
    refresh_secs = ec2_cfg.metrics_refresh_secs or 30,
    on_exit = function()
      active_metrics = nil
      if picker and picker.preview and picker.preview.show then
        pcall(function()
          picker.preview:show(picker, { force = true })
          if picker.update_titles then
            picker:update_titles()
          end
        end)
      end
    end,
    discover_series = function(add_cb)
      M.ops.list_cwagent_metrics(node.instance_id, function(err, data)
        if err or not data or type(data.Metrics) ~= 'table' then
          return
        end
        local extra = {}
        local seen = {}
        for _, m in ipairs(data.Metrics) do
          if m.MetricName == 'mem_used_percent' and not seen.mem then
            seen.mem = true
            table.insert(extra, {
              id = 'cw_mem',
              short = 'Mem %',
              label = 'Memory Used (CWAgent)',
              namespace = 'CWAgent',
              metric = 'mem_used_percent',
              dimensions = m.Dimensions or { { Name = 'InstanceId', Value = node.instance_id } },
              stat = 'Average',
              unit = '%',
              min = 0,
            })
          elseif m.MetricName == 'disk_used_percent' and not seen.disk then
            seen.disk = true
            table.insert(extra, {
              id = 'cw_disk',
              short = 'Disk %',
              label = 'Disk Used (CWAgent)',
              namespace = 'CWAgent',
              metric = 'disk_used_percent',
              dimensions = m.Dimensions or { { Name = 'InstanceId', Value = node.instance_id } },
              stat = 'Average',
              unit = '%',
              min = 0,
            })
          end
        end
        if #extra > 0 then
          add_cb(extra)
        end
      end)
    end,
  }

  local ctrl = metrics_ui.mount_in_preview(picker, opts)
  if ctrl then
    active_metrics = { node_id = node.id, ctrl = ctrl }
  end
end

function M.open(node, drawer, picker)
  if node and node.kind == 'instance' then
    M.metrics(node, drawer, picker)
  end
end

function M.on_collapse(node, _, picker)
  if active_metrics and node and active_metrics.node_id == node.id then
    stop_active_metrics()
    if picker and picker.preview and picker.preview.show then
      pcall(function()
        picker.preview:show(picker, { force = true })
        if picker.update_titles then
          picker:update_titles()
        end
      end)
    end
    return true
  end
  return false
end

-------------------------------------------------------------------------------
-- Shell Sessions, Live Top, SSH, Run Command & Port Forwarding
-------------------------------------------------------------------------------

local function has_ssm_plugin()
  return vim.fn.executable('session-manager-plugin') == 1
end

function M.ssm_session(node)
  if not node or node.kind ~= 'instance' then
    notify('Select an EC2 instance to start an SSM session.', vim.log.levels.WARN)
    return
  end
  if not has_ssm_plugin() then
    notify(
      'session-manager-plugin not found in PATH. Install AWS Session Manager Plugin or use SSH via Connect menu.',
      vim.log.levels.WARN
    )
    M.connect_menu(node)
    return
  end
  cli.terminal(M.build_ssm_args(node.instance_id), {
    title = 'SSM: ' .. node.name,
    session_key = 'ec2::ssm::' .. node.instance_id,
  })
end

local function live_top_ssm(node)
  if not has_ssm_plugin() then
    notify('session-manager-plugin is required for live top over SSM.', vim.log.levels.WARN)
    return
  end
  cli.terminal(
    M.build_ssm_args(node.instance_id, {
      document = 'AWS-StartInteractiveCommand',
      parameters = { command = { 'command -v btop >/dev/null && btop || (command -v htop >/dev/null && htop || top)' } },
    }),
    {
      title = 'Top: ' .. node.name,
      session_key = 'ec2::top::' .. node.instance_id,
    }
  )
end

local function ssh_connect(node)
  local host = node.public_ip or node.private_ip
  if not host then
    notify('Instance has no Public or Private IP address.', vim.log.levels.WARN)
    return
  end
  local default_user = ssh_users[node.instance_id] or (config.get().ec2 and config.get().ec2.ssh_user) or 'ec2-user'
  vim.ui.input({ prompt = ('SSH user for %s (%s): '):format(node.name, host), default = default_user }, function(user)
    if not user or vim.trim(user) == '' then
      return
    end
    user = vim.trim(user)
    ssh_users[node.instance_id] = user
    cli.terminal(nil, {
      raw_cmd = { 'ssh', ('%s@%s'):format(user, host) },
      title = 'SSH: ' .. node.name,
      session_key = 'ec2::ssh::' .. node.instance_id,
    })
  end)
end

local function eic_connect(node)
  cli.terminal({ 'ec2-instance-connect', 'ssh', '--instance-id', node.instance_id }, {
    title = 'EIC: ' .. node.name,
    session_key = 'ec2::eic::' .. node.instance_id,
  })
end

local function run_ssm_command(node, picker)
  if not ensure_writable() then
    return
  end
  vim.ui.input({ prompt = ('SSM Shell Command on %s: '):format(node.name) }, function(cmd_str)
    if not cmd_str or vim.trim(cmd_str) == '' then
      return
    end
    notify('Sending SSM command...')
    M.ops.send_command(node.instance_id, cmd_str, function(err, data)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      local cid = data and data.Command and data.Command.CommandId
      if not cid then
        notify('Command sent, but no CommandId returned.', vim.log.levels.WARN)
        return
      end
      local attempts = 0
      local function poll()
        attempts = attempts + 1
        M.ops.get_command_invocation(cid, node.instance_id, function(gerr, inv)
          if gerr then
            if attempts < 10 then
              vim.defer_fn(poll, 1000)
            else
              notify(gerr.message, vim.log.levels.ERROR)
            end
            return
          end
          local st = inv and inv.Status or ''
          if (st == 'Pending' or st == 'InProgress' or st == 'Delayed') and attempts < 20 then
            vim.defer_fn(poll, 1000)
            return
          end
          local out = {
            'Instance: ' .. node.name .. ' (' .. node.instance_id .. ')',
            'Command:  ' .. cmd_str,
            'Status:   ' .. st,
            string.rep('─', 72),
          }
          if inv and inv.StandardOutputContent and inv.StandardOutputContent ~= '' then
            vim.list_extend(out, vim.split(inv.StandardOutputContent, '\n', { plain = true }))
          end
          if inv and inv.StandardErrorContent and inv.StandardErrorContent ~= '' then
            table.insert(out, '')
            table.insert(out, '--- STDERR ---')
            vim.list_extend(out, vim.split(inv.StandardErrorContent, '\n', { plain = true }))
          end
          show_output_in_preview(picker, ('SSM Cmd: %s (%s)'):format(node.name, st), out, 'log')
        end)
      end
      vim.defer_fn(poll, 1000)
    end)
  end)
end

function M.connect_menu(node, _, picker)
  if not node or node.kind ~= 'instance' then
    notify('Select an EC2 instance first.', vim.log.levels.WARN)
    return
  end
  local choices = {
    'SSM Shell Session (bottom terminal)',
    'Live top / htop / btop over SSM (1s real-time)',
    'SSH (user@ip in bottom terminal)',
    'EC2 Instance Connect (aws ec2-instance-connect ssh)',
    'SSM Run Command (AWS-RunShellScript)',
  }
  vim.ui.select(choices, { prompt = 'Connect / Run on ' .. node.name }, function(choice)
    if not choice then
      return
    end
    if choice:find('SSM Shell', 1, true) then
      M.ssm_session(node)
    elseif choice:find('Live top', 1, true) then
      live_top_ssm(node)
    elseif choice:find('SSH (', 1, true) then
      ssh_connect(node)
    elseif choice:find('Instance Connect', 1, true) then
      eic_connect(node)
    elseif choice:find('Run Command', 1, true) then
      run_ssm_command(node, picker)
    end
  end)
end

function M.port_forward(node)
  local actions = {}
  if node and node.kind == 'instance' then
    table.insert(actions, 'Forward local port → instance port')
    table.insert(actions, 'Forward local port → remote host via bastion')
  end
  table.insert(actions, ('Manage active tunnels (%d)'):format(#active_tunnels))

  vim.ui.select(actions, { prompt = 'SSM Port Forward' }, function(choice)
    if not choice then
      return
    end
    if choice:find('Manage active', 1, true) then
      if #active_tunnels == 0 then
        notify('No active SSM port-forward tunnels.')
        return
      end
      vim.ui.select(active_tunnels, {
        prompt = 'Select tunnel to stop',
        format_item = function(t)
          return t.label
        end,
      }, function(sel)
        if not sel then
          return
        end
        pcall(function()
          if sel.job and sel.job.kill then
            sel.job:kill(15)
          end
        end)
        for i, t in ipairs(active_tunnels) do
          if t.id == sel.id then
            table.remove(active_tunnels, i)
            break
          end
        end
        notify('Stopped tunnel: ' .. sel.label)
      end)
      return
    end

    if not has_ssm_plugin() then
      notify('session-manager-plugin is required for SSM port forwarding.', vim.log.levels.WARN)
      return
    end

    if choice:find('remote host', 1, true) then
      vim.ui.input({ prompt = 'Remote host (e.g. mydb.rds.amazonaws.com): ' }, function(rhost)
        if not rhost or vim.trim(rhost) == '' then
          return
        end
        vim.ui.input({ prompt = 'Remote port (e.g. 5432): ', default = '5432' }, function(rport)
          if not rport or vim.trim(rport) == '' then
            return
          end
          vim.ui.input({ prompt = 'Local port: ', default = rport }, function(lport)
            if not lport or vim.trim(lport) == '' then
              return
            end
            local args = M.build_ssm_args(node.instance_id, {
              document = 'AWS-StartPortForwardingSessionToRemoteHost',
              parameters = { host = { vim.trim(rhost) }, portNumber = { vim.trim(rport) }, localPortNumber = { vim.trim(lport) } },
            })
            local cmd, env = cli.build_cmd(args, { raw = true })
            local label = ('localhost:%s → %s:%s via %s'):format(lport, rhost, rport, node.name)
            local tid = tostring(os.time()) .. '_' .. lport
            local job = vim.system(cmd, { env = env }, function()
              vim.schedule(function()
                for i, t in ipairs(active_tunnels) do
                  if t.id == tid then
                    table.remove(active_tunnels, i)
                    break
                  end
                end
              end)
            end)
            table.insert(active_tunnels, { id = tid, label = label, instance_id = node.instance_id, job = job })
            notify('Tunnel started: ' .. label)
          end)
        end)
      end)
    else
      vim.ui.input({ prompt = 'Instance port (e.g. 8080): ', default = '8080' }, function(rport)
        if not rport or vim.trim(rport) == '' then
          return
        end
        vim.ui.input({ prompt = 'Local port: ', default = rport }, function(lport)
          if not lport or vim.trim(lport) == '' then
            return
          end
          local args = M.build_ssm_args(node.instance_id, {
            document = 'AWS-StartPortForwardingSession',
            parameters = { portNumber = { vim.trim(rport) }, localPortNumber = { vim.trim(lport) } },
          })
          local cmd, env = cli.build_cmd(args, { raw = true })
          local label = ('localhost:%s → %s:%s'):format(lport, node.name, rport)
          local tid = tostring(os.time()) .. '_' .. lport
          local job = vim.system(cmd, { env = env }, function()
            vim.schedule(function()
              for i, t in ipairs(active_tunnels) do
                if t.id == tid then
                  table.remove(active_tunnels, i)
                  break
                end
              end
            end)
          end)
          table.insert(active_tunnels, { id = tid, label = label, instance_id = node.instance_id, job = job })
          notify('Tunnel started: ' .. label)
        end)
      end)
    end
  end)
end

-------------------------------------------------------------------------------
-- Power Actions, Console Output, Terminate, Inspect & Yank
-------------------------------------------------------------------------------

function M.power(node, drawer)
  if not node or node.kind ~= 'instance' or not ensure_writable() then
    return
  end
  vim.ui.select({ 'Start instance', 'Stop instance', 'Reboot instance' }, { prompt = 'Power: ' .. node.name }, function(choice)
    if not choice then
      return
    end
    local op, verb
    if choice:find('Start', 1, true) then
      op, verb = M.ops.start_instances, 'Started'
    elseif choice:find('Stop', 1, true) then
      op, verb = M.ops.stop_instances, 'Stopped'
    else
      op, verb = M.ops.reboot_instances, 'Rebooted'
    end
    vim.ui.select({ 'Cancel', choice .. ': ' .. node.instance_id }, { prompt = 'Confirm ' .. choice .. '?' }, function(conf)
      if not conf or conf == 'Cancel' then
        return
      end
      op(node.instance_id, function(err)
        if err then
          notify(err.message, vim.log.levels.ERROR)
          return
        end
        notify(('%s %s (%s)'):format(verb, node.name, node.instance_id))
        if drawer then
          drawer.refresh_node_id('ec2::root')
        end
      end)
    end)
  end)
end

function M.console_output(node, _, picker)
  if not node or node.kind ~= 'instance' then
    notify('Select an EC2 instance to view console output.', vim.log.levels.WARN)
    return
  end
  notify('Fetching console output...')
  M.ops.get_console_output(node.instance_id, function(err, data)
    if err then
      notify(err.message, vim.log.levels.ERROR)
      return
    end
    local output = (data and data.Output) or '(no console output available)'
    local lines = vim.split(output:gsub('\r\n', '\n'), '\n', { plain = true })
    show_output_in_preview(picker, 'Console: ' .. node.name .. ' (h:back)', lines, 'log')
  end)
end

function M.delete(node, drawer)
  if not node or node.kind ~= 'instance' or not ensure_writable() then
    return
  end
  vim.ui.input({ prompt = ('Type `%s` to TERMINATE permanently: '):format(node.instance_id) }, function(typed)
    if typed ~= node.instance_id then
      notify('Termination cancelled.')
      return
    end
    M.ops.terminate_instances(node.instance_id, function(err)
      if err then
        notify(err.message, vim.log.levels.ERROR)
        return
      end
      notify('Terminating instance: ' .. node.instance_id)
      if drawer then
        drawer.refresh_node_id('ec2::root')
      end
    end)
  end)
end

function M.inspect(node)
  if not node or not node.raw then
    return
  end
  popup.show(('EC2 Inspect (Raw JSON): %s'):format(node.name or node.id), json_ui.pretty(node.raw), { ft = 'json' })
end

function M.yank_uri(node)
  if not node then
    return
  end
  if node.kind == 'instance' then
    yank(node.instance_id, 'Instance ID')
  elseif node.kind == 'security_group' then
    yank(node.group_id, 'Security Group ID')
  end
end

function M.yank_arn(node)
  if node and node.arn then
    yank(node.arn, 'ARN')
  end
end

return M
