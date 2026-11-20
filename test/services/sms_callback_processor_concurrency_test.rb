require "test_helper"
require_relative "../support/sms_test_helper"

class SmsCallbackProcessorConcurrencyTest < ActiveSupport::TestCase
  include SmsTestHelper
  self.use_transactional_tests = false

  setup do
    setup_sms_test
    allow_sms_delivery
    @prepared = prepare_sms_delivery
  end
  teardown { teardown_sms_test }

  test "concurrent duplicate status callbacks persist once and apply once" do
    fields = callback_fields(status: "delivered")
    url = callback_url(token: @prepared.callback_token)
    signature = @validator.build_signature_for(url, fields)
    query = URI.parse(url).query
    ready = Queue.new
    gate = Queue.new
    results = Queue.new
    workers = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          gate.pop
          result = @callback_processor.receive!(query_string: query,
            content_type: "application/x-www-form-urlencoded", raw_body: Rack::Utils.build_query(fields),
            form_parameters: fields, signature:)
          results << result.id
        end
      end
    end
    2.times { ready.pop }
    2.times { gate << true }
    workers.each(&:join)

    assert_equal results.pop, results.pop
    assert_equal 1, SmsCallbackInbox.count
    assert_equal "delivered", @prepared.attempt.reload.status
    assert_equal "committed", @prepared.attempt.sms_budget_reservation.reload.status
  ensure
    workers&.each(&:join)
  end
end
