# frozen_string_literal: true

require "yaml"
require "date"

module Lutaml
  module Xsd
    # Safe YAML loading for package metadata and configuration files.
    # Only plain data plus the small allowlist metadata/model use is
    # permitted; arbitrary Ruby object tags are rejected.
    module SafeYaml
      PERMITTED_CLASSES = [Time, Date, Symbol].freeze

      module_function

      # @param path [String]
      # @return [Object]
      def load_file(path)
        load(File.read(path))
      end

      # @param content [String]
      # @return [Object]
      def load(content)
        YAML.safe_load(content, permitted_classes: PERMITTED_CLASSES,
                                aliases: true)
      rescue ArgumentError
        # Psych 3 positional keyword compatibility
        YAML.safe_load(content, PERMITTED_CLASSES, [], true)
      end
    end
  end
end
