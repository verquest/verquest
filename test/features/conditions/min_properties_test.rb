# frozen_string_literal: true

require "test_helper"

module Verquest
  # Tests the min_properties rule, which counts the properties of the condition's scope
  class ConditionsMinPropertiesTest < Minitest::Test
    include ConfigurationTestHelper

    def test_schema
      schema = build_request.to_schema(version: "2025-09")

      expected = {
        "if" => {"minProperties" => 1},
        "then" => {"required" => %w[source template]}
      }

      assert_equal expected, schema.slice("if", "then", "else")
      assert_equal %w[source template description], schema["properties"].keys
      refute schema.key?("required")
    end

    def test_validation_schema
      schema = build_request.to_validation_schema(version: "2025-09")

      assert_equal({"if" => {"minProperties" => 1}, "then" => {"required" => %w[source template]}}, schema.slice("if", "then", "else"))
    end

    def test_validation
      expected = {
        {} => [],
        {"description" => "x"} => [missing(%w[source template])],
        {"source" => "a", "description" => "x"} => [missing(%w[template])],
        {"source" => "a", "template" => "b"} => [],
        {"source" => "a", "template" => "b", "description" => "x"} => []
      }

      assert_equal expected, outcomes(build_request, expected.keys)
    end

    def test_more_than_one_property
      request = build_request { given { min_properties 2 } }
      expected = {
        {} => [],
        {"description" => "x"} => [],
        {"source" => "a", "description" => "x"} => [missing(%w[template])],
        {"source" => "a", "template" => "b"} => []
      }

      assert_equal({"minProperties" => 2}, request.to_schema(version: "2025-09")["if"])
      assert_equal expected, outcomes(request, expected.keys)
    end

    def test_inside_any
      request = build_request do
        given do
          any do
            min_properties 2
            present :description
          end
        end
      end
      expected = {
        {"source" => "a"} => [],
        {"description" => "x"} => [missing(%w[source template])],
        {"source" => "a", "description" => "x"} => [missing(%w[template])]
      }

      assert_equal({"anyOf" => [{"minProperties" => 2}, {"required" => %w[description]}]}, request.to_schema(version: "2025-09")["if"])
      assert_equal expected, outcomes(request, expected.keys)
    end

    # Required unless the body is empty or only has a draft description
    def test_inside_none
      request = build_request do
        given do
          min_properties 1
          none { equals :description, "draft" }
        end
      end
      expected = {{} => [], {"description" => "draft"} => [], {"description" => "x"} => [missing(%w[source template])]}

      assert_equal({"minProperties" => 1, "not" => {"anyOf" => [{"required" => %w[description], "properties" => {"description" => {"const" => "draft"}}}]}},
        request.to_schema(version: "2025-09")["if"])
      assert_equal expected, outcomes(request, expected.keys)
    end

    def test_none_of_min_properties_limits_the_count
      request = build_request { given { none { min_properties 2 } } }
      expected = {{} => [missing(%w[source template])], {"source" => "a", "template" => "b"} => [], {"source" => "a", "description" => "x"} => []}

      assert_equal({"not" => {"anyOf" => [{"minProperties" => 2}]}}, request.to_schema(version: "2025-09")["if"])
      assert_equal expected, outcomes(request, expected.keys)
    end

    def test_nested_object_counts_its_own_properties
      request = Class.new(Verquest::Base) do
        version "2025-09" do
          field :name, type: :string

          object :address do
            field :line1, type: :string
            field :city, type: :string
            field :country, type: :string

            condition do
              given { min_properties 1 }
              then_apply { present :line1, :country }
            end
          end
        end
      end
      expected = {
        {"name" => "x"} => [],
        {"name" => "x", "address" => {}} => [],
        {"address" => {"city" => "Prague"}} => [missing(%w[line1 country], pointer: "/address")],
        {"address" => {"line1" => "Main St", "country" => "CZ"}} => []
      }

      assert_equal({"if" => {"minProperties" => 1}, "then" => {"required" => %w[line1 country]}}, request.to_schema(version: "2025-09")["properties"]["address"].slice("if", "then"))
      assert_equal expected, outcomes(request, expected.keys)
    end

    def test_inline_collection_items_count_their_own_properties
      request = Class.new(Verquest::Base) do
        version "2025-09" do
          collection :items do
            field :x, type: :string
            field :y, type: :string

            condition do
              given { min_properties 1 }
              then_apply { present :x }
            end
          end
        end
      end
      expected = {{"items" => [{}, {"x" => "1", "y" => "2"}]} => [], {"items" => [{}, {"y" => "2"}]} => [missing(%w[x], pointer: "/items/1")]}

      assert_equal expected, outcomes(request, expected.keys)
    end

    def test_in_a_branch
      request = Class.new(Verquest::Base) do
        version "2025-09" do
          field :kind, type: :string
          field :note, type: :string

          condition do
            given { present :kind }
            then_apply { min_properties 2 }
          end
        end
      end
      expected = {{"kind" => "k"} => [{pointer: "", type: "minProperties"}], {"kind" => "k", "note" => "n"} => [], {} => []}

      assert_equal({"if" => {"required" => %w[kind]}, "then" => {"minProperties" => 2}}, request.to_schema(version: "2025-09").slice("if", "then"))
      assert_equal expected, outcomes(request, expected.keys)
    end

    # json_schemer checks `if` after inserting defaults, so a default would make every payload count it
    def test_a_default_in_the_scope_raises_definition_error
      givens = {
        direct: -> { given { min_properties 1 } },
        any: -> {
          given {
            any {
              min_properties 1
              present :source
            }
          }
        },
        none: -> { given { none { min_properties 2 } } }
      }

      messages = givens.transform_values do |given_block|
        assert_raises(DefinitionError) { build_request(defaults: true, &given_block) }.message
      end

      expected = "Condition 'source_and_template' uses min_properties, but its scope declares defaults for limit. " \
        "Defaults are inserted before conditions are checked, so they would count as sent properties. " \
        "Remove the defaults, or set insert_property_defaults to false."

      assert_equal givens.transform_values { expected }, messages
    end

    def test_a_default_with_insertion_off_is_not_counted
      request = with_configuration(insert_property_defaults: false) { build_request(defaults: true) }
      expected = {{} => [], {"limit" => 5} => [missing(%w[source template])], {"source" => "a", "template" => "b"} => []}

      assert_equal expected, with_configuration(insert_property_defaults: false) { outcomes(request, expected.keys) }
    end

    # Only defaults of the condition's own scope are inserted into the object it counts
    def test_a_default_in_another_scope_is_allowed
      request = Class.new(Verquest::Base) do
        version "2025-09" do
          field :limit, type: :integer, default: 10

          object :address do
            field :line1, type: :string
            field :country, type: :string, default: "CZ"
          end

          object :contact do
            field :email, type: :string

            condition do
              given { min_properties 1 }
              then_apply { field :name, type: :string, required: true }
            end
          end
        end
      end
      expected = {{} => [], {"contact" => {}} => [], {"contact" => {"email" => "a@b.c"}} => [missing(%w[name], pointer: "/contact")]}

      assert_equal expected, outcomes(request, expected.keys)
    end

    def test_a_default_in_a_branch_counts
      error = assert_raises(DefinitionError) do
        Class.new(Verquest::Base) do
          version "2025-09" do
            field :source, type: :string

            condition :paged do
              given { min_properties 1 }
              then_apply { field :limit, type: :integer, default: 10 }
            end
          end
        end
      end

      assert_match "uses min_properties, but its scope declares defaults for limit", error.message
    end

    # Only rules are checked: a raw schema_options condition with minProperties is left to json_schemer
    def test_a_raw_condition_is_not_checked
      request = Class.new(Verquest::Base) do
        version "2025-09" do
          field :source, type: :string
          field :limit, type: :integer, default: 10
          schema_options if: {"minProperties" => 1}, then: {"required" => %w[source]}
        end
      end

      assert_equal({"if" => {"minProperties" => 1}, "then" => {"required" => %w[source]}}, request.to_validation_schema(version: "2025-09").slice("if", "then"))
    end

    # The defaulted body is validated again, so a branch's count is met by the inserted default too
    def test_a_branch_count_with_a_default_raises_definition_error
      branches = {
        then: -> { then_apply { min_properties 2 } },
        else: -> { else_apply { min_properties 1 } }
      }

      messages = branches.transform_values do |branch_block|
        assert_raises(DefinitionError) do
          Class.new(Verquest::Base) do
            version "2025-09" do
              field :kind, type: :string
              field :limit, type: :integer, default: 10

              condition do
                given { present :kind }
                instance_exec(&branch_block)
              end
            end
          end
        end.message
      end

      assert_equal branches.transform_values { "Condition uses min_properties, but its scope declares defaults for limit." }, messages.transform_values { |message| message[/\A.*?limit\./] }
    end

    # Two counts in one block conflict like two `equals` on one property; use the larger one
    def test_two_counts_in_one_block_conflict
      error = assert_raises(ArgumentError) {
        build_request {
          given {
            min_properties 1
            min_properties 2
          }
        }
      }

      assert_equal "Conflicting rules for 'minProperties': 1 and 2", error.message
      assert_equal({"minProperties" => 2}, build_request {
        given {
          min_properties 2
          min_properties 2
        }
      }.to_schema(version: "2025-09")["if"])
    end

    def test_invalid_count_raises_definition_error
      messages = [0, 1.5, "1"].map do |count|
        assert_raises(DefinitionError) { build_request { given { min_properties count } } }.message
      end

      assert_equal ["min_properties needs a positive Integer (got 0)", "min_properties needs a positive Integer (got 1.5)",
        'min_properties needs a positive Integer (got "1")'], messages
    end

    # Conditions raise under OpenAPI 3.0, which ignores if / then / else; minProperties itself is OpenAPI 3.0
    def test_openapi30
      error = assert_raises(ArgumentError) { build_request(:openapi30) }

      assert_equal "Conditions need json_schema_version draft7 or later, or openapi31 (got openapi30)", error.message
      assert_equal({"if" => {"minProperties" => 1}, "not" => {"minProperties" => 1}}, Openapi30.document({"if" => {"minProperties" => 1}, "not" => {"minProperties" => 1}}))
    end

    def test_schema_is_valid_for_supported_dialects
      valid = %i[draft7 draft2019_09 draft2020_12 openapi31].to_h do |dialect|
        request = build_request(dialect)
        [dialect, with_configuration(json_schema_version: dialect) { request.valid_schema?(version: "2025-09") }]
      end

      assert_equal({draft7: true, draft2019_09: true, draft2020_12: true, openapi31: true}, valid)
    end

    # The then's required names are kept, so a lenient request still rejects a partial query
    def test_lenient_query_keeps_the_required_names
      query = build_lenient_query

      error = assert_raises(InvalidParamsError) { lenient_process(query, {"source" => "a", "limit" => "0"}) }

      assert_equal [{pointer: "", type: "required"}], error.errors.map { |detail| detail.slice(:pointer, :type) }
      assert_equal [{"source" => "a", "template" => "b"}, {}], [lenient_process(query, {"source" => "a", "template" => "b", "limit" => "0"}), lenient_process(query, {})]
    end

    # min_properties names no property, so only the then's names are required
    def test_lenient_query_required_property_names
      assert_equal %w[source template], build_lenient_query.resolve("2025-06").required_property_names
    end

    # Like a removed trigger of `present`, removing the only property leaves an empty query, which the condition doesn't apply to
    def test_lenient_query_removing_every_property_skips_the_condition
      assert_empty lenient_process(build_lenient_query, {"limit" => "0"})
    end

    private

    def build_request(dialect = :openapi31, defaults: false, &given_block)
      given_block ||= -> { given { min_properties 1 } }

      with_configuration(json_schema_version: dialect) do
        Class.new(Verquest::Base) do
          version "2025-09" do
            field :source, type: :string
            field :template, type: :string
            field :description, type: :string
            field :limit, type: :integer, default: 10 if defaults

            condition :source_and_template do
              instance_exec(&given_block)
              then_apply { present :source, :template }
            end
          end
        end
      end
    end

    def build_lenient_query
      Class.new(Verquest::Base) do
        location :query

        version "2025-06" do
          field :source, type: :string
          field :template, type: :string
          field :limit, type: :integer, minimum: 1

          condition do
            given { min_properties 1 }
            then_apply { present :source, :template }
          end
        end
      end
    end

    def lenient_process(query, params)
      with_configuration(lenient_through: "2025-06") { query.process(params, version: "2025-06") }
    end

    def missing(names, pointer: "")
      {pointer:, type: "required", missing: names}
    end

    # The validation errors of each payload, with the missing names of a required error
    def outcomes(request, payloads)
      with_configuration(validation_error_handling: :result) do
        payloads.to_h do |params|
          result = request.process(params, version: "2025-09", validate: true)
          errors = result.success? ? [] : result.errors.map { |error| error.slice(:pointer, :type).merge(missing: error.dig(:details, "missing_keys")).compact }
          [params, errors]
        end
      end
    end
  end
end
