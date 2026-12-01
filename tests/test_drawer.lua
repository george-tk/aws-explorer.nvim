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

T['drawer opens on right, auto-expands S3, and renders buckets'] = function()
  with_stubbed_s3(function()
    local w = drawer.open()
    assert(drawer.is_open(), 'drawer should be open')
    assert(vim.api.nvim_win_is_valid(w), 'drawer window should be valid')
    local lines = vim.api.nvim_buf_get_lines(drawer.buf(), 0, -1, false)
    assert(lines[1]:find('AWS Explorer', 1, true), 'header missing')
    assert(lines[2]:find('floci', 1, true), 'profile missing in subheader')
    assert(lines[4]:find('S3', 1, true), 'S3 root missing')
    assert(lines[5]:find('demo', 1, true), 'bucket row missing')
  end)
end

T['drawer toggle expands bucket and collapse_or_parent jumps to parent'] = function()
  with_stubbed_s3(function()
    local w = drawer.open()
    vim.api.nvim_win_set_cursor(w, { 5, 0 }) -- bucket 'demo'
    drawer.actions.toggle()
    local lines = vim.api.nvim_buf_get_lines(drawer.buf(), 0, -1, false)
    assert(lines[6] and lines[6]:find('hello.json', 1, true), 'object row missing after expand')

    vim.api.nvim_win_set_cursor(w, { 6, 0 }) -- object 'hello.json'
    drawer.actions.collapse_or_parent()
    eq(vim.api.nvim_win_get_cursor(w)[1], 5, 'h on leaf should jump to parent bucket line')

    drawer.actions.collapse_or_parent()
    local collapsed = vim.api.nvim_buf_get_lines(drawer.buf(), 0, -1, false)
    eq(#collapsed, 5, 'h on expanded bucket should collapse children')
  end)
end

return T
