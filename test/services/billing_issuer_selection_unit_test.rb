require "minitest/autorun"
require "active_record"
require "active_support/core_ext/object/deep_dup"
require_relative "../../app/services/billing_workflow"

class BillingIssuerSelectionUnitTest < Minitest::Test
  Shop = Struct.new(:id)
  Assignment = Struct.new(:billing_issuer_id)
  Issuer = Struct.new(:id, :shop_id, :legal_reference, :legal_identity, :next_number)

  class AssignmentLookup
    attr_reader :lookups, :locks

    def initialize(shop_id, issuer_id)
      @shop_id = shop_id
      @assignment = Assignment.new(issuer_id)
      @lookups = []
      @locks = 0
    end

    def lock
      @locks += 1
      self
    end

    def find_by!(shop_id:)
      @lookups << shop_id
      raise ActiveRecord::RecordNotFound unless shop_id == @shop_id

      @assignment
    end
  end

  class IssuerLookup
    attr_reader :lookups, :locks

    def initialize(*issuers)
      @issuers = issuers
      @lookups = []
      @locks = 0
    end

    def lock
      @locks += 1
      self
    end

    def find_by!(id:, shop_id:)
      @lookups << { id:, shop_id: }
      @issuers.find { |issuer| issuer.id == id && issuer.shop_id == shop_id } ||
        raise(ActiveRecord::RecordNotFound)
    end

    def find(id)
      @issuers.find { |issuer| issuer.id == id } || raise(ActiveRecord::RecordNotFound)
    end
  end

  def setup
    @shop = Shop.new(10)
    @issuer = Issuer.new(100, 10, "synthetic", { "name" => "Synthetic issuer" }, 7)
    @other = Issuer.new(200, 20, "other", { "name" => "Other issuer" }, 12)
    @assignments = AssignmentLookup.new(@shop.id, @issuer.id)
    @issuers = IssuerLookup.new(@issuer, @other)
    @tenant_scope = Module.new do
      def self.without_tenant
        yield
      end
    end
    install_doubles
  end

  def teardown
    %i[BillingIssuerShop BillingIssuer ActsAsTenant].each do |name|
      BillingWorkflow.send(:remove_const, name) if @installed_constants&.include?(name)
    end
  end

  def test_selects_current_shop_issuer_with_or_without_expected_id
    [ nil, @issuer.id ].each do |expected_id|
      selected = BillingWorkflow.send(:issuer_for!, @shop, expected_id:)
      assert_equal @issuer.id, selected.fetch(:id)
      assert_equal "synthetic", selected.fetch(:snapshot).fetch("legal_reference")
      assert_equal({ "name" => "Synthetic issuer" }, selected.fetch(:snapshot).fetch("legal_identity"))
      selected.fetch(:snapshot).fetch("legal_identity")["name"] = "Changed"
      assert_equal "Synthetic issuer", @issuer.legal_identity.fetch("name")
    end

    assert_equal [ @shop.id, @shop.id ], @assignments.lookups
    assert_equal [ { id: @issuer.id, shop_id: @shop.id } ] * 2, @issuers.lookups
    assert_equal 2, @assignments.locks
    assert_equal 2, @issuers.locks
    assert_equal [ 7, 12 ], [ @issuer.next_number, @other.next_number ]
  end

  def test_rejects_another_shop_issuer_without_changing_numbers
    @assignments = AssignmentLookup.new(@shop.id, @other.id)
    BillingWorkflow.send(:remove_const, :BillingIssuerShop)
    BillingWorkflow.const_set(:BillingIssuerShop, @assignments)

    assert_raises(ActiveRecord::RecordNotFound) do
      BillingWorkflow.send(:issuer_for!, @shop, expected_id: @other.id)
    end
    assert_equal [ @shop.id ], @assignments.lookups
    assert_equal [ { id: @other.id, shop_id: @shop.id } ], @issuers.lookups
    assert_equal 1, @assignments.locks
    assert_equal 1, @issuers.locks
    assert_equal [ 7, 12 ], [ @issuer.next_number, @other.next_number ]
  end

  def test_rejects_a_different_expected_issuer_before_issuer_lookup
    error = assert_raises(BillingWorkflow::Invalid) do
      BillingWorkflow.send(:issuer_for!, @shop, expected_id: @other.id)
    end

    assert_equal :issuer_mismatch, error.code
    assert_empty @issuers.lookups
    assert_equal 0, @issuers.locks
    assert_equal [ 7, 12 ], [ @issuer.next_number, @other.next_number ]
  end

  private
    def install_doubles
      @installed_constants = []
      { BillingIssuerShop: @assignments, BillingIssuer: @issuers, ActsAsTenant: @tenant_scope }.each do |name, double|
        raise "#{name} already defined on BillingWorkflow" if BillingWorkflow.const_defined?(name, false)

        BillingWorkflow.const_set(name, double)
        @installed_constants << name
      end
    end
end
