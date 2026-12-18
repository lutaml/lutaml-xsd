# frozen_string_literal: true

module Lutaml
  module Xsd
    module Spa
      # Sanitizes xsdvi-generated SVG before embedding it in the SPA.
      # Strips XML/doctype declarations, scripts, embedded foreign
      # content, event-handler attributes and javascript: URLs.
      module SvgSanitizer
        module_function

        def sanitize(svg_content)
          svg_content
            .gsub(/<\?xml[^?]*\?>\s*/i, "")
            .gsub(/<!DOCTYPE[^>]*>\s*/i, "")
            .gsub(/<title>.*?<\/title>/i, "")
            .gsub(/<script[^>]*>.*?<\/script>/im, "")
            .gsub(
              /<(?:foreignObject|iframe|object|embed)\b[^>]*>.*?<\/(?:foreignObject|iframe|object|embed)>/im,
              "",
            )
            .gsub(/<(?:foreignObject|iframe|object|embed)\b[^>]*\/?>/im, "")
            .gsub(/\son[a-z]+\s*=\s*(?:"[^"]*"|'[^']*')/i, "")
            .gsub(
              /\b(?:href|xlink:href)\s*=\s*(?:"\s*javascript:[^"]*"|'\s*javascript:[^']*')/i,
              "",
            )
            .gsub(/<a[^>]*>(.*?)<\/a>/im, '\1')
        end
      end
    end
  end
end
