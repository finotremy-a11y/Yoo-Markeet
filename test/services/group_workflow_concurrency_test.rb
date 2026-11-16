require "test_helper"
require "timeout"

class GroupWorkflowConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @seller = User.create!(email_address: "groups-race-seller@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @buyer = User.create!(email_address: "groups-race-buyer@example.com", password: "password",
      email_verified_at: Time.current)
    @application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: @application, name: "Group race")
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    Current.session = @seller_session
    @group = GroupWorkflow.create!(actor: @seller, shop: @shop, name: "Group race",
      invitation_email: @buyer.email_address,
      consent_attributes: { representative_name: "Representative", representative_role: "Director",
        confirmation_channel: "Email" })
    @token = ActionMailer::Base.deliveries.last.body.decoded.match(/token=([A-Za-z0-9_-]+)/)[1]
    @invitation = ActsAsTenant.with_tenant(@shop) { @group.group_invitations.sole }
  end

  teardown do
    Current.reset
    ActsAsTenant.without_tenant do
      [ GroupNotification, GroupEvent, GroupInvitation, GroupConsent, GroupMembership, GroupRequest, Group ]
        .each { |model| model.where(shop_id: @shop.id).delete_all }
      @shop.delete
    end
    @seller_session.destroy!
    @buyer_session.destroy!
    @application.delete
    @seller.destroy!
    @buyer.destroy!
  end

  test "simultaneous acceptance consumes the secret once and activates exactly one principal" do
    results = race([ @buyer_session, @buyer_session ]) do |index|
      GroupWorkflow.accept_invitation!(actor: User.find(@buyer.id), token: @token)
      :accepted
    rescue GroupWorkflow::InvalidAction
      :invalid
    end
    assert_equal [ :accepted, :invalid ], results.sort
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "active", @group.reload.status
      assert_equal 1, @group.group_memberships.where(role: "primary", status: "active").count
      assert_equal 1, @group.group_events.where(event_type: "invitation_accepted").count
    end
  end

  test "revocation racing acceptance leaves one terminal invitation and no partial activation" do
    results = race([ @buyer_session, @seller_session ]) do |index|
      if index.zero?
        GroupWorkflow.accept_invitation!(actor: User.find(@buyer.id), token: @token)
        :accepted
      else
        invitation = GroupInvitation.find(@invitation.id)
        GroupWorkflow.revoke_invitation!(actor: User.find(@seller.id), invitation:)
        :revoked
      end
    rescue GroupWorkflow::InvalidAction
      :invalid
    end
    assert_includes [ [ :accepted, :invalid ], [ :invalid, :revoked ] ], results.sort
    ActsAsTenant.with_tenant(@shop) do
      @invitation.reload
      assert_not @invitation.accepted_at.present? && @invitation.revoked_at.present?
      assert_equal @invitation.accepted_at.present? ? "active" : "forming", @group.reload.status
      assert_equal @invitation.accepted_at.present? ? 1 : 0, @group.group_memberships.count
    end
  end

  test "concurrent invitations competing for the fifth place cannot exceed the administrator quota" do
    Current.session = @buyer_session
    GroupWorkflow.accept_invitation!(actor: @buyer, token: @token)
    4.times do |index|
      GroupWorkflow.invite!(actor: @buyer, group: @group, email: "quota#{index}@example.com", role: "member")
    end
    results = race([ @buyer_session, @buyer_session ]) do |index|
      GroupWorkflow.invite!(actor: User.find(@buyer.id), group: Group.find(@group.id),
        email: "last#{index}@example.com", role: "member")
      :sent
    rescue GroupWorkflow::LimitExceeded
      :limited
    end
    assert_equal [ :limited, :sent ], results.sort
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 5, GroupInvitation.where(invited_by: @buyer, role: "member").count
    end
  end

  private
    def race(sessions)
      ready, start = Queue.new, Queue.new
      threads = sessions.each_with_index.map do |session, index|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Current.session = Session.find(session.id)
            ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
              ready << true
              Timeout.timeout(10) { start.pop }
              yield index
            end
          ensure
            Current.reset
          end
        end
      end
      sessions.size.times { Timeout.timeout(10) { ready.pop } }
      sessions.size.times { start << true }
      threads.map { |thread| Timeout.timeout(30) { thread.value } }
    ensure
      threads&.each { |thread| thread.join(30) }
    end
end
