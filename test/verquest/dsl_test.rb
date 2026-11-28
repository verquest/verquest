# frozen_string_literal: true

require "test_helper"

module Verquest
  class DSLTest < Minitest::Test
    include ConfigurationTestHelper

    def test_object_without_block_raises_error
      error = assert_raises(ArgumentError) do
        Class.new(Verquest::Base) do
          version "2025-06" do
            object :test_object
          end
        end
      end

      assert_equal "a block must be given to define the object", error.message
    end

    def test_collection_without_item_and_block_raises_error
      error = assert_raises(ArgumentError) do
        Class.new(Verquest::Base) do
          version "2025-06" do
            collection :test_collection
          end
        end
      end

      assert_equal "item must be provided or a block must be given to define the collection", error.message
    end

    def test_version_inheritance
      # Test standard version inheritance
      test_class = Class.new(Verquest::Base) do
        version "2025-01" do
          field :child_field, type: :string
        end

        version "2025-06" do
          field :new_field, type: :integer
        end
      end

      schema = test_class.to_schema(version: "2025-06")

      # Standard inheritance works - v2025-06 inherits from v2025-01
      assert schema["properties"].key?("child_field")
      assert schema["properties"].key?("new_field")
    end

    def test_version_inherits_the_named_version
      test_class = Class.new(Verquest::Base) do
        version "2025-01" do
          field :first_field, type: :string
        end

        version "2025-06" do
          field :second_field, type: :string
        end

        version "2025-09", inherit: "2025-01" do
          field :third_field, type: :string
        end
      end

      schema = test_class.to_schema(version: "2025-09")

      assert_equal %w[first_field third_field], schema["properties"].keys.sort
    end

    def test_resolve_with_current_version_from_config
      test_class = Class.new(Verquest::Base) do
        version "2025-06" do
          field :test_field, type: :string
        end
      end

      with_configuration(current_version: -> { "2025-06" }) do
        schema = test_class.to_schema

        assert schema["properties"].key?("test_field")
      end
    end

    def test_resolve_without_version_raises_error
      test_class = Class.new(Verquest::Base) do
        version "2025-06" do
          field :test_field, type: :string
        end
      end

      # current_version setter requires a callable, so we use instance_variable_set for nil
      original = Verquest.configuration.current_version
      Verquest.configuration.instance_variable_set(:@current_version, nil)

      error = assert_raises(ArgumentError) do
        test_class.to_schema
      end

      assert_equal "Version must be provided or set by Verquest.configuration.current_version", error.message
    ensure
      Verquest.configuration.instance_variable_set(:@current_version, original)
    end

    def test_version_not_found_error
      test_class = Class.new(Verquest::Base) do
        version "2025-06" do
          field :test_field, type: :string
        end
      end

      error = assert_raises(Verquest::VersionNotFoundError) do
        test_class.to_schema(version: "2020-01") # Version before any defined
      end

      assert_match(/Version .* not found/, error.message)
    end

    def test_validate_schema_returns_errors
      # Create a schema with an invalid structure to test validate_schema
      test_class = Class.new(Verquest::Base) do
        version "2025-06" do
          field :test_field, type: :string
        end
      end

      # A valid schema should return empty errors
      errors = test_class.send(:resolve, "2025-06").validate_schema

      assert_kind_of Array, errors
    end

    def test_validate_schema_class_method
      test_class = Class.new(Verquest::Base) do
        version "2025-06" do
          field :test_field, type: :string
        end
      end

      errors = test_class.validate_schema(version: "2025-06")

      assert_kind_of Array, errors
      assert_empty errors
    end

    def test_exclude_properties_in_version
      test_class = Class.new(Verquest::Base) do
        version "2025-01" do
          field :field_a, type: :string
          field :field_b, type: :string
          field :field_c, type: :string
        end

        version "2025-06" do
          exclude_properties :field_b, :field_c
        end
      end

      schema_v1 = test_class.to_schema(version: "2025-01")
      schema_v2 = test_class.to_schema(version: "2025-06")

      assert_equal %w[field_a field_b field_c], schema_v1["properties"].keys.sort
      assert_equal %w[field_a], schema_v2["properties"].keys
    end

    def test_exclude_properties_raises_for_nonexistent_property
      error = assert_raises(Verquest::PropertyNotFoundError) do
        Class.new(Verquest::Base) do
          version "2025-06" do
            field :field_a, type: :string
            exclude_properties :nonexistent_field
          end
        end
      end

      assert_match(/Property .* is not defined/, error.message)
    end

    # Preparing the unfinished version would raise "needs a given block with at least one rule" instead
    def test_an_error_in_a_version_block_is_not_replaced
      error = assert_raises(ArgumentError) do
        Class.new(Verquest::Base) do
          version "2025-06" do
            field :a, type: :string

            condition do
              given { present }
              then_apply { present :a }
            end
          end
        end
      end

      assert_equal "Name at least one property", error.message
    end

    # The failing version is removed, so the class keeps its versions and the next version inherits from the last one defined
    def test_a_rescued_failing_version_leaves_the_versions_as_before
      request = Class.new(Verquest::Base) do
        version("2025-06") { field :a, type: :string }

        begin
          version("2025-07") {
            field :b, type: :string
            raise ArgumentError, "boom"
          }
        rescue ArgumentError
          nil
        end

        version("2025-08") { field :c, type: :string }
      end

      assert_equal %w[2025-06 2025-08], request.send(:versions).names
      assert_equal %w[a c], request.property_names(version: "2025-08")
    end

    # A failing redefinition puts back the version it replaced
    def test_a_rescued_failing_redefinition_restores_the_version
      request = Class.new(Verquest::Base) do
        version("2025-06") { field :a, type: :string }

        begin
          version("2025-06", inherit: false) { raise ArgumentError, "boom" }
        rescue ArgumentError
          nil
        end
      end

      assert_equal %w[a], request.property_names(version: "2025-06")
    end

    # A block left with throw raises nothing, but the unfinished version is removed all the same
    def test_a_version_left_with_throw_is_removed
      request = Class.new(Verquest::Base) do
        version("2025-06") { field :a, type: :string }

        catch(:skip) {
          version("2025-07") {
            field :b, type: :string
            throw :skip
          }
        }

        version("2025-08") { field :c, type: :string }
      end

      assert_equal %w[2025-06 2025-08], request.send(:versions).names
      assert_equal %w[a c], request.property_names(version: "2025-08")
    end

    # A String inherit is resolved before the new version is added, so it can't resolve to the new, empty version
    def test_inherit_resolves_to_a_version_defined_before
      request = Class.new(Verquest::Base) do
        version("2025-01") { field :a, type: :string }
        version("2025-06", inherit: "2025-12") { field :b, type: :string }
        version("2025-01", inherit: "2025-01") { field :c, type: :string }
      end

      assert_equal [%w[a b], %w[a c]], [request.property_names(version: "2025-06"), request.property_names(version: "2025-01")]
    end
  end
end
