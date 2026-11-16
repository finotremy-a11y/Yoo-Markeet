require "test_helper"

class PurgeUnverifiedAccountsJobTest < ActiveJob::TestCase
  test "expired unverified accounts are deleted with associated sessions and delivery counters" do
    expired_user = User.create!(
      email_address: "expired-account@example.com",
      password: "password",
      password_confirmation: "password",
      created_at: 31.days.ago,
      unverified_account_expires_at: 1.second.ago,
      email_verification_token_digest: Digest::SHA256.hexdigest("expired")
    )
    expired_user.sessions.create!
    AccountEmailDelivery.create!(user: expired_user, purpose: "email_verification", created_at: Time.current)
    verified_user = users(:one)

    PurgeUnverifiedAccountsJob.perform_now(at: Time.current)

    assert_nil User.find_by(id: expired_user.id)
    assert_equal 0, Session.where(user_id: expired_user.id).count
    assert_equal 0, AccountEmailDelivery.where(user_id: expired_user.id).count
    assert User.exists?(verified_user.id)
  end

  test "accounts remain until the exact deadline and verified accounts are preserved" do
    deadline = Time.current + 1.hour
    user = User.create!(
      email_address: "not-yet-expired@example.com",
      password: "password",
      password_confirmation: "password",
      unverified_account_expires_at: deadline
    )
    verified_user = users(:one)

    PurgeUnverifiedAccountsJob.perform_now(at: deadline - 1.second)
    assert User.exists?(user.id)

    PurgeUnverifiedAccountsJob.perform_now(at: deadline)
    assert_not User.exists?(user.id)
    assert User.exists?(verified_user.id)
  end

  test "a new account can be created with the same address after the purge and security logs are untouched" do
    expired_user = User.create!(
      email_address: "returning@example.com",
      password: "password",
      password_confirmation: "password",
      unverified_account_expires_at: 1.second.ago,
      email_verification_token_digest: Digest::SHA256.hexdigest("old-link")
    )
    event = SecurityEvent.create!(
      event_type: "platform_admin_manual_recovery",
      subject_user_id: expired_user.id,
      recorded_by: "Personne de confiance",
      occurred_at: Time.current
    )

    PurgeUnverifiedAccountsJob.perform_now(at: Time.current)

    assert_nil User.find_by(email_address: "returning@example.com")
    assert SecurityEvent.exists?(event.id)

    reborn = User.create!(email_address: "returning@example.com", password: "password", password_confirmation: "password")
    assert_in_delta 30.days.from_now.to_i, reborn.unverified_account_expires_at.to_i, 5
  end

  test "purge deletes private discovery preferences and anonymizes reports" do
    user = User.create!(email_address: "expired@example.com", password: "password", password_confirmation: "password",
      unverified_account_expires_at: 1.second.ago)
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    report = ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Pomme", published: true)
      ProductFavorite.create!(user: user, product: product)
      ShopFollow.create!(user: user)
      ProductReport.create!(product: product, reporter: user, category: "third_party_rights", reason: "À examiner")
    end
    PurgeUnverifiedAccountsJob.perform_now
    assert_not User.exists?(user.id)
    ActsAsTenant.with_tenant(shop) do
      assert_nil report.reload.reporter_id
      assert_empty ProductFavorite.where(user_id: user.id)
      assert_empty ShopFollow.where(user_id: user.id)
    end
  end
end
