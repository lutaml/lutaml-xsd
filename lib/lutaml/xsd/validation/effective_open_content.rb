# frozen_string_literal: true

module Lutaml
  module Xsd
    module Validation
      # The effective {open content} of a complex type (XSD 1.1
      # §3.4.2.3.3): a mode and the wildcards whose namespace ranges
      # share the open slot. A derived type's own <openContent> unions
      # with the base type's open content inherited through extension.
      class EffectiveOpenContent
        attr_reader :mode, :wildcards

        def initialize(mode, wildcards)
          @mode = mode.to_s.empty? ? "interleave" : mode.to_s
          @wildcards = wildcards.compact
        end

        # First wildcard, for single-wildcard callers.
        def any
          @wildcards.first
        end
      end
    end
  end
end
