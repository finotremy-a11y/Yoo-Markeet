class BillingResendTransport
  class Unavailable < StandardError; end

  def self.enabled?
    false
  end

  def self.deliver!(**)
    raise Unavailable
  end
end
