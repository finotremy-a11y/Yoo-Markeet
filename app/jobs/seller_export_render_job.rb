class SellerExportRenderJob < ApplicationJob
  self.enqueue_after_transaction_commit = false
  queue_as :seller_exports

  def perform(admission_id, fencing_token)
    SellerExportAsyncWorkflow.run!(admission_id: admission_id, fencing_token: fencing_token)
  end
end
