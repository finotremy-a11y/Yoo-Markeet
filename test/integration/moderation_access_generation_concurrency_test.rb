require "test_helper"
require "timeout"

class ModerationAccessGenerationConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  test "a renewal in another process invalidates the previously issued cookie" do
    admin = User.create!(email_address: "moderation-generation-race-admin@example.com", password: "password",
      email_verified_at: Time.current)
    admin.update_columns(platform_admin: true)
    customer = User.create!(email_address: "moderation-generation-race-customer@example.com", password: "password",
      email_verified_at: Time.current)
    conversation = Conversation.create!(scope_kind: "support", subject: "Support", created_by: customer)
    conversation.messages.create!(author: customer, body: "Contenu privé", idempotency_key: "generation-race",
      published_at: Time.current)
    sign_in_as(admin)
    admin_session = Current.session
    admin_session.update!(mfa_verified_at: Time.current)
    post access_conversations_path, params: { access_reason: "Premier motif" }
    assert_response :redirect
    assert_equal 1, admin_session.reload.admin_moderation_generation
    reader, writer = IO.pipe
    worker = nil

    code = <<~RUBY
      Current.session = Session.find(ENV.fetch("MODERATION_SESSION"))
      holder = Class.new do
        include ModerationAccess
        attr_accessor :params, :session
      end.new
      holder.params = { access_reason: "Nouveau motif" }
      holder.session = {}
      raise "Renewal failed" unless holder.send(:grant_moderation_access)
      puts "RENEWED"
    RUBY
    database_url = URI.parse(ENV.fetch("DATABASE_URL", "postgresql:///"))
    database_url.path = "/#{ActiveRecord::Base.connection_db_config.database}"
    worker = Process.spawn({ "MODERATION_SESSION" => admin_session.id.to_s, "DATABASE_URL" => database_url.to_s },
      RbConfig.ruby, "bin/rails", "runner", code, out: writer)
    writer.close
    output = Timeout.timeout(20) { reader.read }
    _pid, status = Process.wait2(worker)
    worker = nil
    assert status.success?
    assert_equal "RENEWED\n", output
    assert_equal 1, admin_session.admin_moderation_generation
    assert_equal 2, admin_session.reload.admin_moderation_generation

    get conversation_path(conversation)
    assert_response :forbidden
    assert_not_includes response.body, "Contenu privé"
    post access_conversations_path, params: { access_reason: "Motif valide" }
    assert_response :redirect
    get conversation_path(conversation)
    assert_response :success
    assert_includes response.body, "Contenu privé"
  ensure
    if worker
      Process.kill("TERM", worker)
      Process.wait(worker)
    end
    reader&.close
    writer&.close unless writer&.closed?
    PlatformAdminAccessLog.where(actor: admin).delete_all if admin
    conversation&.messages&.destroy_all
    conversation&.destroy!
    admin&.destroy!
    customer&.destroy!
    Current.reset
  end
end
