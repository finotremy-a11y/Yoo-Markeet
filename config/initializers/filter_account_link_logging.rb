require "rails/rack/logger"

module FilterAccountLinkLogging
  private
    def started_request_message(request)
      original = request.filtered_path
      filtered = original.sub(%r{\A(/(?:passwords|email_verifications|email_changes|secondary_emails)/)[^/?]+}, '\1[FILTERED]')
      super.sub(original, filtered)
    end
end

Rails::Rack::Logger.prepend(FilterAccountLinkLogging)
