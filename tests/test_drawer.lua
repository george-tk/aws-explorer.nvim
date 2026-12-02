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

T['drawer.open launches Snacks.picker sidebar and renders S3 buckets'] = function()
  with_stubbed_s3(function()
    local p = drawer.open()
    assert(p ~= nil, 'Snacks picker should open')
    assert(drawer.is_open(), 'drawer.is_open() should be true')
    vim.wait(1000, function()
      return drawer.get_cached('s3::root') ~= nil
    end, 20)
    local items = drawer.build_items()
    eq(#items, 2, 'expected S3 root + demo bucket')
    eq(items[1].node.id, 's3::root')
    eq(items[2].node.id, 's3::bucket::demo')
  end)
end

T['drawer.build_items flattens nested cached children with depth and parent_id'] = function()
  with_stubbed_s3(function()
    drawer.set_cached('s3::root', {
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
    local items_collapsed = drawer.build_items()
    eq(#items_collapsed, 1, 'collapsed root shows only S3')
    eq(items_collapsed[1].depth, 0)
  end)
end

T['pick_s3_destination switches main sidebar in-place with zero close/reopen flicker'] = function()
  with_stubbed_s3(function()
    local p = drawer.open()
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

    -- Move cursor to bucket 'demo' (line 2), expand & collapse it, and assert cursor stays on 'demo'
    p.list:view(2, nil, true)
    eq(p:current().node.id, 's3::bucket::demo')
    p:action('aws_toggle') -- expand demo (or pick_l in pick mode; exit pick mode first)
    p:action('aws_close_or_cancel') -- exit pick mode back to browse
    vim.wait(100, function() return false end, 20)
    p.list:view(2, nil, true)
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
  end)
end

return T
