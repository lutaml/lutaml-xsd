# frozen_string_literal: true

module Lutaml
  module Xsd
    # Pre-parsing validator for XSD schema documents: XML well-formedness,
    # schema root and namespace, and XSD 1.0/1.1 feature compatibility.
    # Delegates to the lutaml XML stack's SchemaValidator and translates
    # validation failures into Lutaml::Xsd::SchemaValidationError.
    class SchemaValidator
      SUPPORTED_VERSIONS = %w[1.0 1.1].freeze

      attr_reader :version

      def self.detect_version(content)
        validator_class.detect_version(XmlEncoding.decode(content))
      end

      def self.validator_class
        Lutaml::Xml::Schema::Xsd::SchemaValidator
      end

      def initialize(version: "1.0")
        unless SUPPORTED_VERSIONS.include?(version)
          raise ArgumentError,
                "Invalid XSD version: #{version}. Must be '1.0' or '1.1'"
        end

        @version = version
        @delegate = self.class.validator_class.new(version: version)
      end

      def validate(content)
        @delegate.validate(XmlEncoding.decode(content))
      rescue Lutaml::Xml::Schema::Xsd::SchemaValidationError => e
        raise SchemaValidationError, e.message
      end
    end
  end
end
