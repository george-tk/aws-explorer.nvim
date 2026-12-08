local aws = require('aws-explorer')
local state = require('aws-explorer.state')
local sqs = require('aws-explorer.services.sqs')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

T['queue_name_from_url and format_queue_meta parse standard, fifo, and DLQ'] = function()
  eq(sqs.queue_name_from_url('https://sqs.eu-west-2.amazonaws.com/123456789012/orders.fifo'), 'orders.fifo')
  eq(sqs.queue_name_from_url('http://localhost:4566/000000000000/events/'), 'events')

  eq(sqs.format_queue_meta({ ApproximateNumberOfMessages = '4', ApproximateNumberOfMessagesNotVisible = '0' }, 0), '4')
  eq(
    sqs.format_queue_meta({
      ApproximateNumberOfMessages = '12',
      ApproximateNumberOfMessagesNotVisible = '3',
      RedrivePolicy = '{"deadLetterTargetArn":"arn:aws:sqs:eu-west-2:123:orders-dlq","maxReceiveCount":3}',
    }, 2),
    '12·3⟳ DLQ:2'
  )

  local arn, name = sqs.parse_dlq({
    RedrivePolicy = '{"deadLetterTargetArn":"arn:aws:sqs:eu-west-2:123:orders-dlq","maxReceiveCount":3}',
  })
  eq(arn, 'arn:aws:sqs:eu-west-2:123:orders-dlq')
  eq(name, 'orders-dlq')

  local deduped = sqs.dedupe_messages({
    { MessageId = 'm-1', ReceiptHandle = 'rh-1', Body = '{}' },
    { MessageId = 'm-1', ReceiptHandle = 'rh-2', Body = '{}' },
    { MessageId = 'm-2', ReceiptHandle = 'rh-3', Body = '{}' },
  })
  eq(#deduped, 2, 'dedupe_messages must collapse duplicate MessageIds')
  eq(deduped[1].ReceiptHandle, 'rh-2', 'dedupe_messages should keep latest ReceiptHandle')
end

T['parse_send_payload encodes nested JSON body and enforces FIFO group id'] = function()
  local parsed, err = sqs.parse_send_payload(
    '{"body":{"orderId":42,"ok":true},"delay_seconds":5,"message_attributes":{"env":{"DataType":"String","StringValue":"dev"}}}',
    false
  )
  assert(err == nil, 'unexpected error: ' .. tostring(err))
  local decoded_body = vim.json.decode(parsed.body_str)
  eq(decoded_body.orderId, 42)
  eq(parsed.delay_seconds, 5)

  local args = sqs.build_send_args('https://sqs.local/orders', parsed)
  assert(vim.tbl_contains(args, '--delay-seconds'), 'expected --delay-seconds')
  assert(vim.tbl_contains(args, '--message-attributes'), 'expected --message-attributes')

  local _, fifo_err = sqs.parse_send_payload('{"body":{"x":1}}', true)
  assert(fifo_err ~= nil and fifo_err:find('message_group_id', 1, true) ~= nil, 'FIFO should require message_group_id')

  local fifo_parsed, ferr = sqs.parse_send_payload(
    '{"body":"plain text","message_group_id":"grp-1","message_deduplication_id":"dedup-1"}',
    true
  )
  assert(ferr == nil)
  eq(fifo_parsed.body_str, 'plain text')
  local fifo_args = sqs.build_send_args('https://sqs.local/orders.fifo', fifo_parsed)
  assert(vim.tbl_contains(fifo_args, '--message-group-id'))
  assert(vim.tbl_contains(fifo_args, '--message-deduplication-id'))
end

T['sent history and templates are strictly scoped, separate, and migrate legacy pinned entries'] = function()
  local tmp = vim.fn.tempname() .. '_sqs_history.json'
  sqs.history._path_override = tmp

  local ok, err = pcall(function()
    local ctx_dev = { target_key = 'dev', region = 'eu-west-2' }
    local ctx_prod = { target_key = 'prod', region = 'eu-west-2' }
    local ctx_us = { target_key = 'dev', region = 'us-east-1' }

    assert(sqs.history.record('orders', { body = { id = 1 } }, ctx_dev))
    assert(sqs.history.record('orders', { body = { id = 2 } }, ctx_dev))
    assert(sqs.history.record('orders', { body = { id = 1 } }, ctx_dev))

    local dev_list = sqs.history.list('orders', ctx_dev)
    eq(#dev_list, 2, 'deduplicated to 2 entries')
    eq(dev_list[1].payload.body.id, 1, 'most recently sent bumped to top')

    -- Strict isolation across profile and region
    eq(#sqs.history.list('orders', ctx_prod), 0, 'prod profile must not see dev history')
    eq(#sqs.history.list('orders', ctx_us), 0, 'us-east-1 must not see eu-west-2 history')

    -- Templates live separately from history (copying to templates leaves history intact)
    assert(sqs.templates.save('orders', 'sample-order', dev_list[1].payload, ctx_dev))
    eq(#sqs.templates.list('orders', ctx_dev), 1)
    eq(#sqs.history.list('orders', ctx_dev), 2, 'saving template must not alter history')
    eq(#sqs.templates.list('orders', ctx_prod), 0, 'templates must be strictly scoped')

    local tmpl = sqs.templates.list('orders', ctx_dev)[1]
    sqs.templates.rename('orders', tmpl.id, 'order-v2', ctx_dev)
    eq(sqs.templates.list('orders', ctx_dev)[1].name, 'order-v2')

    sqs.templates.remove('orders', tmpl.id, ctx_dev)
    eq(#sqs.templates.list('orders', ctx_dev), 0)

    sqs.history.remove('orders', dev_list[2].id, ctx_dev)
    eq(#sqs.history.list('orders', ctx_dev), 1)
    sqs.history.clear('orders', ctx_dev)
    eq(#sqs.history.list('orders', ctx_dev), 0)

    -- Legacy array format with pinned entry migrates cleanly
    local key = sqs.history.scope_key('legacy-q', ctx_dev)
    vim.fn.writefile({
      vim.json.encode({
        [key] = {
          { id = '1', ts = '2026-12-04 10:00:00', pinned = true, label = 'old-pin', payload = { body = { a = 1 } } },
          { id = '2', ts = '2026-12-04 10:01:00', pinned = false, payload = { body = { b = 2 } } },
        },
      }),
    }, tmp)
    eq(#sqs.templates.list('legacy-q', ctx_dev), 1)
    eq(sqs.templates.list('legacy-q', ctx_dev)[1].name, 'old-pin')
    eq(#sqs.history.list('legacy-q', ctx_dev), 1)
  end)

  sqs.history._path_override = nil
  pcall(vim.fn.delete, tmp)
  if not ok then
    error(err, 2)
  end
end

T['queue expands into Messages, Sent History, and Templates and picker items omit body JSON'] = function()
  local qnode = {
    id = 'sqs::queue::orders',
    service = 'sqs',
    kind = 'queue',
    name = 'orders',
    queue_url = 'https://sqs.local/orders',
    is_fifo = false,
    attrs = { ApproximateNumberOfMessages = '7', ApproximateNumberOfMessagesNotVisible = '2' },
    expandable = true,
  }
  local children
  sqs.fetch_children(qnode, function(err, res)
    assert(err == nil)
    children = res
  end)
  eq(#children, 3)
  eq(children[1].kind, 'queue_messages')
  eq(children[1].meta, '7·2⟳')
  eq(children[2].kind, 'queue_history')
  eq(children[3].kind, 'queue_templates')

  local msg_line, msg_chunks = sqs.format_message_item({
    MessageId = 'abcdef12-3456-7890-abcd-ef1234567890',
    Body = '{"event":"order.created","secretField":"SHOULD_NOT_APPEAR"}',
    Attributes = { ApproximateReceiveCount = '1', SentTimestamp = '1700000000000' },
  })
  assert(msg_line:find('%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d') ~= nil, 'expected full timestamp')
  assert(msg_line:find('abcdef12-3456-7890-abcd-ef1234567890', 1, true) ~= nil, 'expected full MessageId')
  assert(msg_line:find('SHOULD_NOT_APPEAR', 1, true) == nil, 'message body must not appear in list item')
  eq(#msg_chunks, 2, 'Messages row has exactly 2 columns')

  local hist_line, hist_chunks = sqs.format_history_item({
    ts = '2026-12-04 12:00:00',
    message_id = 'msg-9999',
    payload = { body = { secret = 'HIDDEN' } },
  })
  eq(hist_line, '2026-12-04 12:00:00 msg-9999')
  eq(#hist_chunks, 2, 'Sent History row has exactly 2 columns')

  local tmpl_line, tmpl_chunks = sqs.format_template_item({
    ts = '2026-12-04 12:05:00',
    name = 'order-created',
    payload = { body = { secret = 'HIDDEN' } },
  })
  eq(tmpl_line, '2026-12-04 12:05:00 order-created')
  assert(tmpl_line:find('HIDDEN', 1, true) == nil, 'template body must not appear in list item')
  eq(tmpl_chunks[1][1], '2026-12-04 12:05:00  ', 'Templates column 1 is timestamp')
end

T['read_only profile blocks SQS mutations'] = function()
  aws.setup({
    profile = 'ro_test',
    profiles = { ro_test = { region = 'eu-west-2', read_only = true } },
  })
  assert(state.context().read_only == true)

  local called = false
  local orig_send = sqs.ops.send_message
  local orig_purge = sqs.ops.purge_queue
  sqs.ops.send_message = function()
    called = true
  end
  sqs.ops.purge_queue = function()
    called = true
  end

  local qnode = { kind = 'queue', name = 'orders', queue_url = 'https://sqs.local/orders', is_fifo = false }
  sqs.send_message(qnode)
  sqs.purge(qnode, { list_win = function() return 0 end })

  sqs.ops.send_message = orig_send
  sqs.ops.purge_queue = orig_purge
  eq(called, false, 'read_only must block send and purge')
end

local function floci_reachable()
  local res = vim.system({ 'curl', '-sf', '--max-time', '1', 'http://localhost:4566/' }):wait()
  return res.code == 0 or res.code == 22
end

local function wait_cb(fn, timeout_ms)
  local done, res_err, res_data = false, nil, nil
  fn(function(err, data)
    res_err = err
    res_data = data
    done = true
  end)
  local ok = vim.wait(timeout_ms or 5000, function()
    return done
  end, 20)
  assert(ok, 'timed out waiting for async callback')
  return res_err, res_data
end

T['full SQS lifecycle against local Floci'] = function()
  if not floci_reachable() then
    print('  (skipped: Floci not reachable at localhost:4566)')
    return
  end

  aws.setup({
    profile = 'floci_sqs_test',
    profiles = {
      floci_sqs_test = {
        endpoint_url = 'http://localhost:4566',
        region = 'us-east-1',
        env = { AWS_ACCESS_KEY_ID = 'test', AWS_SECRET_ACCESS_KEY = 'test' },
      },
    },
  })

  local qname = 'aws-explorer-test-' .. tostring(os.time())
  local err, created = wait_cb(function(cb)
    sqs.ops.create_queue(qname, cb)
  end)
  assert(err == nil, 'create_queue failed: ' .. tostring(err and err.message))
  local qurl = created and created.QueueUrl
  assert(type(qurl) == 'string' and qurl:find(qname, 1, true) ~= nil, 'expected QueueUrl')

  local ok, run_err = pcall(function()
    local lerr, listed = wait_cb(function(cb)
      sqs.ops.list_queues(nil, cb)
    end)
    assert(lerr == nil, 'list_queues failed: ' .. tostring(lerr and lerr.message))
    assert(vim.tbl_contains(listed.QueueUrls or {}, qurl), 'created queue should appear in list_queues')

    local parsed, perr = sqs.parse_send_payload(
      '{"body":{"orderId":"ord-99","amount":19.99},"delay_seconds":0}',
      false
    )
    assert(perr == nil)
    local serr, sent = wait_cb(function(cb)
      sqs.ops.send_message(qurl, parsed, cb)
    end)
    assert(serr == nil, 'send_message failed: ' .. tostring(serr and serr.message))
    assert(sent and sent.MessageId, 'expected MessageId')

    local aerr, attrs = wait_cb(function(cb)
      sqs.ops.get_attributes(qurl, { 'All' }, cb)
    end)
    assert(aerr == nil, 'get_attributes failed: ' .. tostring(aerr and aerr.message))
    assert(attrs and attrs.Attributes and attrs.Attributes.QueueArn, 'expected QueueArn')

    local rerr, rec = wait_cb(function(cb)
      sqs.ops.receive_messages(qurl, { visibility_timeout = 0, max_messages = 5, wait_time_seconds = 1 }, cb)
    end)
    assert(rerr == nil, 'receive_messages failed: ' .. tostring(rerr and rerr.message))
    assert(rec and rec.Messages and #rec.Messages >= 1, 'expected at least 1 received message')
    local body = vim.json.decode(rec.Messages[1].Body)
    eq(body.orderId, 'ord-99')

    local derr = wait_cb(function(cb)
      sqs.ops.delete_message(qurl, rec.Messages[1].ReceiptHandle, cb)
    end)
    assert(derr == nil, 'delete_message failed: ' .. tostring(derr and derr.message))
  end)

  wait_cb(function(cb)
    sqs.ops.delete_queue(qurl, cb)
  end)

  if not ok then
    error(run_err, 2)
  end
end

return T
