local aws = require('aws-explorer')
local drawer = require('aws-explorer.ui.drawer')
local services = require('aws-explorer.services')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

local function with_stubbed_s3(fn)
  aws.setup({
    profile = 'floci',
    profiles = { floci = { endpoint_url = 'http://localhost:4566', region = 'us-east-1' } },
  })
  drawer.reset()
  services.load_defaults()
  local s3 = services.get('s3')
  local orig_fetch = s3.fetch_children
  s3.fetch_children = function(node, cb)
    if node.kind == 'service' then
      cb(nil, {
        {
          id = 's3::bucket::demo',
          service = 's3',
          kind = 'bucket',
          bucket = 'demo',
          prefix = '',
          name = 'demo',
          label = 'demo',
          expandable = true,
        },
      })
    elseif node.kind == 'bucket' then
      cb(nil, {
        {
          id = 's3::object::demo/hello.json',
          service = 's3',
          kind = 'object',
          bucket = 'demo',
          key = 'hello.json',
          name = 'hello.json',
          label = 'hello.json',
          size = 42,
          meta = '42 B',
          expandable = false,
        },
      })
    end
  end

  local ok, err = pcall(fn)
  s3.fetch_children = orig_fetch
  drawer.reset()
  if not ok then
    error(err, 2)
  end
end

T['drawer.open lands on Services Home and enters S3 service view cleanly'] = function()
  with_stubbed_s3(function()
    local p = drawer.open()
    assert(p ~= nil, 'Snacks picker should open')
    assert(drawer.is_open(), 'drawer.is_open() should be true')
    eq(drawer.active_service(), nil, 'default open lands on Services Home')
    vim.wait(100, function()
      return p.layout and not p.layout:is_hidden('preview')
    end, 10)
    p:show_preview()
    local pbuf = p.preview and p.preview.win and p.preview.win.buf
    if pbuf and vim.api.nvim_buf_is_valid(pbuf) then
      local plines = table.concat(vim.api.nvim_buf_get_lines(pbuf, 0, -1, false), '\n')
      assert(plines:find('Bucket', 1, true) ~= nil or plines:find('Loading', 1, true) ~= nil, 'Services Home preview should render highlighted service table')
    end

    local home_items = drawer.build_items()
    assert(#home_items >= 2, 'Services Home should list S3 and SQS')
    eq(home_items[1].node.kind, 'service_entry')
    eq(home_items[1].node.service, 's3')

    drawer.enter_service('s3', p)
    eq(drawer.active_service(), 's3')
    vim.wait(1000, function()
      return drawer.get_cached('s3::root') ~= nil
    end, 20)
    local s3_items = drawer.build_items()
    eq(#s3_items, 1, 'S3 view renders buckets directly at depth 0')
    eq(s3_items[1].node.id, 's3::bucket::demo')
    eq(s3_items[1].depth, 0)

    drawer.leave_service(p)
    eq(drawer.active_service(), nil, 'leave_service returns to Services Home')

    -- Pressing h (aws_collapse) on a collapsed top-level node returns to Services Home
    drawer.enter_service('s3', p)
    vim.wait(300, function()
      return drawer.get_cached('s3::root') ~= nil
    end, 20)
    p.list:view(1, nil, true)
    p:action('aws_collapse')
    eq(drawer.active_service(), nil, 'h on collapsed depth-0 node returns to Services Home')

    -- Pressing h on Services Home opens Accounts / Profiles menu
    p:action('aws_collapse')
    local prof_help = table.concat(drawer.help_lines(), '\n')
    assert(prof_help:find('Expand portal', 1, true) ~= nil, 'h on Services Home should enter Accounts/Profiles menu')
  end)
end

T['drawer.action_items and help_lines adapt to active service and read_only'] = function()
  with_stubbed_s3(function()
    local home_help = table.concat(drawer.help_lines(), '\n')
    assert(home_help:find('Enter selected AWS service', 1, true) ~= nil, 'Services Home help expected')

    drawer.enter_service('sqs')
    local sqs_help = table.concat(drawer.help_lines(), '\n')
    assert(sqs_help:find('Send message', 1, true) ~= nil, 'SQS help should list svc.keymaps')

    local items = drawer.action_items('sqs')
    local found_send = false
    for _, it in ipairs(items) do
      if it.key == 's' then
        found_send = true
        assert(it.mutating == true, 'send_message should be marked mutating')
      end
    end
    assert(found_send, 'action_items should include SQS send_message')
  end)
end

T['pick_s3_destination switches main sidebar in-place with zero close/reopen flicker'] = function()
  with_stubbed_s3(function()
    local p = drawer.open('s3')
    vim.wait(500, function()
      return drawer.get_cached('s3::root') ~= nil
    end, 20)

    local orig_win = drawer.list_win(p)
    drawer.pick_s3_destination({
      title = 'MOVE [hello.json]',
      expand_ids = { 's3::root' },
      on_select = function(_, _, done)
        done()
      end,
    })

    assert(drawer.is_open(), 'main picker should stay open')
    assert(drawer.is_picking(), 'drawer should be in pick mode')
    eq(drawer.list_win(p), orig_win, 'list window must not close or recreate')
    eq(p.title, 'MOVE [hello.json]')
    assert(p.layout:is_hidden('input'), 'search input should stay hidden by default')
    assert(vim.wo[orig_win].winbar:find('MOVE %[hello%.json%]') ~= nil, 'winbar should display MOVE banner')
    assert(vim.api.nvim_win_is_valid(drawer.editing_window()), 'editing_window() must work when input is hidden')

    -- Move cursor to bucket 'demo' (line 1 in S3 view), exit pick mode, expand & collapse
    p.list:view(1, nil, true)
    eq(p:current().node.id, 's3::bucket::demo')
    p:action('aws_close_or_cancel') -- exit pick mode back to browse
    vim.wait(100, function() return false end, 20)
    p.list:view(1, nil, true)
    p:action('aws_toggle') -- expand demo
    vim.wait(200, function() return drawer.get_cached('s3::bucket::demo') ~= nil end, 20)
    vim.wait(100, function() return false end, 20)
    eq(p:current().node.id, 's3::bucket::demo', 'cursor must stay on bucket after expanding')

    p:action('aws_toggle') -- collapse demo
    vim.wait(150, function() return false end, 20)
    eq(p:current().node.id, 's3::bucket::demo', 'cursor must stay on bucket after collapsing')

    p:action('aws_search')
    assert(not p.layout:is_hidden('input'), 'aws_search should reveal bottom search input')
    p:action('aws_close_search')
    assert(p.layout:is_hidden('input'), 'aws_close_search should hide search input again')

    vim.wait(100)
    assert(not p.layout:is_hidden('preview'), 'S3 should open with bottom preview ON by default')
    assert(vim.api.nvim_win_is_valid(drawer.editing_window()), 'editing_window() must skip preview pane')
    p:action('aws_toggle_preview')
    vim.wait(100)
    assert(p.layout:is_hidden('preview'), 'p should hide bottom preview pane')
    p:action('aws_toggle_preview')
    vim.wait(100)
    assert(not p.layout:is_hidden('preview'), 'p again should restore bottom preview pane')
  end)
end

return T
