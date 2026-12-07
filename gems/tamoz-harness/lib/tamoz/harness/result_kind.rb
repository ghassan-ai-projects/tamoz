# frozen_string_literal: true

require 'json_schemer'

module Tamoz
  module Harness
    # An operator-declared result a read-only turn may end with: its name, when to return one, and the JSON Schema
    # its document must meet. The schema is held to a subset every OpenAI-compatible tool endpoint accepts.
    class ResultKind
      NAME = /\A(?!summary\z)[a-z][a-z0-9_]{0,31}\z/
      MAX_DESCRIPTION = 2000
      TYPES = %w[object array string number integer boolean].freeze
      NUMBERS = %w[minimum maximum minItems maxItems maxLength].freeze
      KEYWORDS = (%w[type properties required items enum description additionalProperties] + NUMBERS).freeze
      DIGEST_DOMAIN = "tamoz.harness.result_schema.v1\n"
      MAX_ERRORS = 5

      attr_reader :name, :description, :schema, :schema_digest

      def initialize(name:, description:, schema:)
        check_declaration!(name, description, schema)
        @name = name
        @description = description.strip
        @schema = Tamoz::Core.deep_freeze(schema)
        @schema_digest = Tamoz::Core.digest(DIGEST_DOMAIN, schema)
        @validator = JSONSchemer.schema(schema)
        freeze
      end

      def tool_name = "return_#{name}"

      def tool
        parameters = { 'type' => 'object', 'additionalProperties' => false, 'required' => ['summary', name],
                       'properties' => { 'summary' => PromptPack.report_tool.parameters.dig('properties', 'summary'),
                                         name => schema } }
        ContextEngine::ToolSchema.new(name: tool_name, description:, parameters:)
      end

      # The summary and the document of an accepted call; a refusal names what is wrong, for the model to fix.
      def parse(arguments)
        raise ReportError, 'the result must be an object' unless arguments.is_a?(Hash)

        summary = arguments['summary']
        raise ReportError, 'summary must be a non-empty string' unless summary.is_a?(String) && !summary.strip.empty?

        document = arguments[name]
        errors = @validator.validate(document).first(MAX_ERRORS).map { |error| error.fetch('error') }
        raise ReportError, "#{name} does not match its schema: #{errors.join('; ')}" unless errors.empty?

        [summary, document]
      end

      private

      def check_declaration!(name, description, schema)
        raise Error, "result name must match #{NAME.inspect}" unless NAME.match?(String(name))
        raise Error, "result description must be 1..#{MAX_DESCRIPTION} characters" unless
          description.is_a?(String) && !description.strip.empty? && description.length <= MAX_DESCRIPTION
        raise Error, 'result schema must be an object schema' unless schema.is_a?(Hash) && schema['type'] == 'object'

        subset!(schema, 'schema')
      end

      def subset!(node, at)
        raise Error, "#{at} must be a mapping" unless node.is_a?(Hash)

        unknown = node.keys - KEYWORDS
        raise Error, "#{at} uses unsupported keywords #{unknown.sort.inspect}" unless unknown.empty?

        type!(node, at)
        node.fetch('properties', {}).each { |key, child| subset!(child, "#{at}.properties.#{key}") }
        subset!(node['items'], "#{at}.items") if node.key?('items')
        scalars!(node, at)
      end

      def type!(node, at)
        raise Error, "#{at}.type must be one of #{TYPES.join(', ')}" unless TYPES.include?(node['type'])
        raise Error, "#{at}.properties must be a mapping" unless node.fetch('properties', {}).is_a?(Hash)
      end

      def scalars!(node, at)
        required!(node, at)
        enum!(node, at)
        raise Error, "#{at}.additionalProperties may only be false" if
          node.key?('additionalProperties') && node['additionalProperties'] != false

        NUMBERS.each do |key|
          raise Error, "#{at}.#{key} must be a number" if node.key?(key) && !node[key].is_a?(Numeric)
        end
      end

      def required!(node, at)
        required = node.fetch('required', [])
        raise Error, "#{at}.required must be a list of names" unless required.is_a?(Array) && required.all?(String)
      end

      def enum!(node, at)
        raise Error, "#{at}.enum must be a non-empty list" if node.key?('enum') && !(node['enum'].is_a?(Array) &&
                                                                                    !node['enum'].empty?)
      end
    end
  end
end
