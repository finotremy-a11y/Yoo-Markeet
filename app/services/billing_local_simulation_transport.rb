class BillingLocalSimulationTransport
  def self.perform!(bytes:)
    BillingEmailLab.send(:require_lab!)
    raise BillingEmailLab::Invalid unless bytes.is_a?(String) && bytes.bytesize.positive?
  end
end
