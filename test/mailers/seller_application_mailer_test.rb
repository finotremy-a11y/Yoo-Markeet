require "test_helper"

class SellerApplicationMailerTest < ActionMailer::TestCase
  setup do
    @user = users(:one)
    @application = SellerApplication.create!(user: @user)
  end

  test "application notifications reach the applicant and include requested reasons" do
    reason = "Préciser les produits proposés"
    mails = [
      SellerApplicationMailer.received(@application),
      SellerApplicationMailer.information_requested(@application, reason),
      SellerApplicationMailer.accepted(@application),
      SellerApplicationMailer.rejected(@application, reason)
    ]

    assert mails.all? { |mail| mail.to == [ @user.email_address ] }
    assert_equal 4, mails.length
    assert mails.all? { |mail| mail.subject.present? }
    assert_includes mails[1].body.decoded, reason
    assert_includes mails[3].body.decoded, reason
  end
end
