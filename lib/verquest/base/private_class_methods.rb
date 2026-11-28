# frozen_string_literal: true

module Verquest
  # Private class methods for Verquest::Base
  #
  # This module contains internal class methods used by the versioning system
  # that are not intended for direct use by client code.
  #
  # @api private
  module Base::PrivateClassMethods
    # Property methods a filter can declare its property with
    FILTER_PROPERTY_METHODS = %i[field array enum].freeze

    # Resolves the version to use, either from the provided version,
    # configuration's current_version, or raises an error if none is available
    #
    # @param version [String, nil] The specific version to resolve
    # @return [Verquest::Version] The resolved version object
    # @raise [ArgumentError] If no version is provided and no current_version is configured
    # @raise [Verquest::VersionNotFoundError] If no version matches, or supported_versions leaves the version out
    # @raise [Verquest::DefinitionError] If supported_versions max sorts before every declared version
    def resolve(version)
      version = requested_version(version)
      check_supported_version!(version)
      versions.resolve(version)
    end

    # Returns the range declared with supported_versions on this class or its closest superclass
    #
    # @return [Verquest::SupportedVersions, nil] The range, or nil when the request serves every declared version
    def supported_version_range
      return @supported_versions if defined?(@supported_versions)

      superclass.supported_version_range if superclass.respond_to?(:supported_version_range)
    end

    private

    # Returns the version a request asks for: the given one or the configuration's current_version
    #
    # @param version [String, nil] The specific version
    # @return [String] The requested version
    # @raise [ArgumentError] If no version is provided and no current_version is configured
    def requested_version(version)
      return version unless version.nil?
      raise ArgumentError, "Version must be provided or set by Verquest.configuration.current_version" unless Verquest.configuration.current_version

      instance_exec(&Verquest.configuration.current_version)
    end

    # Returns whether a request corrects values instead of rejecting them
    #
    # @param version [String] The requested version, before resolving
    # @param lenient [Boolean, nil] An explicit choice, or nil to compare the version with lenient_through
    # @return [Boolean]
    def lenient_request?(version, lenient)
      return lenient unless lenient.nil?

      through = Verquest.configuration.lenient_through
      !through.nil? && SupportedVersions.at_or_before?(version, through)
    end

    # Validates params; a lenient request removes the declared root properties that fail, other than
    # filters and required ones, and validates again
    #
    # @param params [Hash] The coerced params
    # @param version [Verquest::Version] The resolved version
    # @param lenient [Boolean] Whether the request is lenient
    # @return [Array(Hash, Array<Hash>, Array<String>)] The params, their validation errors and the removed property names
    def validated_params(params, version, lenient:)
      errors = version.validate_params(params:)
      return [params, errors, []] unless lenient && errors.any?

      invalid = invalid_property_names(errors, params, version)
      return [params, errors, []] if invalid.empty?

      params = params.except(*invalid)
      [params, version.validate_params(params:), invalid]
    end

    # Replaces the coercion's corrections of removed properties with an :invalid one each
    #
    # @param corrections [Array<Verquest::Correction>] The coercion's corrections
    # @param invalid [Array<String>] The removed property names
    # @param sent [Hash] The params as sent, for the corrections' `from`
    # @return [Array<Verquest::Correction>] The corrections
    def with_invalid_corrections(corrections, invalid, sent)
      corrections.reject { |correction| invalid.include?(correction.name) } +
        invalid.map { |name| Correction.for(name, rule: :invalid, from: sent[name], to: nil) }
    end

    # Removing a required property would only replace its error with "missing required properties"
    #
    # @return [Array<String>] The declared root properties with a validation error, other than filters and required ones
    def invalid_property_names(errors, params, version)
      removable = version.all_properties.keys - version.filters.keys - version.required_property_names

      errors.filter_map { |error| Correction.root_name(error[:pointer]) }.uniq.select do |name|
        params.key?(name) && removable.include?(name)
      end
    end

    # @return [Verquest::Version, Verquest::Properties::Object] The current scope being defined
    attr_reader :current_scope

    # @return [Hash] Default options for property definitions
    # Default options used when using teh with_options method.
    attr_reader :default_options

    # Returns the versions container, initializing it if needed
    #
    # @return [Verquest::Versions] The versions container
    def versions
      @versions ||= Versions.new
    end

    # Limits the versions this request serves
    #
    # Resolving a version outside the range raises {Verquest::VersionNotFoundError}. Subclasses
    # inherit the range; calling it without arguments removes an inherited one.
    #
    # @example
    #   supported_versions min: "2025-09", max: "2026-03"
    #
    # @param min [String, nil] The first supported version (inclusive), defaults to the first declared version
    # @param max [String, nil] The last supported version (inclusive), defaults to no upper bound
    # @return [void]
    # @raise [Verquest::DefinitionError] If min sorts after max, or a version is already defined
    def supported_versions(min: nil, max: nil)
      raise DefinitionError, "supported_versions must be set before the first version" if current_scope

      @supported_versions = (min.nil? && max.nil?) ? nil : SupportedVersions.new(min:, max:)
    end

    # Raises unless supported_versions covers the requested version (declared blocks may lie outside it)
    #
    # @param version [String] The requested version
    # @return [void]
    # @raise [Verquest::VersionNotFoundError] If the version is outside the range
    # @raise [Verquest::DefinitionError] If max sorts before every declared version
    def check_supported_version!(version)
      range = supported_version_range
      return unless range

      declared = versions.names
      range.check!(declared, name || inspect)
      return if declared.empty? || range.covers?(version.to_s)

      raise VersionNotFoundError, "Version '#{version}' is outside supported_versions (#{range}) of #{name || inspect}"
    end

    # Copies the hashes and arrays in params, so inserting defaults leaves the caller's params alone
    #
    # @param value [Object] The params or a value inside them
    # @return [Object] A copy of hashes and arrays, other values as they are
    def copy_params(value)
      case value
      when Hash then value.transform_values { |item| copy_params(item) }
      when Array then value.map { |item| copy_params(item) }
      else value
      end
    end

    # Defines a new version with optional inheritance from another version
    #
    # The version is prepared once the block finishes. When the block or preparing
    # raises, or the block exits early with throw, break or return, the version is removed (a version it replaced is put back) and the
    # current scope restored, so no half-defined version is left, and the error
    # is raised as it is, not replaced by one from preparing unfinished declarations.
    #
    # @param name [String] The name/identifier of the version
    # @param inherit [Boolean, String] Whether to inherit from current scope or specific version name
    # @param exclude_properties [Array<Symbol>] Properties to exclude when inheriting
    # @yield Block defining the version's structure and properties
    # @return [void]
    def version(name, inherit: true, exclude_properties: [], &block)
      version = Version.new(name:, location:)
      source = inherit.is_a?(String) ? versions.resolve(inherit) : (@current_scope if inherit)
      replaced = versions.find(version.name)
      scope = [@current_scope, @defining_version, @default_options]
      versions.add(version)
      defined = false

      begin
        define_version(version, source:, exclude_properties:, &block)
        defined = true
      ensure
        # Also on throw, break or return, which raise nothing
        unless defined
          versions.remove(version, replaced:)
          @current_scope, @defining_version, @default_options = scope
        end
      end
    end

    # Copies the inherited declarations, runs the version block and prepares the version
    #
    # @param version [Verquest::Version] The version being defined
    # @param source [Verquest::Version, nil] The version to inherit from, resolved before the new one was added
    # @param exclude_properties [Array<Symbol>] Properties to exclude when inheriting
    # @yield Block defining the version's structure and properties
    # @return [void]
    def define_version(version, source:, exclude_properties:, &block)
      version.copy_from(source, exclude_properties:) if source

      @default_options = {}
      @current_scope = version
      @defining_version = version

      instance_exec(&block)
      version.description ||= versions.description
      version.schema_options = versions.schema_options.merge(version.schema_options).transform_keys(&:to_s)
      version.prepare
    end

    # Sets the description for the current version scope or globally
    #
    # @param text [String] The description text
    # @return [void]
    # @raise [RuntimeError] If called outside of a version scope
    def description(text)
      if current_scope.nil?
        versions.description = text
      elsif current_scope.is_a?(Version)
        current_scope.description = text
      else
        raise "Description can only be set within a version scope or globally"
      end
    end

    # Sets additional schema options for the current version scope or globally
    #
    # @param schema_options [Hash] The schema options to set
    # @return [void]
    # @raise [RuntimeError] If called outside of a version scope
    def schema_options(**schema_options)
      camelize(schema_options)

      if current_scope.nil?
        versions.schema_options.merge!(schema_options)
      elsif current_scope.is_a?(Version)
        current_scope.schema_options.merge!(schema_options)
      else
        raise "Additional properties can only be set within a version scope or globally"
      end
    end

    # Executes the given block with the specified options, temporarily overriding
    # the default options for the duration of the block
    #
    # @param options [Hash] The options to set during the block execution
    # @yield Block to be executed with the temporary options
    # @return [void]
    # @raise [Verquest::DefinitionError] If options include case_insensitive
    def with_options(**options, &block)
      raise DefinitionError, "case_insensitive can't be set with with_options, set it on each property" if options.key?(:case_insensitive)

      camelize(options)

      original_options = default_options
      @default_options = options.except(:map)

      instance_exec(&block)
    ensure
      @default_options = original_options
    end

    # Defines a new field for the current version scope
    #
    # @param name [Symbol] The name of the field
    # @param type [Symbol] The data type of the field
    # @param map [String, nil] An optional mapping to another field
    # @param required [Boolean, Array<Symbol>] Whether the field is required
    # @param nullable [Boolean] Whether the field can be null
    # @param schema_options [Hash] Additional schema options for the field
    # @param parameter_examples [Hash, nil] Named OpenAPI Example Objects for the query parameter (query requests only)
    # @param case_insensitive [Boolean, nil] Whether a query value matches the enum case-insensitively (query and path requests only)
    # @return [void]
    def field(name, type: nil, map: nil, required: nil, nullable: nil, parameter_examples: nil, case_insensitive: nil, **schema_options)
      camelize(schema_options)

      type = default_options.fetch(:type, type)
      required = default_options.fetch(:required, false) if required.nil?
      nullable = default_options.fetch(:nullable, false) if nullable.nil?
      schema_options = default_options.except(:type, :required, :nullable).merge(schema_options)

      field = Properties::Field.new(name:, type:, map:, required:, nullable:, **schema_options)
      add_property(field, parameter_examples, case_insensitive)
    end

    # Defines a new enum property for the current version scope
    #
    # @param name [Symbol] The name of the enum
    # @param values [Array] The possible values for the enum
    # @param map [String, nil] An optional mapping to another property
    # @param required [Boolean, Array<Symbol>] Whether the enum is required
    # @param nullable [Boolean] Whether the enum can be null
    # @param schema_options [Hash] Additional schema options for the enum
    # @param parameter_examples [Hash, nil] Named OpenAPI Example Objects for the query parameter (query requests only)
    # @param case_insensitive [Boolean, nil] Whether a query value matches the enum case-insensitively (query and path requests only)
    # @return [void]
    def enum(name, values:, map: nil, required: nil, nullable: nil, parameter_examples: nil, case_insensitive: nil, **schema_options)
      camelize(schema_options)

      required = default_options.fetch(:required, false) if required.nil?
      nullable = default_options.fetch(:nullable, false) if nullable.nil?
      schema_options = default_options.except(:type, :required, :nullable).merge(schema_options)

      enum_property = Properties::Enum.new(name:, values:, map:, required:, nullable:, **schema_options)
      add_property(enum_property, parameter_examples, case_insensitive)
    end

    # Defines a new constant property for the current version scope
    #
    # @param name [Symbol] The name of the constant
    # @param value [Object] The value of the constant
    # @param map [String, nil] An optional mapping to another constant
    # @param required [Boolean, Array<Symbol>] Whether the constant is required
    # @param nullable [Boolean] Whether the constant can be null
    # @param schema_options [Hash] Additional schema options for the constant
    # @param parameter_examples [Hash, nil] Named OpenAPI Example Objects for the query parameter (query requests only)
    # @param case_insensitive [Boolean, nil] Not supported (a constant has no enum); `true` raises Verquest::DefinitionError
    # @return [void]
    def const(name, value:, map: nil, required: nil, nullable: nil, parameter_examples: nil, case_insensitive: nil, **schema_options)
      camelize(schema_options)
      required = default_options.fetch(:required, false) if required.nil?
      nullable = default_options.fetch(:nullable, false) if nullable.nil?

      const = Properties::Const.new(name:, value:, map:, required:, nullable:, **schema_options)
      add_property(const, parameter_examples, case_insensitive)
    end

    # Defines a new object for the current version scope
    #
    # @param name [Symbol] The name of the object
    # @param map [String, nil] An optional mapping to another object
    # @param required [Boolean, Array<Symbol>] Whether the object is required
    # @param nullable [Boolean] Whether the object can be null
    # @param schema_options [Hash] Additional schema options for the object
    # @param parameter_examples [Hash, nil] Named OpenAPI Example Objects for the query parameter (query requests only)
    # @param case_insensitive [Boolean, nil] Not supported (an object has no enum); `true` raises Verquest::DefinitionError
    # @yield Block executed in the context of the new object definition
    # @return [void]
    def object(name, map: nil, required: nil, nullable: nil, parameter_examples: nil, case_insensitive: nil, **schema_options, &block)
      unless block_given?
        raise ArgumentError, "a block must be given to define the object"
      end

      camelize(schema_options)
      required = default_options.fetch(:required, false) if required.nil?
      nullable = default_options.fetch(:nullable, false) if nullable.nil?
      schema_options = default_options.except(:type, :required, :nullable).merge(schema_options)

      object = Properties::Object.new(name:, map:, required:, nullable:, **schema_options)
      add_property(object, parameter_examples, case_insensitive)

      if block_given?
        previous_scope = current_scope
        @current_scope = object

        instance_exec(&block)
      end
    ensure
      @current_scope = previous_scope if block_given?
    end

    # Defines a new collection for the current version scope
    #
    # @param name [Symbol] The name of the collection
    # @param item [Class, nil] The item type in the collection
    # @param required [Boolean, Array<Symbol>] Whether the collection is required
    # @param nullable [Boolean] Whether the collection can be null
    # @param map [String, nil] An optional mapping to another collection
    # @param schema_options [Hash] Additional schema options for the collection
    # @param case_insensitive [Boolean, nil] Not supported (a collection has no enum); `true` raises Verquest::DefinitionError
    # @yield Block executed in the context of the new collection definition
    # @return [void]
    # @raise [ArgumentError] without item: or a block, or when item does not respond to to_ref
    def collection(name, item: nil, required: nil, nullable: nil, map: nil, case_insensitive: nil, **schema_options, &block)
      if item.nil? && !block_given?
        raise ArgumentError, "item must be provided or a block must be given to define the collection"
      elsif !item.nil? && !item.respond_to?(:to_ref)
        raise ArgumentError, "item must be a Verquest::Base subclass or respond to to_ref and to_validation_schema"
      end

      camelize(schema_options)
      required = default_options.fetch(:required, false) if required.nil?
      nullable = default_options.fetch(:nullable, false) if nullable.nil?
      schema_options = default_options.except(:required, :nullable).merge(schema_options)

      collection = Properties::Collection.new(name:, item:, required:, nullable:, map:, **schema_options)
      add_property(collection, nil, case_insensitive)

      if block_given?
        previous_scope = current_scope
        @current_scope = collection

        instance_exec(&block)
      end
    ensure
      @current_scope = previous_scope if block_given?
    end

    # Defines a new reference for the current version scope
    #
    # @param name [Symbol] The name of the reference
    # @param from [Verquest::Base] The source of the reference
    # @param property [Symbol, nil] An optional specific property to reference
    # @param map [String, nil] An optional mapping to another reference
    # @param required [Boolean, Array<Symbol>] Whether the reference is required
    # @param nullable [Boolean] Whether this reference can be null
    # @param parameter_examples [Hash, nil] Named OpenAPI Example Objects for the query parameter (query requests only)
    # @return [void]
    def reference(name, from:, property: nil, map: nil, required: nil, nullable: nil, parameter_examples: nil)
      required = default_options.fetch(:required, false) if required.nil?
      nullable = default_options.fetch(:nullable, false) if nullable.nil?

      reference = Properties::Reference.new(name:, from:, property:, map:, required:, nullable:)
      add_property(reference, parameter_examples)
    end

    # Defines a new array property for the current version scope
    #
    # @param name [Symbol] The name of the array property
    # @param type [Symbol] The data type of the array elements
    # @param required [Boolean, Array<Symbol>] Whether the array property is required
    # @param nullable [Boolean] Whether this array can be null
    # @param map [String, nil] An optional mapping to another array property
    # @param explode [Boolean, nil] In query requests, whether items are sent as repeated keys (true) or comma-separated (false); nil uses the configuration
    # @param item_schema_options [Hash] Additional JSON schema options for the array items (merged with custom type options)
    # @param schema_options [Hash] Additional schema options for the array property
    # @param parameter_examples [Hash, nil] Named OpenAPI Example Objects for the query parameter (query requests only)
    # @param case_insensitive [Boolean, nil] Whether a query item matches the items' enum case-insensitively (query and path requests only)
    # @return [void]
    def array(name, type:, required: nil, nullable: nil, map: nil, explode: nil, parameter_examples: nil, case_insensitive: nil, item_schema_options: {}, **schema_options)
      camelize(schema_options)

      type = default_options.fetch(:type, type)
      required = default_options.fetch(:required, false) if required.nil?
      nullable = default_options.fetch(:nullable, false) if nullable.nil?
      schema_options = default_options.except(:type, :required, :nullable).merge(schema_options)

      array = Properties::Array.new(name:, type:, required:, nullable:, map:, explode:, item_schema_options:, **schema_options)
      add_property(array, parameter_examples, case_insensitive)
    end

    # Defines a property and the block that filters by its processed value
    #
    # The property is declared with `field`, `array` or `enum` (`as:`), with the other options. The
    # block is stored, not run: {PublicClassMethods#apply_filters} calls it later, and `self` inside it
    # is the request class, so the class's private class methods are available. Filters are inherited,
    # excluded and replaced with their properties.
    #
    # @example
    #   filter :status, as: :array, type: :string, explode: false do |target, value|
    #     target.where(status: value)
    #   end
    #
    # @param name [Symbol] The name of the property
    # @param as [Symbol] `:field` (default), `:array` or `:enum`
    # @param options [Hash] Options for the property method
    # @yieldparam target [Object] What is being filtered, as returned by the previous filter
    # @yieldparam value [Object] The property's processed value, never nil or empty
    # @yieldreturn [Object] The filtered target
    # @return [void]
    # @raise [Verquest::DefinitionError] Without a block, with another `as:`, with `map:`, or outside a version's root
    def filter(name, as: :field, **options, &block)
      label = "Filter '#{name}' in version '#{@defining_version&.name}'"
      raise DefinitionError, "#{label} needs a block that filters the target" unless block
      raise DefinitionError, "#{label} can't be declared as: #{as.inspect}, only as :field, :array or :enum" unless FILTER_PROPERTY_METHODS.include?(as)
      raise DefinitionError, "#{label} can't use map:, apply_filters reads the value by its name" if options.key?(:map)
      raise DefinitionError, "#{label} must be declared at the root of the version, outside object, collection, one_of and conditions" unless current_scope.is_a?(Version)

      send(as, name, **options)
      current_scope.add_filter(name, block)
    end

    # Defines a oneOf property for polymorphic schemas
    #
    # Creates a JSON Schema oneOf structure where exactly one of the defined
    # schemas must match. When used at the root level (without a name), it creates
    # a "combination schema" where the entire request body matches one of the options.
    #
    # @param name [Symbol, nil] The property name, or nil for root-level oneOf
    # @param discriminator [Symbol, nil] The property used to discriminate between schemas
    # @param required [Boolean, Array<Symbol>, nil] Whether this property is required
    # @param nullable [Boolean] Whether this property can be null
    # @param map [String, nil] An optional mapping to another property
    # @param schema_options [Hash] Additional schema options for a named oneOf property: annotations, like a description,
    #   a default and x- extensions. Only annotations without examples come from the with_options defaults
    #   (see Verquest::Properties::OneOf::DEFAULT_ANNOTATION_KEYWORDS), and the variants of a named oneOf
    #   don't take the with_options annotations
    # @yield Block defining the schema options using reference declarations
    # @return [void]
    # @raise [Verquest::DefinitionError] If schema options are given without a name, or aren't annotations,
    #   a default or x- extensions (see Verquest::Properties::OneOf.schema_option?)
    def one_of(name: nil, discriminator: nil, required: nil, nullable: nil, map: nil, **schema_options, &block)
      previous_scope = current_scope
      previous_options = default_options
      camelize(schema_options)
      required = default_options.fetch(:required, false) if required.nil?
      nullable = default_options.fetch(:nullable, false) if nullable.nil?
      schema_options = one_of_schema_options(name, schema_options)

      one_of = Properties::OneOf.new(name:, discriminator:, required:, nullable:, map:, **schema_options)
      current_scope.add(one_of)

      if block_given?
        @current_scope = one_of
        # A named oneOf holds the with_options annotations it takes, so its variants don't repeat them
        @default_options = default_options.except(*Properties::OneOf::DEFAULT_ANNOTATION_OPTIONS) if name

        instance_exec(&block)
      end
    ensure
      if block_given?
        @current_scope = previous_scope
        @default_options = previous_options
      end
    end

    # Schema options of a oneOf, with the annotation defaults of with_options for a named one
    #
    # A named oneOf takes only annotations without examples from the with_options
    # defaults, and Verquest::Properties::OneOf checks the options it's given.
    # An unnamed oneOf stands for its scope and has no property schema to hold
    # options, so it ignores the defaults and rejects its own options.
    #
    # @param name [Symbol, nil] The oneOf property name
    # @param schema_options [Hash] The camelized schema options given to the oneOf
    # @return [Hash] The schema options for the oneOf property
    # @raise [Verquest::DefinitionError] If schema options are given without a name
    def one_of_schema_options(name, schema_options)
      return default_options.slice(*Properties::OneOf::DEFAULT_ANNOTATION_OPTIONS).merge(schema_options) if name
      return schema_options if schema_options.empty?

      alternative = current_scope.is_a?(Version) ? "describe the version" : "put the options on the enclosing property"
      raise DefinitionError, "An unnamed one_of in version '#{@defining_version&.name}' can't take schema options " \
        "(#{schema_options.keys.join(", ")}), give it a name: or #{alternative}"
    end

    # Removes the root keys that only another version declares, with an error for each
    #
    # @param params [Hash] The params being processed
    # @param version [Verquest::Version] The resolved version
    # @return [Array(Hash, Array<Hash>)] The params without those keys, and one error per key
    def without_other_version_keys(params, version)
      other_names = versions.property_names - version.root_property_names
      found = params.keys.select { |key| other_names.include?(key.to_s) }
      return [params, []] if found.empty?

      errors = found.map { |key| root_key_error(key.to_s, "other_version", "`#{key}` isn't available in version #{version.name}") }
      [params.except(*found), errors]
    end

    # Removes the root keys the version doesn't accept, with an error for each
    #
    # A key is accepted when it's a declared String key, or when the schema accepts it
    # (additionalProperties isn't false, or it matches patternProperties). Keys only another
    # version declares stay unknown here; with reject_other_version_keys,
    # {#without_other_version_keys} removes and reports them before this runs.
    #
    # @param params [Hash] The params being processed
    # @param version [Verquest::Version] The resolved version
    # @param remove_accepted [Boolean] Whether to also remove undeclared keys the schema accepts, as remove_extra_root_keys does
    # @return [Array(Hash, Array<Hash>)] The params without the removed keys, and one error per unknown key
    def without_unknown_keys(params, version, remove_accepted:)
      undeclared = params.keys.reject { |key| key.is_a?(String) && version.declares_root_key?(key) }
      return [params, []] if undeclared.empty?

      unknown = undeclared.reject { |key| key.is_a?(String) && version.accepts_root_key?(key) }
      [params.except(*(remove_accepted ? undeclared : unknown)), unknown.map { |key| unknown_key_error(key, version) }]
    end

    # The error for a root key the version doesn't accept
    #
    # @param key [String, Symbol, Object] The unknown key
    # @param version [Verquest::Version] The resolved version
    # @return [Hash] The error, in the format of validation errors
    def unknown_key_error(key, version)
      accepted = version.root_property_names
      name = key.to_s
      message = if !key.is_a?(String) && accepted.include?(name)
        "`#{name}` isn't a String key; process reads String keys only"
      else
        "`#{name}` isn't a parameter of version #{version.name}. #{accepted.empty? ? "It accepts none." : "It accepts: #{accepted.join(", ")}."}"
      end

      root_key_error(name, "unknown", message, {accepted:})
    end

    # Builds the validation error of a root key
    #
    # @param name [String] The root key
    # @param type [String] The error type
    # @param message [String] The error message
    # @param details [Hash, nil] The error details
    # @return [Hash] The error, with an escaped JSON pointer
    def root_key_error(name, type, message, details = nil)
      {pointer: Correction.pointer([name]), type:, message:, details:}
    end

    # Reports failed params according to the validation_error_handling setting
    #
    # @param errors [Array<Hash>] The errors
    # @return [Verquest::Result] A failure, when validation_error_handling is :result
    # @raise [Verquest::InvalidParamsError] When validation_error_handling is :raise
    def validation_failure(errors)
      case Verquest.configuration.validation_error_handling
      when :raise
        raise InvalidParamsError.new("Validation failed", errors:)
      when :result
        Result.failure(errors)
      end
    end

    # Maps valid params according to the validation_error_handling setting
    #
    # @param params [Hash] The validated params
    # @param version [Verquest::Version] The resolved version
    # @return [Verquest::Result, Hash] A Result when validation_error_handling is :result, the mapped params otherwise
    # @raise [Verquest::MappingError] When mapping fails and validation_error_handling is :raise
    def mapped_result(params, version)
      mapped_params = version.map_params(params)

      case Verquest.configuration.validation_error_handling
      when :raise
        mapped_params
      when :result
        Result.success(mapped_params)
      end
    rescue MappingError => e
      case Verquest.configuration.validation_error_handling
      when :raise
        raise
      when :result
        Result.failure([{message: e.message, type: "mapping_error"}])
      end
    end

    # Adds a property to the current scope
    #
    # @param property [Verquest::Properties::Base] The property to add
    # @param parameter_examples [Hash, nil] Named OpenAPI Example Objects for the query parameter
    # @param case_insensitive [Boolean, nil] Whether a query value matches the enum case-insensitively
    # @return [void]
    # @raise [Verquest::DefinitionError] If case_insensitive isn't true, false or nil, or is set in a body request
    def add_property(property, parameter_examples, case_insensitive = nil)
      label = "Property '#{property.name}' in version '#{@defining_version&.name}'"
      unless [true, false, nil].include?(case_insensitive)
        raise DefinitionError, "#{label} has case_insensitive: #{case_insensitive.inspect}, which must be true, false or nil"
      end
      raise DefinitionError, "#{label} is case_insensitive, which only query and path parameters support" if case_insensitive && location == :body

      property.parameter_examples = parameter_examples
      property.case_insensitive = case_insensitive
      current_scope.add(property)
    end

    # Excludes specified properties from the current scope by removing them
    # from the version's property set
    #
    # @param names [Array<Symbol>] The names of the properties to exclude
    # @return [void]
    def exclude_properties(*names)
      names.each do |name|
        current_scope.remove(name)
      end
    end
  end
end
