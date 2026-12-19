# frozen_string_literal: true

module Lutaml
  module Xsd
    # BOM-sniffing decoder for schema and instance documents: the W3C
    # suite carries UTF-16-encoded files (IBM idIDREF) whose raw bytes
    # crash every XML parse downstream. Strings that are already
    # text-encoded pass through unchanged, so the decode is idempotent
    # at every read boundary.
    #
    # Internal DTD general entities are expanded as well: the XML
    # parser leaves entity references as placeholder nodes, but the
    # W3C suite's IRI type library builds its patterns from internal
    # entities (TypeLibrary-URI-RFC3986.xsd), so attribute values must
    # carry the replacement text.
    module XmlEncoding
      class EntityExpansionError < Error; end

      MAX_EXPANDED_BYTES = 10 * 1024 * 1024
      MAX_ENTITY_REPLACEMENTS = 1_000_000
      MAX_ENTITY_DECLARATIONS = 10_000
      MAX_EXPANSION_PASSES = 100
      QUOTE_CHARS = ['"', "'"].freeze

      UTF_8_BOM = "\xEF\xBB\xBF"
      UTF_16LE_BOM = "\xFF\xFE"
      UTF_16BE_BOM = "\xFE\xFF"
      INTERNAL_ENTITY_DECL =
        /<!ENTITY\s+([A-Za-z_:][\w.:-]*)\s+(?:"([^"]*)"|'([^']*)')\s*>/m

      module_function

      # @param text [String] raw file bytes or decoded text
      # @return [String] UTF-8 text with internal DTD entities expanded
      def decode(text)
        return text unless text.is_a?(String)

        head = text.byteslice(0, 2)
        result = case head
                 when UTF_16LE_BOM
                   text.force_encoding(Encoding::UTF_16LE)
                     .encode(Encoding::UTF_8)
                 when UTF_16BE_BOM
                   text.force_encoding(Encoding::UTF_16BE)
                     .encode(Encoding::UTF_8)
                 when UTF_8_BOM.byteslice(0, 1)
                   if text.getbyte(0) == UTF_8_BOM.getbyte(0) &&
                       text.getbyte(1) == UTF_8_BOM.getbyte(1) &&
                       text.getbyte(2) == UTF_8_BOM.getbyte(2)
                     text.byteslice(3, text.bytesize - 3)
                       .force_encoding(Encoding::UTF_8)
                   else
                     text
                   end
                 else
                   text
                 end
        expand_internal_entities(result)
      rescue EncodingError
        text
      end

      # Replace `&name;` references for entities declared in a DOCTYPE
      # internal subset and drop the subset declaration: the XML parser
      # does not expand them. Predefined XML entities and character
      # references stay untouched for the parser.
      #
      # @param text [String]
      # @return [String]
      def expand_internal_entities(text, max_bytes: MAX_EXPANDED_BYTES,
max_replacements: MAX_ENTITY_REPLACEMENTS,
max_declarations: MAX_ENTITY_DECLARATIONS,
max_passes: MAX_EXPANSION_PASSES)
        return text unless text.include?("<!ENTITY")

        span = internal_subset_span(text)
        return text unless span

        declarations = {}
        text[span[0]..span[1]].scan(INTERNAL_ENTITY_DECL) do |name, dq, sq|
          declarations[name] ||= dq || sq
        end
        return text if declarations.empty?

        if declarations.size > max_declarations
          raise EntityExpansionError,
                "Entity declarations exceed limit (#{max_declarations})"
        end

        names = declarations.keys.sort_by { |name| -name.length }
        pattern = /&(#{names.map { |name| Regexp.escape(name) }.join('|')});/
        body = text[0...span[2]] + text[(span[3] + 1)..]
        expanded = body
        replacements = 0
        seen = { expanded => true }
        converged = false
        max_passes.times do
          replaced = expanded.gsub(pattern) do
            replacements += 1
            if replacements > max_replacements
              raise EntityExpansionError,
                    "Entity expansion replacements exceed limit " \
                    "(#{max_replacements})"
            end
            declarations[Regexp.last_match(1)]
          end
          if replaced == expanded
            converged = true
            break
          end
          if replaced.bytesize > max_bytes
            raise EntityExpansionError,
                  "Entity expansion exceeds #{max_bytes} bytes"
          end
          if seen[replaced]
            raise EntityExpansionError, "Cyclic internal entity declaration"
          end

          seen[replaced] = true
          expanded = replaced
        end
        unless converged
          raise EntityExpansionError,
                "Entity expansion did not converge in #{max_passes} passes"
        end
        expanded
      end

      # Locate the DOCTYPE internal subset: [subset_start, subset_end,
      # doctype_start, doctype_end].
      #
      # @return [Array<Integer>, nil]
      def internal_subset_span(text)
        start = text.index("<!DOCTYPE")
        return nil unless start

        open_bracket = text.index("[", start)
        return nil unless open_bracket

        index = open_bracket + 1
        depth = 1
        quote = nil
        while index < text.length
          char = text[index]
          if quote
            quote = nil if char == quote
          elsif QUOTE_CHARS.include?(char)
            quote = char
          elsif text[index, 4] == "<!--"
            close = text.index("-->", index + 4)
            return nil unless close

            index = close + 3
            next
          elsif char == "["
            depth += 1
          elsif char == "]"
            depth -= 1
            if depth.zero?
              finish = index + 1
              finish += 1 while finish < text.length &&
                  text[finish] =~ /\s/
              return nil unless text[finish] == ">"

              return [open_bracket + 1, index - 1, start, finish]
            end
          end
          index += 1
        end
        nil
      end
    end
  end
end
