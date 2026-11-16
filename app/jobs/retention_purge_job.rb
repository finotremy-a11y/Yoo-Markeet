class RetentionPurgeJob < ApplicationJob
  queue_as :default

  def perform(at: Time.current)
    RetentionPurge.call(at:)
  end
end
