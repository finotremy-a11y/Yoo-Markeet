require "test_helper"

class ApplicationPolicyTest < ActiveSupport::TestCase
  test "policy methods deny access by default" do
    policy = ApplicationPolicy.new(User.take, Object.new)

    %i[index? show? create? new? update? edit? destroy?].each do |action|
      refute policy.public_send(action), "expected #{action} to deny access"
    end
  end

  test "scope subclasses must implement resolve" do
    scope = ApplicationPolicy::Scope.new(User.take, User.all)

    assert_raises(NoMethodError) { scope.resolve }
  end
end
