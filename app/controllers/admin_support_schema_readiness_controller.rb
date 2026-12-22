class AdminSupportSchemaReadinessController < ActionController::Base
  def show
    response.headers["Cache-Control"] = "no-store"
    head(AdminSupportSchemaReadiness.ready? ? :ok : :service_unavailable)
  end
end
