# frozen_string_literal: true

require "test_helper"

module Verquest
  module Conditions
    class RulesTest < Minitest::Test
      def test_present
        rule = Rules::Present.new(%i[a b])

        assert_equal %w[a b], rule.property_names
        assert_equal({"required" => %w[a b]}, rule.to_schema(in_given: false))
        assert_equal({"required" => %w[a b]}, rule.to_schema(in_given: true))
      end

      def test_absent
        rule = Rules::Absent.new(%i[a b])

        assert_equal %w[a b], rule.property_names
        assert_equal({"properties" => {"a" => false, "b" => false}}, rule.to_schema(in_given: false))
        assert_equal({"properties" => {"a" => false, "b" => false}}, rule.to_schema(in_given: true))
      end

      def test_rules_need_a_name
        errors = [Rules::Present, Rules::Absent].map { |rule| assert_raises(ArgumentError) { rule.new([]) }.message }

        assert_equal ["Name at least one property"] * 2, errors
      end

      def test_equals
        rule = Rules::Equals.new(:kind, "company")

        assert_equal %w[kind], rule.property_names
        assert_equal({"properties" => {"kind" => {"const" => "company"}}}, rule.to_schema(in_given: false))
        assert_equal({"required" => %w[kind], "properties" => {"kind" => {"const" => "company"}}}, rule.to_schema(in_given: true))
      end

      def test_value_in
        rule = Rules::ValueIn.new(:kind, %w[a b])

        assert_equal %w[kind], rule.property_names
        assert_equal({"properties" => {"kind" => {"enum" => %w[a b]}}}, rule.to_schema(in_given: false))
        assert_equal({"required" => %w[kind], "properties" => {"kind" => {"enum" => %w[a b]}}}, rule.to_schema(in_given: true))
      end

      def test_satisfies
        rule = Rules::Satisfies.new(:age, {minimum: 18, exclusiveMaximum: 100})

        assert_equal %w[age], rule.property_names
        assert_equal({"properties" => {"age" => {"minimum" => 18, "exclusiveMaximum" => 100}}}, rule.to_schema(in_given: false))
        assert_equal({"required" => %w[age], "properties" => {"age" => {"minimum" => 18, "exclusiveMaximum" => 100}}}, rule.to_schema(in_given: true))
      end

      def test_min_properties
        rule = Rules::MinProperties.new(2)

        assert_empty rule.property_names
        assert_equal({"minProperties" => 2}, rule.to_schema(in_given: false))
        assert_equal({"minProperties" => 2}, rule.to_schema(in_given: true))
      end

      def test_min_properties_needs_a_positive_integer
        errors = [0, -1, 1.5, "1", nil, true].map { |count| assert_raises(DefinitionError) { Rules::MinProperties.new(count) }.message }

        expected = %w[0 -1 1.5 "1" nil true].map { |count| "min_properties needs a positive Integer (got #{count})" }

        assert_equal expected, errors
      end

      # holds_in? and fails_in? read only what decides the count for every payload of the variant
      def test_min_properties_in_variants
        rule = Rules::MinProperties.new(2)
        variants = {
          two_required: {"required" => %w[a b]},
          one_required: {"required" => %w[a]},
          min_properties: {"minProperties" => 3},
          max_properties: {"maxProperties" => 1},
          one_allowed: {"properties" => {"a" => {}, "b" => false}, "additionalProperties" => false},
          two_allowed: {"properties" => {"a" => {}, "b" => {}}, "additionalProperties" => false},
          one_allowed_with_patterns: {"properties" => {"a" => {}}, "patternProperties" => {"^x" => {}}, "additionalProperties" => false},
          open: {"properties" => {"a" => {}}}
        }

        holds = variants.select { |_, variant| rule.holds_in?(variant) }.keys
        fails = variants.select { |_, variant| rule.fails_in?(variant) }.keys

        assert_equal %i[two_required min_properties], holds
        assert_equal %i[max_properties one_allowed], fails
      end
    end
  end
end
