# frozen_string_literal: true

require "test_helper"

module Verquest
  class UnknownKeysTest < Minitest::Test
    include ConfigurationTestHelper

    class OrdersRequest < Verquest::Base
      version "2025-06" do
        field :name, type: :string
        field :quantity, type: :integer
      end

      version "2025-08" do
        field :site_id, type: :string
      end
    end

    class OrdersQuery < Verquest::Base
      location :query

      version "2025-06" do
        field :page, type: :integer, minimum: 1
        field :search, type: :string
      end
    end

    class DealPath < Verquest::Base
      location :path

      version("2025-06") { field :id, type: :string, required: true, pattern: "^deal_" }
    end

    class OpenRequest < Verquest::Base
      version "2025-06" do
        schema_options additional_properties: true
        field :name, type: :string
      end
    end

    class PatternRequest < Verquest::Base
      version "2025-06" do
        schema_options additional_properties: false, pattern_properties: {"^x-" => {type: "string"}}
        field :name, type: :string
      end
    end

    class TypedExtrasRequest < Verquest::Base
      version "2025-06" do
        schema_options additional_properties: {type: "integer"}
        field :name, type: :string
      end
    end

    class UnevaluatedRequest < Verquest::Base
      version "2025-06" do
        schema_options additional_properties: nil, unevaluated_properties: false
        field :name, type: :string
      end
    end

    class EmptyRequest < Verquest::Base
      version("2025-06") {}
    end

    class Dog < Verquest::Base
      version "2025-06" do
        const :type, value: "dog"
        field :name, type: :string
      end
    end

    class Cat < Verquest::Base
      version "2025-06" do
        const :type, value: "cat"
        field :name, type: :string
        field :lives, type: :integer
      end
    end

    class NullablePet < Verquest::Base
      version "2025-06" do
        one_of discriminator: :type do
          reference :dog, from: Dog, nullable: true
          reference :cat, from: Cat
        end
      end
    end

    class PetV1 < Verquest::Base
      version "2025-06" do
        one_of discriminator: :type do
          reference :dog, from: Dog
          reference :cat, from: Cat
        end
      end

      version "2025-08", inherit: false do
        field :nickname, type: :string
      end
    end

    class Pet < Verquest::Base
      version "2025-06" do
        one_of discriminator: :type do
          reference :dog, from: Dog
          reference :cat, from: Cat
        end
      end
    end

    def unknown_error(key, version, names)
      accepts = names.empty? ? " none" : ": #{names.join(", ")}"
      {pointer: "/#{key}", type: "unknown", message: "`#{key}` isn't a parameter of version #{version}. It accepts#{accepts}.", details: {accepted: names}}
    end

    def test_an_unknown_key_is_rejected
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({"name" => "A", "colour" => "red"}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal [unknown_error("colour", "2025-06", %w[name quantity])], error.errors
    end

    def test_the_message_and_details_are_exact
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({"colour" => "red"}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal [{
        pointer: "/colour",
        type: "unknown",
        message: "`colour` isn't a parameter of version 2025-06. It accepts: name, quantity.",
        details: {accepted: %w[name quantity]}
      }], error.errors
    end

    def test_a_version_without_properties_accepts_none
      error = assert_raises(InvalidParamsError) do
        EmptyRequest.process({"colour" => "red"}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal [{pointer: "/colour", type: "unknown", message: "`colour` isn't a parameter of version 2025-06. It accepts none.", details: {accepted: []}}], error.errors
    end

    def test_a_declared_symbol_key_is_reported
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({:name => "A", "quantity" => 1}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal [{pointer: "/name", type: "unknown", message: "`name` isn't a String key; process reads String keys only", details: {accepted: %w[name quantity]}}], error.errors
    end

    def test_an_undeclared_symbol_key_is_unknown
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({colour: "red"}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal [unknown_error("colour", "2025-06", %w[name quantity])], error.errors
    end

    def test_the_pointer_is_escaped
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({"a/b" => 1, "~x" => 2}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal %w[/a~1b /~0x], error.errors.map { |e| e[:pointer] }
    end

    def test_the_other_version_pointer_is_escaped
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({"site_id" => "s"}, version: "2025-06", reject_other_version_keys: true)
      end

      assert_equal ["/site_id"], error.errors.map { |e| e[:pointer] }
    end

    # Mapping keeps declared properties only, so an accepted key passes without showing in the result
    def test_keys_an_open_schema_accepts_are_not_reported
      params = {"name" => "A", "extra" => 1}
      expected = OpenRequest.process(params, version: "2025-06", remove_extra_root_keys: false)

      assert_equal expected, OpenRequest.process(params, version: "2025-06", reject_unknown_keys: true, remove_extra_root_keys: false)
    end

    def test_keys_matching_pattern_properties_are_not_reported
      error = assert_raises(InvalidParamsError) do
        PatternRequest.process({"name" => "A", "x-trace" => "t", "colour" => "red"}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal [unknown_error("colour", "2025-06", %w[name])], error.errors
    end

    def test_keys_matching_pattern_properties_are_validated
      assert_equal({"name" => "A"}, PatternRequest.process({"name" => "A", "x-trace" => "t"}, version: "2025-06", reject_unknown_keys: true))

      error = assert_raises(InvalidParamsError) do
        PatternRequest.process({"x-trace" => 1}, version: "2025-06", reject_unknown_keys: true, remove_extra_root_keys: false)
      end

      refute_includes error.errors.map { |e| e[:type] }, "unknown"
    end

    def test_the_default_additional_properties_opens_the_schema
      with_configuration(default_additional_properties: true) do
        klass = Class.new(Verquest::Base) { version("2025-06") { field :name, type: :string } }

        assert_equal({"name" => "A"}, klass.process({"name" => "A", "extra" => 1}, version: "2025-06", reject_unknown_keys: true, remove_extra_root_keys: false))
      end
    end

    def test_declared_keys_pass
      assert_equal({"name" => "A"}, OrdersRequest.process({"name" => "A"}, version: "2025-06", reject_unknown_keys: true))
    end

    def test_an_other_version_key_keeps_its_own_error_next_to_the_unknown_ones
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({"site_id" => "site_1", "colour" => "red"}, version: "2025-06", reject_unknown_keys: true, reject_other_version_keys: true)
      end

      assert_equal [
        {pointer: "/site_id", type: "other_version", message: "`site_id` isn't available in version 2025-06", details: nil},
        unknown_error("colour", "2025-06", %w[name quantity])
      ], error.errors
    end

    def test_other_version_unknown_and_invalid_values_are_reported_in_one_failure
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({"site_id" => "s", "colour" => "red", "quantity" => "bad"}, version: "2025-06", reject_unknown_keys: true, reject_other_version_keys: true)
      end

      assert_equal %w[other_version unknown], error.errors.first(2).map { |e| e[:type] }
      assert_equal %w[/site_id /colour /quantity], error.errors.map { |e| e[:pointer] }
    end

    def test_an_other_version_key_is_unknown_without_the_other_version_check
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({"site_id" => "site_1"}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal [unknown_error("site_id", "2025-06", %w[name quantity])], error.errors
    end

    def test_unknown_keys_and_invalid_values_are_reported_together_unknown_first
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({"quantity" => "many", "colour" => "red"}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal "unknown", error.errors.first[:type]
      assert_equal %w[/colour /quantity], error.errors.map { |e| e[:pointer] }
    end

    def test_unknown_keys_are_not_also_reported_as_additional_properties
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({"colour" => "red"}, version: "2025-06", reject_unknown_keys: true, remove_extra_root_keys: false)
      end

      assert_equal [unknown_error("colour", "2025-06", %w[name quantity])], error.errors
    end

    def test_the_option_wins_over_remove_extra_root_keys
      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({"colour" => "red"}, version: "2025-06", reject_unknown_keys: true, remove_extra_root_keys: true)
      end

      assert_equal [unknown_error("colour", "2025-06", %w[name quantity])], error.errors
    end

    def test_path_keys_are_checked_too
      error = assert_raises(InvalidParamsError) do
        DealPath.process({"id" => "deal_1", "format" => "json"}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal [unknown_error("format", "2025-06", %w[id])], error.errors
    end

    def test_a_lenient_version_reports_unknown_keys_and_still_reports_corrections
      corrections = []
      error = assert_raises(InvalidParamsError) do
        with_configuration(lenient_through: "2025-06") do
          OrdersQuery.process({"page" => "", "colour" => "red"}, version: "2025-06", reject_unknown_keys: true) { |c| corrections << c }
        end
      end

      assert_equal [unknown_error("colour", "2025-06", %w[page search])], error.errors
      assert_equal [Correction.new(path: "/page", rule: :blank, from: "", to: nil)], corrections
    end

    def test_a_root_one_of_accepts_the_keys_of_any_variant
      params = {"type" => "dog", "name" => "Rex"}

      assert_equal params, Pet.process(params, version: "2025-06", reject_unknown_keys: true)
    end

    def test_a_root_one_of_reports_keys_no_variant_declares
      error = assert_raises(InvalidParamsError) do
        Pet.process({"type" => "dog", "name" => "Rex", "colour" => "red"}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal [unknown_error("colour", "2025-06", %w[type name lives])], error.errors
    end

    # A key of another variant isn't unknown; the oneOf reports it
    def test_a_root_one_of_leaves_a_key_of_another_variant_to_the_schema
      error = assert_raises(InvalidParamsError) do
        Pet.process({"type" => "dog", "name" => "Rex", "lives" => 9}, version: "2025-06", reject_unknown_keys: true)
      end

      refute_includes error.errors.map { |e| e[:type] }, "unknown"
    end

    def test_a_nullable_variant_keeps_the_root_one_of_checked
      error = assert_raises(InvalidParamsError) do
        NullablePet.process({"type" => "cat", "name" => "Tom", "colour" => "red"}, version: "2025-06", reject_unknown_keys: true)
      end

      assert_equal [unknown_error("colour", "2025-06", %w[type name lives])], error.errors
    end

    def test_a_key_of_another_versions_one_of_is_an_other_version_key
      error = assert_raises(InvalidParamsError) do
        PetV1.process({"nickname" => "x", "lives" => 9}, version: "2025-08", reject_other_version_keys: true, reject_unknown_keys: true)
      end

      assert_equal [{pointer: "/lives", type: "other_version", message: "`lives` isn't available in version 2025-08", details: nil}], error.errors
    end

    def test_property_names_of_a_root_one_of_are_its_variants_names
      assert_equal %w[type name lives], Pet.property_names(version: "2025-06")
    end

    def test_remove_extra_root_keys_still_drops_keys_an_open_schema_accepts
      assert_equal({"name" => "a"}, TypedExtrasRequest.process({"name" => "a", "controller" => "x"}, version: "2025-06", reject_unknown_keys: true))
    end

    def test_without_additional_properties_unevaluated_properties_closes_the_schema
      error = assert_raises(InvalidParamsError) do
        UnevaluatedRequest.process({"name" => "a", "colour" => "red"}, version: "2025-06", reject_unknown_keys: true, remove_extra_root_keys: false)
      end

      assert_equal [unknown_error("colour", "2025-06", %w[name])], error.errors
    end

    def test_the_errors_are_a_failed_result_with_result_handling
      with_configuration(validation_error_handling: :result) do
        result = OrdersRequest.process({"quantity" => "many", "colour" => "red"}, version: "2025-06", reject_unknown_keys: true)

        assert_predicate result, :failure?
        assert_equal unknown_error("colour", "2025-06", %w[name quantity]), result.errors.first
        assert_equal %w[/colour /quantity], result.errors.map { |e| e[:pointer] }
      end
    end

    def test_the_configuration_turns_the_check_on
      with_configuration(reject_unknown_keys: true) do
        assert_raises(InvalidParamsError) { OrdersRequest.process({"colour" => "red"}, version: "2025-06") }
      end
    end

    def test_the_kwarg_turns_off_the_configuration
      with_configuration(reject_unknown_keys: true) do
        assert_equal({"name" => "A"}, OrdersRequest.process({"name" => "A", "colour" => "red"}, version: "2025-06", reject_unknown_keys: false))
      end
    end

    def test_an_explicit_remove_extra_root_keys_wins_over_the_configuration
      with_configuration(reject_unknown_keys: true) do
        assert_equal({"name" => "A"}, OrdersRequest.process({"name" => "A", "colour" => "red"}, version: "2025-06", remove_extra_root_keys: true))
      end
    end

    def test_an_explicit_remove_extra_root_keys_false_keeps_the_configuration
      with_configuration(reject_unknown_keys: true) do
        assert_raises(InvalidParamsError) { OrdersRequest.process({"colour" => "red"}, version: "2025-06", remove_extra_root_keys: false) }
      end
    end

    def test_the_check_is_off_by_default
      assert_equal({"name" => "A"}, OrdersRequest.process({"name" => "A", "colour" => "red"}, version: "2025-06"))

      error = assert_raises(InvalidParamsError) do
        OrdersRequest.process({"colour" => "red"}, version: "2025-06", remove_extra_root_keys: false)
      end

      refute_includes error.errors.map { |e| e[:type] }, "unknown"
    end

    def test_validate_false_skips_the_check
      assert_equal({"name" => "A"}, OrdersRequest.process({"name" => "A", "colour" => "red"}, version: "2025-06", validate: false, reject_unknown_keys: true))
    end
  end
end
