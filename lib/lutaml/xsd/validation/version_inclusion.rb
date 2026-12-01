# frozen_string_literal: true

require "delegate"

module Lutaml
  module Xsd
    module Validation
      # XSD 1.1 §4.2 conditional inclusion at the SCHEMA-DOCUMENT level:
      # a document whose vc:minVersion/vc:maxVersion condition is not
      # satisfied contributes nothing to the schema — itself, its
      # declarations, and its include/import directives (vc006:
      # maxVersion="0.9" leaves the package without the element, so the
      # instance's root is undeclared). Component-level vc:* conditions
      # (typeAvailable/typeUnavailable/facetAvailable/facetUnavailable)
      # are gated on the model mapping those attributes (upstream).
      module VersionInclusion
        # Documents excluded by their own version condition.
        #
        # @param schema [Object] parsed schema document
        # @param version [String, nil] configured schema version
        # @return [Boolean]
        def self.inert?(schema, version)
          return false if version.nil? ||
            version.to_s == ValidationConfiguration::DEFAULT_SCHEMA_VERSION

          current = version.to_f
          min = schema.vc_min_version.to_s
          max = schema.vc_max_version.to_s
          return false unless min.match?(/\S/) || max.match?(/\S/)

          inert = false
          inert ||= min.match?(/\S/) && current < min.to_f
          inert ||= max.match?(/\S/) && current > max.to_f
          inert
        end

        # The repository with inert documents (and their nested
        # includes/imports, which hang off the document) removed.
        #
        # @param repository [Object] the assembled schema repository
        # @param version [String, nil]
        # @return [Object] the repository itself when nothing is inert
        def self.filtered(repository, version)
          schemas = repository.all_schemas
          kept = schemas.reject do |_key, schema|
            inert?(schema, version)
          end
          return repository if kept.size == schemas.size

          FilteredRepository.new(repository, kept)
        end

        # Delegates everything (source_path_for, ownership maps) to the
        # inner repository; only the document set is filtered.
        class FilteredRepository < SimpleDelegator
          def initialize(inner, schemas)
            @filtered_schemas = schemas
            super(inner)
          end

          def all_schemas
            @filtered_schemas
          end
        end
      end
    end
  end
end
