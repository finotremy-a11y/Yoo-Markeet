require "minitest/autorun"
require "action_controller"
require "rails"
require "stringio"
require "yaml"

module Seller
  class BaseController < ActionController::Base
  end
end
require_relative "../../app/controllers/seller/billing_requests_controller"

class BillingFreshProduceParametersTest < Minitest::Test
  def input
    ActionController::Parameters.new(
      deliveries: [ {
        note_id: "1",
        location: { zone: "Europe/Paris", territory: "metropolitan_france", confirmed: "true", reference: "Synthetic location" },
        eligibility: { confirmed: "true", reference: "Synthetic goods" },
        contract: { kind: "none", due_on: nil, confirmed: "true", reference: "Synthetic contract" }
      } ],
      fiscal_year: { starts_on: "2026-01-01", confirmed: "true", reference: "Synthetic year" },
      late_approval: nil
    )
  end

  def test_validated_fields_are_normalized_without_accepting_actor_identity
    controller = Seller::BillingRequestsController.new
    result = controller.send(:fresh_produce_parameter!, input)
    assert_equal 1, result.fetch(:deliveries).first.fetch(:note_id)
    assert_equal true, result.fetch(:deliveries).first.fetch(:contract).fetch(:confirmed)
    assert_nil result.fetch(:deliveries).first.fetch(:contract).fetch(:due_on)
    assert_nil result.fetch(:late_approval)

    untrusted = input
    untrusted[:deliveries].first[:contract][:user_id] = 123
    assert_raises(ActionController::BadRequest) { controller.send(:fresh_produce_parameter!, untrusted) }
  end

  def test_late_approval_requires_explicit_boolean_and_keeps_the_reason
    controller = Seller::BillingRequestsController.new
    parameters = input
    parameters[:late_approval] = { confirmed: "true", reason: "Synthetic issuance delay" }
    approval = controller.send(:fresh_produce_parameter!, parameters).fetch(:late_approval)
    assert_equal true, approval.fetch(:confirmed)
    assert_equal "Synthetic issuance delay", approval.fetch(:reason)

    parameters[:late_approval][:confirmed] = "unknown"
    assert_raises(ActionController::BadRequest) { controller.send(:fresh_produce_parameter!, parameters) }
  end

  def test_french_warning_and_accounting_notice_are_available
    translations = YAML.safe_load_file(File.expand_path("../../config/locales/invoicing.fr.yml", __dir__))
    backend = I18n::Backend::Simple.new
    backend.store_translations(:fr, translations.fetch("fr"))

    %w[invoicing.billing_legal_deadline_approval_required invoicing.billing_contractual_deadline_approval_required
       invoicing.billing_prior_exercise_notice].each do |key|
      assert_instance_of String, backend.translate(:fr, key)
    end
  end

  def test_invalid_requests_render_the_distinct_deadline_warnings
    translations = YAML.safe_load_file(File.expand_path("../../config/locales/invoicing.fr.yml", __dir__))
    backend = I18n::Backend::Simple.new
    backend.store_translations(:fr, translations.fetch("fr"))
    controller = Seller::BillingRequestsController.new
    controller.define_singleton_method(:t) { |key| backend.translate(:fr, key) }
    controller.define_singleton_method(:render) { |**options| options }
    errors = {
      legal_deadline_approval_required: "invoicing.billing_legal_deadline_approval_required",
      contractual_deadline_approval_required: "invoicing.billing_contractual_deadline_approval_required",
      partial_credit_unavailable: "invoicing.billing_partial_credit_unavailable"
    }

    previous_logger = Rails.logger
    Rails.logger = Logger.new(StringIO.new)
    errors.each do |code, key|
      response = controller.send(:render_invalid_billing_request, Struct.new(:code).new(code))
      assert_equal :unprocessable_entity, response.fetch(:status)
      assert_equal backend.translate(:fr, key), response.fetch(:plain)
    end
  ensure
    Rails.logger = previous_logger
  end
end
