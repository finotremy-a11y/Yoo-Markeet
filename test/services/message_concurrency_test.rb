require "test_helper"
require "timeout"
require_relative "../support/group_order_test_setup"

class MessageConcurrencyTest < ActiveSupport::TestCase
  include GroupOrderTestSetup
  self.use_transactional_tests = false

  setup do
    build_group_order_scenario
    Current.session = @buyer_session
    @conversation = ConversationWorkflow.create!(actor: @buyer, scope_kind: "group", subject: "Group", shop: @shop, group: @group)
  end

  teardown do
    MessageNotification.where(message_id: @conversation.messages.select(:id)).delete_all
    @conversation.messages.destroy_all
    @conversation.destroy!
    destroy_group_order_scenario
  end

  test "simultaneous replays publish a single message and notification per recipient" do
    results = race([ @buyer_session, @buyer_session ]) do
      MessageWorkflow.publish!(actor: User.find(@buyer.id), conversation: Conversation.find(@conversation.id),
        body: "Same content", idempotency_key: "same").id
    end
    assert_equal 1, results.uniq.size
    assert_equal 1, @conversation.messages.count
    assert_equal [ @seller.id, @member.id ].sort, MessageNotification.order(:recipient_id).pluck(:recipient_id)
  end

  test "departure racing a publication never retains group access or sends a queued email afterward" do
    race([ @buyer_session, @member_session ]) do |index|
      ActsAsTenant.with_tenant(@shop) do
        if index.zero?
          MessageWorkflow.publish!(actor: User.find(@buyer.id), conversation: Conversation.find(@conversation.id),
            body: "Concurrent", idempotency_key: "concurrent")
        else
          GroupWorkflow.leave!(actor: User.find(@member.id), membership: GroupMembership.find_by!(user_id: @member.id, group_id: @group.id))
        end
      end
    end
    assert_not ConversationPolicy.new(@member, @conversation).show?
    assert_not MessagePolicy.new(@member, @conversation.messages.sole).show?
    assert_no_difference "ActionMailer::Base.deliveries.size" do
      MessageNotification.where(recipient_id: @member.id).each { |notification| MessageNotificationEmailJob.perform_now(notification.id) }
    end
  end

  private
    def race(sessions)
      ready, start = Queue.new, Queue.new
      threads = sessions.each_with_index.map do |session, index|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Current.session = Session.find(session.id)
            ready << true
            Timeout.timeout(10) { start.pop }
            yield index
          ensure
            Current.reset
            ActsAsTenant.current_tenant = nil
          end
        end
      end
      sessions.size.times { Timeout.timeout(10) { ready.pop } }
      sessions.size.times { start << true }
      threads.map { |thread| Timeout.timeout(30) { thread.value } }
    ensure
      threads&.each do |thread|
        thread.join(30)
        thread.kill if thread.alive?
        thread.join
      end
    end
end
