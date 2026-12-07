require "test_helper"

class AccountMailDeliveryTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email_address: "outbox-model@example.test", password: "secret-password-1",
      email_verified_at: Time.current)
  end

  test "token rows store only encrypted secrets and a digest" do
    token = "synthetic-raw-token"
    delivery = create_delivery(kind: "password_reset", recipient_role: "primary", token:, expires_at: 24.hours.from_now)
    raw = AccountMailDelivery.connection.select_one(
      "SELECT recipient, token, token_digest, details FROM account_mail_deliveries WHERE id = #{delivery.id}")

    assert_equal Digest::SHA256.hexdigest(token), raw["token_digest"]
    assert_not_includes raw.values.join, token
    assert_not_includes raw.values.join, @user.email_address
    assert_equal token, delivery.reload.token
    assert_equal @user.email_address, delivery.recipient
    assert_not_includes delivery.inspect, token
  end

  test "alert snapshots are encrypted and normalized" do
    delivery = create_delivery(kind: "email_change_alert", recipient_role: "primary",
      recipient: " Outbox-Model@Example.Test ", details: { new_address: "next@example.test" })
    raw = AccountMailDelivery.connection.select_value("SELECT details FROM account_mail_deliveries WHERE id = #{delivery.id}")

    assert_not_includes raw, "next@example.test"
    assert_equal({ "new_address" => "next@example.test" }, delivery.reload.details)
    assert_equal "outbox-model@example.test", delivery.recipient
    assert_nil delivery.token_digest
  end

  test "kinds, roles, tokens and details are validated" do
    assert_not build_delivery(kind: "password_reset", recipient_role: "secondary", token: "t", expires_at: 1.hour.from_now).valid?
    assert_not build_delivery(kind: "password_reset", recipient_role: "primary", token: nil, expires_at: 1.hour.from_now).valid?
    assert_not build_delivery(kind: "password_reset", recipient_role: "primary", token: "t", expires_at: nil).valid?
    assert_not build_delivery(kind: "secondary_email_added", recipient_role: "primary", token: "t").valid?
    assert_not build_delivery(kind: "email_change_alert", recipient_role: "primary", details: {}).valid?
    assert_not build_delivery(kind: "email_change_alert", recipient_role: "primary",
      details: { new_address: "x@example.test", extra: "y@example.test" }).valid?
    assert_not build_delivery(kind: "secondary_email_added", recipient_role: "primary", request_key: "not-a-uuid").valid?
    assert_not build_delivery(kind: "secondary_email_added", recipient_role: "primary", status: "sent").valid?
    assert build_delivery(kind: "secondary_email_added", recipient_role: "primary").valid?
  end

  test "database constraints reject inconsistent rows" do
    delivery = create_delivery(kind: "secondary_email_added", recipient_role: "primary")

    rows = AccountMailDelivery.where(id: delivery.id)

    [ { recipient_role: "pending_primary" }, { status: "sending" }, { status: "sent", next_attempt_at: nil },
      { token_digest: "a" * 64 }, { attempts: -1 } ].each do |change|
      assert_raises(ActiveRecord::StatementInvalid, change.inspect) do
        AccountMailDelivery.transaction(requires_new: true) { rows.update_all(change) }
      end
    end
    reset = create_delivery(kind: "password_reset", recipient_role: "primary", token: "synthetic-token", expires_at: 1.hour.from_now)
    assert_raises(ActiveRecord::StatementInvalid) do
      AccountMailDelivery.transaction(requires_new: true) { AccountMailDelivery.where(id: reset.id).update_all(token_digest: nil) }
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      AccountMailDelivery.transaction(requires_new: true) { User.where(id: @user.id).update_all(account_mail_password_reset_generation: -1) }
    end
  end

  test "one row per request, kind and recipient role" do
    key = SecureRandom.uuid
    create_delivery(kind: "secondary_email_added", recipient_role: "primary", request_key: key)
    create_delivery(kind: "secondary_email_added", recipient_role: "secondary", request_key: key,
      recipient: "second@example.test")

    assert_raises(ActiveRecord::RecordNotUnique) do
      create_delivery(kind: "secondary_email_added", recipient_role: "primary", request_key: key)
    end
  end

  test "snapshots are immutable, transitions are guarded and rows are never destroyed" do
    delivery = create_delivery(kind: "email_change_alert", recipient_role: "primary", details: { new_address: "a@example.test" })

    assert_raises(ActiveRecord::ReadonlyAttributeError) { delivery.update!(recipient: "other@example.test") }
    assert_raises(ActiveRecord::ReadonlyAttributeError) { delivery.update!(details: { new_address: "b@example.test" }) }
    assert_raises(ActiveRecord::RecordInvalid) { delivery.reload.update!(status: "sent", attempts: 1, attempted_at: Time.current, next_attempt_at: nil) }
    assert_not delivery.reload.destroy
    assert AccountMailDelivery.exists?(delivery.id)
  end

  test "only synthetic addresses pass the recipient guard" do
    %w[a@example.com a@example.net a@example.org a@farm.test].each { |address| assert AccountMailDelivery.synthetic_address?(address) }
    %w[a@gmail.com a@example.com.evil.fr a@test a@.test a@notexample.com].each do |address|
      assert_not AccountMailDelivery.synthetic_address?(address), address
    end
  end

  private
    def build_delivery(**attributes)
      AccountMailDelivery.new({ user: @user, request_key: SecureRandom.uuid, recipient: @user.email_address }.merge(attributes))
    end

    def create_delivery(**attributes)
      build_delivery(**attributes).tap(&:save!)
    end
end
