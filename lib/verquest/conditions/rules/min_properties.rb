# frozen_string_literal: true

module Verquest
  module Conditions
    module Rules
      # Requires the object at the condition's scope to have at least a number of properties
      #
      # The rule names no property, so it counts every property left when the
      # params are validated, including ones a scope with `additionalProperties`
      # accepts. Root keys that `remove_extra_root_keys` drops aren't counted.
      #
      # @example
      #   MinProperties.new(1).to_schema(in_given: true)
      #   # => {"minProperties" => 1}
      class MinProperties
        # Initialize a new MinProperties rule
        #
        # @param count [Integer] The least number of properties
        # @raise [Verquest::DefinitionError] If the count is not a positive Integer
        def initialize(count)
          raise DefinitionError, "min_properties needs a positive Integer (got #{count.inspect})" unless count.is_a?(Integer) && count.positive?

          @count = count
        end

        # Returns the names of the properties the rule uses
        #
        # @return [Array<String>] Always empty, as the rule counts properties instead of naming them
        def property_names
          []
        end

        # Builds the schema fragment for this rule
        #
        # @param in_given [Boolean] Whether the rule is used inside `given` (no effect for this rule)
        # @return [Hash] The schema fragment
        def to_schema(in_given: false)
          {"minProperties" => count}
        end

        # Checks whether every payload of the variant matches this rule
        #
        # @param variant [Hash] The documented oneOf variant
        # @return [Boolean] true when the variant requires at least `count` properties
        def holds_in?(variant)
          variant.fetch("required", []).size >= count || variant.fetch("minProperties", 0) >= count
        end

        # Checks whether no payload of the variant matches this rule
        #
        # @param variant [Hash] The documented oneOf variant
        # @return [Boolean] true when the variant allows fewer than `count` properties
        def fails_in?(variant)
          return true if variant.key?("maxProperties") && variant["maxProperties"] < count
          return false unless variant["additionalProperties"] == false && !variant.key?("patternProperties")

          variant.fetch("properties", {}).keys.count { |name| !VariantShape.forbidden?(variant, name) } < count
        end

        private

        # @!attribute [r] count
        #   @return [Integer] The least number of properties
        attr_reader :count
      end
    end
  end
end
