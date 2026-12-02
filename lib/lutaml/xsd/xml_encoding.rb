# frozen_string_literal: true

module Lutaml
  module Xsd
    # BOM-sniffing decoder for schema and instance documents: the W3C
    # suite carries UTF-16-encoded files (IBM idIDREF) whose raw bytes
    # crash every XML parse downstream. Strings that are already
    # text-encoded pass through unchanged, so the decode is idempotent
    # at every read boundary.
    module XmlEncoding
      UTF_8_BOM = "\xEF\xBB\xBF"
      UTF_16LE_BOM = "\xFF\xFE"
      UTF_16BE_BOM = "\xFE\xFF"

      module_function

      # @param text [String] raw file bytes or decoded text
      # @return [String] UTF-8 text
      def decode(text)
        return text unless text.is_a?(String)

        head = text.byteslice(0, 2)
        case head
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
      rescue EncodingError
        text
      end
    end
  end
end
