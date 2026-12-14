# frozen_string_literal: true

module Lutaml
  module Xsd
    module Validation
      # Lexical value-space helpers shared by the element-side type rule
      # and the attribute-side type validation: numeric/duration/temporal
      # comparison keys, range-facet comparisons, and content-measured
      # lengths (binary counts octets).
      module ValueSpace
        DurationKey = Struct.new(:months, :seconds) do
          include Comparable

          def <=>(other)
            [months, seconds] <=> [other.months, other.seconds]
          end
        end

        # Comparison keys may be Integers, Floats, Durations,
        # DateTimes, or calendar-field ARRAYS — Arrays implement <=>
        # but not the >=/>/<=/< operators, so every comparison goes
        # through the spaceship result. Incomparable keys fail closed
        # (treated as a violation).
        RANGE_FACETS = {
          "min_inclusive" => ->(v, b) { sign_ok?(v, b) { |c| c >= 0 } },
          "min_exclusive" => ->(v, b) { sign_ok?(v, b, &:positive?) },
          "max_inclusive" => ->(v, b) { sign_ok?(v, b) { |c| c <= 0 } },
          "max_exclusive" => ->(v, b) { sign_ok?(v, b, &:negative?) },
        }.freeze

        # The digit layout of an exponent-normalized decimal lexical:
        # [total_digits, fraction_digits]. Leading zeros never count
        # (0.001 → 1), trailing fractional zeros do (200.00 → 5, the
        # XSD canonical reading). nil when the text is not a decimal.
        #
        # @return [Array(Integer, Integer), nil]
        def decimal_digit_layout(value)
          text = value.to_s.strip
          match = text.match(/\A[+-]?(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?\z/)
          return nil unless match
          return nil unless match[1]&.match?(/\d/) || match[2]&.match?(/\d/)

          int_digits = match[1] || ""
          frac_digits = match[2] || ""
          exp = (match[3] || "").to_i
          if exp.positive?
            moved = frac_digits.slice(0, exp) || ""
            int_digits += moved
            frac_digits = frac_digits.slice(exp..) || ""
          elsif exp.negative?
            take = exp.abs
            if int_digits.length <= take
              frac_digits = ("0" * (take - int_digits.length)) +
                int_digits + frac_digits
              int_digits = ""
            else
              moved = int_digits.slice(take..) || ""
              int_digits = int_digits.slice(0, take) || ""
              frac_digits = moved + frac_digits
            end
          end
          # Zero canonicalizes to a single digit (0.000000 is not six);
          # leading zeros never count (1.234e-20 → 4).
          all_digits = int_digits + frac_digits
          total = if all_digits.match?(/\A0*\z/)
                    1
                  else
                    all_digits.sub(/\A0+/, "").count("0-9")
                  end
          [total, frac_digits.length]
        end

        # @api private
        INTEGER_LEXICAL = /\A[+-]?\d+\z/
        DATE_LEXICAL = /\A(-?\d{4,})-(\d{2})-(\d{2})\z/
        TIME_LEXICAL = /\A(\d{2}):(\d{2}):(\d{2}(?:\.\d+)?)\z/
        BASE64_LEXICAL = %r{\A[A-Za-z0-9+/]*={0,2}\z}
        DURATION_LEXICAL =
          /\A-?P(?:(\d+)Y)?(?:(\d+)M)?(?:(\d+)D)?(T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d*)?|\.\d+)S)?)?\z/

        # xsd:integer is unbounded; the fixed-width types carry the
        # XML Schema Part 2 ranges.
        INTEGER_RANGES = {
          "long" => (-(2**63)..((2**63) - 1)),
          "int" => (-(2**31)..((2**31) - 1)),
          "short" => (-(2**15)..((2**15) - 1)),
          "byte" => (-128..127),
          "unsignedLong" => (0..((2**64) - 1)),
          "unsignedInt" => (0..((2**32) - 1)),
          "unsignedShort" => (0..((2**16) - 1)),
          "unsignedByte" => (0..255),
        }.freeze

        INTEGER_SIGNS = {
          "nonPositiveInteger" => ->(n) { n <= 0 },
          "negativeInteger" => lambda(&:negative?),
          "nonNegativeInteger" => ->(n) { n >= 0 },
          "positiveInteger" => lambda(&:positive?),
        }.freeze

        INTEGER_TYPES = (
          ["integer"] + INTEGER_RANGES.keys + INTEGER_SIGNS.keys
        ).freeze

        # Whitespace is collapsed for these types, so every string is a
        # valid lexical form.
        COLLAPSED_STRING_TYPES = %w[string normalizedString token].freeze

        BUILTIN_PREFIXES = %w[xs xsd].freeze

        # The built-in type hierarchy (XSD 1.0 §4.1.2, Figure 4-1 +
        # §3.14.6): each local name maps to its ANCESTOR builtins.
        # A builtin xsi:type override is validly derived from a
        # declared type only when the declared name is the override
        # itself or one of its ancestors (§3.3.4 clause 2.2).
        BUILTIN_ANCESTORS = {
          "anyType" => [].freeze,
          "anySimpleType" => %w[anyType].freeze,
          "precisionDecimal" => %w[anySimpleType anyType].freeze,
          "string" => %w[anySimpleType anyType].freeze,
          "normalizedString" => %w[string anySimpleType anyType].freeze,
          "token" => %w[normalizedString string anySimpleType anyType].freeze,
          "language" => %w[token normalizedString string anySimpleType anyType].freeze,
          "Name" => %w[token normalizedString string anySimpleType anyType].freeze,
          "NCName" => %w[Name token normalizedString string anySimpleType anyType].freeze,
          "ID" => %w[NCName Name token normalizedString string anySimpleType anyType].freeze,
          "IDREF" => %w[NCName Name token normalizedString string anySimpleType anyType].freeze,
          "NMTOKEN" => %w[token normalizedString string anySimpleType anyType].freeze,
          "IDREFS" => %w[IDREF NCName Name token normalizedString string anySimpleType anyType].freeze,
          "ENTITY" => %w[NCName Name token normalizedString string anySimpleType anyType].freeze,
          "ENTITIES" => %w[ENTITY NCName Name token normalizedString string anySimpleType anyType].freeze,
          "NMTOKENS" => %w[NMTOKEN token normalizedString string anySimpleType anyType].freeze,
          "decimal" => %w[anySimpleType anyType].freeze,
          "integer" => %w[decimal anySimpleType anyType].freeze,
          "long" => %w[integer decimal anySimpleType anyType].freeze,
          "int" => %w[long integer decimal anySimpleType anyType].freeze,
          "short" => %w[int long integer decimal anySimpleType anyType].freeze,
          "byte" => %w[short int long integer decimal anySimpleType anyType].freeze,
          "nonNegativeInteger" => %w[integer decimal anySimpleType anyType].freeze,
          "positiveInteger" => %w[nonNegativeInteger integer decimal anySimpleType anyType].freeze,
          "unsignedLong" => %w[nonNegativeInteger integer decimal anySimpleType anyType].freeze,
          "unsignedInt" => %w[unsignedLong nonNegativeInteger integer decimal anySimpleType anyType].freeze,
          "unsignedShort" => %w[unsignedInt unsignedLong nonNegativeInteger integer decimal anySimpleType anyType].freeze,
          "unsignedByte" => %w[unsignedShort unsignedInt unsignedLong nonNegativeInteger integer decimal anySimpleType anyType].freeze,
          "nonPositiveInteger" => %w[integer decimal anySimpleType anyType].freeze,
          "negativeInteger" => %w[nonPositiveInteger integer decimal anySimpleType anyType].freeze,
          "float" => %w[anySimpleType anyType].freeze,
          "double" => %w[anySimpleType anyType].freeze,
          "duration" => %w[anySimpleType anyType].freeze,
          "yearMonthDuration" => %w[duration anySimpleType anyType].freeze,
          "dayTimeDuration" => %w[duration anySimpleType anyType].freeze,
          "dateTime" => %w[anySimpleType anyType].freeze,
          "dateTimeStamp" => %w[dateTime anySimpleType anyType].freeze,
          "time" => %w[anySimpleType anyType].freeze,
          "date" => %w[anySimpleType anyType].freeze,
          "gYear" => %w[anySimpleType anyType].freeze,
          "gYearMonth" => %w[anySimpleType anyType].freeze,
          "gMonth" => %w[anySimpleType anyType].freeze,
          "gMonthDay" => %w[anySimpleType anyType].freeze,
          "gDay" => %w[anySimpleType anyType].freeze,
          "boolean" => %w[anySimpleType anyType].freeze,
          "base64Binary" => %w[anySimpleType anyType].freeze,
          "hexBinary" => %w[anySimpleType anyType].freeze,
          "anyURI" => %w[anySimpleType anyType].freeze,
          "QName" => %w[anySimpleType anyType].freeze,
          "NOTATION" => %w[QName anySimpleType anyType].freeze,
        }.freeze

        # The VALUE-SPACE key of a lexical under a union member
        # builtin — nil when the member does not accept the lexical.
        # A union maps a lexical through its FIRST accepting member
        # (§4.1.7), so 'true' and '1' are both boolean-true (stE050)
        # and token collapse equates trailing blanks (stE065/066).
        #
        # @param local [String] builtin member local name
        # @param value [String] the lexical
        # @return [Object, nil] a comparable value, or nil
        def self.union_member_value_key(local, value)
          text = value.to_s
          case local
          when "boolean"
            b = text.strip
            return nil unless b.match?(/\A(?:true|false|1|0)\z/)

            %w[true 1].include?(b)
          when *INTEGER_TYPES
            return nil unless integer_valid?(local, text)

            Integer(text.strip)
          when "float", "double"
            return nil unless text.strip.match?(
              /\A(?:[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?|INF|-INF|NaN)\z/,
            )

            f = Float(text.strip)
            f.nan? ? "nan" : f
          when "decimal"
            return nil unless text.strip.match?(
              /\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)\z/,
            )

            require "bigdecimal"
            BigDecimal(text.strip)
          when "string"
            text
          when "normalizedString"
            text.gsub(/[\t\n\r]/, " ")
          when *COLLAPSED_STRING_TYPES, "language", "Name", "NCName",
            "ID", "IDREF", "NMTOKEN", "anyURI"
            text.strip.split(/\s+/).join(" ")
          when *LIST_BASES
            # NMTOKENS/IDREFS/ENTITIES are whitespace lists of their
            # item tokens — the value is the ordered item sequence.
            text.strip.split(/\s+/)
          when "QName", "NOTATION"
            # Keyed by the prefix:local form — prefix-to-namespace
            # binding equivalence is out of reach here (highlighted).
            return nil unless qname_valid?(text)

            text.strip
          when "gYear", "gYearMonth", "gMonth", "gMonthDay", "gDay"
            return nil unless calendar_lexical_valid?(local, text)

            calendar_key(text)
          when "date", "dateTime", "dateTimeStamp", "time"
            return nil unless lexical_answer(local, text) == true

            temporal_key(text)
          when "duration"
            return nil unless duration_valid?(text)

            duration_key(text)
          when "hexBinary"
            return nil unless text.match?(/\A(?:[0-9a-fA-F]{2})*\z/)

            text.upcase
          when "base64Binary"
            return nil unless base64_valid?(text)

            text
          end
        end

        # Whether a builtin override local is validly derived from the
        # declared local: identity or the declared name sits in the
        # override's builtin ancestry. TRI-STATE: nil when the override
        # is not a builtin local at all (the caller falls through to
        # schema-type resolution). No `?` suffix — rubocop -A rewrites
        # nil-returning predicate guards to false and breaks the
        # contract.
        #
        # @param declared [String] declared type local name
        # @param override [String] override builtin local name
        # @return [Boolean, nil]
        def self.builtin_derivation_cover(declared, override)
          ancestors = BUILTIN_ANCESTORS[override.to_s]
          return nil unless ancestors

          declared.to_s == override.to_s ||
            ancestors.include?(declared.to_s)
        end

        # xsd:length counts list ITEMS for list types, not characters.
        LIST_BASES = %w[IDREFS ENTITIES NMTOKENS].freeze

        # QName lexicals: NCName or NCName:NCName, with `xmlns` reserved
        # as a prefix. Namespace binding validity is not checked here.
        NCNAME_LEXICAL = /\A[\p{L}_][\p{L}\p{Nd}._-]*\z/

        # gMonthDay admits Feb 29 (no year is known).
        DAYS_IN_MONTH = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30,
                         31].freeze

        class << self
          # @api private
          def sign_ok?(value, bound)
            cmp = value <=> bound
            !cmp.nil? && yield(cmp)
          end
        end

        module_function

        # Own answer for a built-in lexical check: true/false when the
        # value space is decidable here, nil to defer to the engine.
        # The engine's lexical table is lax for the calendar, duration
        # and binary types and over-strict for unbounded integers and
        # whitespace-collapsed strings, so the rule engine answers
        # first and only asks the engine for types it cannot decide.
        #
        # @param type_name [String] type reference, any prefix spelling
        # @param value [String, nil] the lexical value
        # @return [Boolean, nil]
        def lexical_answer(type_name, value)
          prefix, local = type_name.to_s.split(":", 2)
          # An unprefixed builtin name is a builtin reference: IBM-style
          # schemas bind the default xmlns to the XSD namespace, so
          # restriction bases and union members carry no prefix
          # (d3_3_4v17 memberTypes="precisionDecimal string").
          if local.nil? && BUILTIN_ANCESTORS.key?(prefix)
            local = prefix
            prefix = BUILTIN_PREFIXES.first
          end
          return nil unless local && BUILTIN_PREFIXES.include?(prefix)

          case local
          when *COLLAPSED_STRING_TYPES
            true
          when *INTEGER_TYPES
            integer_valid?(local, value)
          when "decimal"
            xsd_collapse(value).match?(/\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)\z/)
          when "date"
            date_valid?(value)
          when "dateTime"
            date_time_valid?(value)
          when "dateTimeStamp"
            # XSD 1.1 §3.4.28: the timezone is REQUIRED (ii01's
            # "2004-02-01T00:00:00.999" is not a dateTimeStamp).
            has_timezone?(value) && date_time_valid?(value)
          when "time"
            time_valid?(value)
          when "gYear", "gYearMonth", "gMonth", "gMonthDay", "gDay"
            calendar_lexical_valid?(local, value)
          when "duration"
            duration_valid?(value)
          when "yearMonthDuration"
            # XSD 1.1 §3.4.26: months only (P12Y34M13D carries days).
            match = value.to_s.strip.match(/\A-?P(?:(\d+)Y)?(?:(\d+)M)?\z/)
            !(match.nil? || (match[1].nil? && match[2].nil?))
          when "dayTimeDuration"
            # XSD 1.1 §3.4.27: days/time only, at least one component
            # (P45M carries months; bare PT is empty).
            match = value.to_s.strip.match(
              /\A-?P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(?:\d+(?:\.\d*)?|\.\d+)S)?)?\z/,
            )
            return false unless match

            !(match[1].nil? && match[2].nil? && match[3].nil? &&
              match[4].nil?)
          when "precisionDecimal"
            precision_decimal_valid?(value)
          when "error"
            # xs:error (XSD 1.1 §3.2.3): the type with an EMPTY value
            # space — no lexical is a valid value (vc014: y="" against
            # type xs:error is a type violation).
            false
          when "base64Binary"
            base64_valid?(value)
          when "QName"
            qname_valid?(value)
          when "boolean"
            boolean_valid?(value)
          when "ID", "IDREF", "NCName", "ENTITY"
            # Token-derived: the value space is the whitespace-
            # collapsed form (s3_3_4v05: " asd " is the ID 'asd').
            ncname_valid?(xsd_collapse(value))
          when "Name"
            name_valid?(xsd_collapse(value))
          when "NMTOKEN"
            nmtoken_valid?(xsd_collapse(value))
          when "language"
            language_valid?(value)
          when *LIST_BASES
            tokens = xsd_split(value)
            !tokens.empty? && tokens.all? do |token|
              if local == "NMTOKENS"
                nmtoken_valid?(token)
              else
                ncname_valid?(token)
              end
            end
          end
        end

        # NCName lexical pieces (Namespaces in XML): a Name with no
        # colon. ID, IDREF and ENTITY value spaces are NCNames.
        NAME_START = /[A-Za-z_\u{C0}-\u{D7FF}\u{F900}-\u{FFFD}\u{10000}-\u{EFFFF}]/
        NAME_START_WITH_COLON = /[A-Za-z_:\u{C0}-\u{D7FF}\u{F900}-\u{FFFD}\u{10000}-\u{EFFFF}]/
        NAME_CHAR = /[A-Za-z0-9_.\-\u{B7}\u{C0}-\u{D7FF}\u{F900}-\u{FFFD}\u{10000}-\u{EFFFF}]/
        NAME_CHAR_WITH_COLON = /[A-Za-z0-9_.\-:\u{B7}\u{C0}-\u{D7FF}\u{F900}-\u{FFFD}\u{10000}-\u{EFFFF}]/

        # Characters inside the broad À-￿ range that are NEVER XML
        # NameChars in any XML version: the multiply/divide signs, the
        # space/line/paragraph separators, and the BOM (xv009.n03:
        # "ABC&#x2028;DEF" is ONE invalid NMTOKEN, not two valid ones).
        NAME_EXCLUDED = /[\u00D7\u00F7\u2000-\u200F\u2028-\u202F\u205F\u3000\uFEFF]/

        # XSD whitespace is the XML S production STRICTLY — #x20, #x9,
        # #xD, #xA. Ruby's \s additionally admits #xB, #xC, #x85 and
        # the Unicode line/paragraph separators, so a list tokenized
        # on \s splits where XSD sees ONE token: "ABC&#xc;DEF" and
        # "ABC&#x2028;DEF" are single invalid NMTOKENs under XML 1.1
        # (xv009.n01/n03), not two valid ones.
        XSD_WHITESPACE = /[ \t\r\n]/
        XSD_WHITESPACE_RUN = /[ \t\r\n]+/

        # collapse: XSD runs become one space, leading/trailing
        # XSD space removed — other whitespace characters are VALUE
        # characters and survive.
        #
        # @return [String]
        def xsd_collapse(value)
          value.to_s.gsub(XSD_WHITESPACE_RUN, " ").delete_prefix(" ").delete_suffix(" ")
        end

        # List itemization on XSD whitespace only.
        #
        # @return [Array<String>]
        def xsd_split(value)
          value.to_s.split(XSD_WHITESPACE_RUN, -1).reject(&:empty?)
        end

        # @return [Boolean]
        def ncname_valid?(value)
          name_lexical?(value, NAME_START, NAME_CHAR)
        end

        # Name: the XML Name production — colons are NameChars AND
        # valid name-START characters (XML 1.0 §2.3: Name ::= (Letter
        # | '_' | ':') NameChar*), so ':foo' and ':::' are legal
        # xs:Name values (Name009_2120, xml11Support d3_4_6).
        #
        # @return [Boolean]
        def name_valid?(value)
          name_lexical?(value, NAME_START_WITH_COLON, NAME_CHAR_WITH_COLON)
        end

        # The shared NCName/Name shape: a start character, then only
        # NameChars — none on the never-admitted list.
        #
        # @return [Boolean]
        def name_lexical?(value, start_klass, char_klass)
          text = value.to_s
          return false if text.empty?
          return false unless start_klass.match?(text[0])

          text.chars.all? do |ch|
            char_klass.match?(ch) && !NAME_EXCLUDED.match?(ch)
          end
        end

        # NMTOKEN (XSD 1.0 §3.3.6): any mix of name characters — may
        # start with a digit and carry colons, unlike NCName.
        #
        # @return [Boolean]
        def nmtoken_valid?(value)
          text = value.to_s
          !text.empty? &&
            text.chars.all? do |ch|
              NAME_CHAR_WITH_COLON.match?(ch) &&
                !NAME_EXCLUDED.match?(ch)
            end
        end

        # boolean (XSD 1.0 §3.2.2): true, false, 0, 1 — nothing else.
        #
        # @return [Boolean]
        def boolean_valid?(value)
          value.to_s.strip.match?(/\A(?:true|false|0|1)\z/)
        end

        # language (XSD 1.0 §3.3.7): RFC 3066 / BCP 47 shapes —
        # permissive on subtag lengths (the suite's zh-Hant family).
        #
        # @return [Boolean]
        def language_valid?(value)
          value.to_s.strip.match?(/\A[A-Za-z]{1,8}(?:-[A-Za-z0-9]{1,8})*\z/)
        end

        # precisionDecimal (XSD 1.1 §3.3.4): the decimal lexicals plus
        # the special values INF, -INF and NaN (sign-optional).
        #
        # @return [Boolean]
        def precision_decimal_valid?(value)
          text = value.to_s.strip
          return true if text.match?(/\A[-+]?(INF|NaN)\z/)

          text.match?(/\A[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?\z/)
        end

        # Arbitrary-precision key for precisionDecimal comparisons:
        # Float rounds -4.999999999999999999999 to exactly -5.0, which
        # minExclusive='-5' wrongly rejects (pdecimal003). NaN has no
        # key (incomparable — range facets never hold).
        #
        # @return [BigDecimal, nil]
        def big_decimal_key(value)
          require "bigdecimal"
          text = value.to_s.strip
          if text.match?(/\A\+?INF\z/)
            return BigDecimal("Infinity")
          elsif text == "-INF"
            return BigDecimal("-Infinity")
          end

          BigDecimal(text)
        rescue ArgumentError, TypeError
          nil
        end

        def integer_valid?(local, value)
          text = value.to_s.strip
          return false unless text.match?(INTEGER_LEXICAL)

          number = text.to_i
          if (sign = INTEGER_SIGNS[local])
            sign.call(number)
          elsif (range = INTEGER_RANGES[local])
            range.cover?(number)
          else
            true
          end
        end

        def date_valid?(value)
          match = strip_timezone(value).match(DATE_LEXICAL)
          return false unless match

          date_fields_valid?(match[1].to_i, match[2].to_i, match[3].to_i)
        end

        def date_time_valid?(value)
          date_part, time_part, extra = strip_timezone(value).split("T", 3)
          return false unless date_part && time_part && extra.nil?

          match = date_part.match(DATE_LEXICAL)
          return false unless match

          date_fields_valid?(match[1].to_i, match[2].to_i, match[3].to_i) &&
            time_valid?(time_part)
        end

        def time_valid?(value)
          match = strip_timezone(value).match(TIME_LEXICAL)
          return false unless match

          hour = match[1].to_i
          minute = match[2].to_i
          second = match[3].to_i
          return false unless hour.between?(0, 24) &&
            minute.between?(0, 59) && second.between?(0, 59)
          return false if hour == 24 && (minute.positive? || second.positive?)

          true
        end

        def calendar_lexical_valid?(local, value)
          text = strip_timezone(value)
          case local
          when "gYear"
            text.match?(/\A-?\d{4,}\z/)
          when "gYearMonth"
            match = text.match(/\A(-?\d{4,})-(\d{2})\z/)
            !match.nil? && match[2].to_i.between?(1, 12)
          when "gMonth"
            # Both the post-erratum `--MM` and the original XSD 1.0
            # `--MM--` spellings appear in the suite.
            match = text.match(/\A--(\d{2})(?:--)?\z/)
            !match.nil? && match[1].to_i.between?(1, 12)
          when "gMonthDay"
            match = text.match(/\A--(\d{2})-(\d{2})\z/)
            return false unless match

            month = match[1].to_i
            day = match[2].to_i
            month.between?(1, 12) && day.between?(1, DAYS_IN_MONTH[month - 1])
          when "gDay"
            match = text.match(/\A---(\d{2})\z/)
            !match.nil? && match[1].to_i.between?(1, 31)
          end
        end

        def base64_valid?(value)
          cleaned = value.to_s.gsub(XSD_WHITESPACE, "")
          return true if cleaned.empty?

          (cleaned.length % 4).zero? && cleaned.match?(BASE64_LEXICAL)
        end

        # A duration needs at least one component, and a `T` designator
        # must introduce at least one time component (`P1Y2MT` is not a
        # lexical duration).
        def duration_valid?(value)
          match = value.to_s.strip.match(DURATION_LEXICAL)
          return false unless match

          date_part = match[1] || match[2] || match[3]
          time_part = match[5] || match[6] || match[7]
          return false if date_part.nil? && time_part.nil?
          return false if match[4] && time_part.nil?

          true
        end

        # The `xmlns` prefix is reserved, so a QName using it is never
        # valid; everything else must be NCName[:NCName]. Namespace
        # binding validity needs the instance context, which this layer
        # does not hold.
        def qname_valid?(value)
          text = value.to_s.strip
          prefix, local = text.split(":", 2)
          local ||= prefix
          return false if prefix == "xmlns"
          return false if local.nil? || local.empty?

          prefix.match?(NCNAME_LEXICAL) && local.match?(NCNAME_LEXICAL)
        end

        def date_fields_valid?(year, month, day)
          return false unless month.between?(1, 12) && day.between?(1, 31)

          require "date"
          Date.valid_date?(year, month, day)
        rescue StandardError
          true
        end

        def strip_timezone(value)
          value.to_s.strip.sub(/\s/, "").delete_suffix("Z")
            .sub(/[+-]\d{2}:\d{2}\z/, "")
        end

        # Range comparisons run in the lexical space of the base type:
        # numeric types compare numerically, durations order by
        # (months, seconds) per XSD 1.0 Appendix E, and the date/time
        # family compares temporally. Derived types whose base is not
        # a built-in name are not range-checked here.
        def range_domain(base)
          case base.to_s.split(":").last
          when "duration" then :duration
          when "date", "dateTime", "dateTimeStamp", "time", "gYear",
               "gYearMonth", "gMonth", "gMonthDay", "gDay"
            :temporal
          end
        end

        def facet_key(value, domain)
          case domain
          when :duration then duration_key(value)
          when :temporal then temporal_key(value)
          else numeric_key(value)
          end
        end

        def numeric_key(value)
          text = value.to_s.strip
          # The XSD float/double infinity spellings are one value each
          # (INF ≡ +INF ≡ Infinity); Ruby's Float() does not parse them.
          return Float::INFINITY if text.match?(/\A\+?(INF|Infinity)\z/i)
          return -Float::INFINITY if text.match?(/\A-(INF|Infinity)\z/i)

          Integer(text, 10)
        rescue ArgumentError, TypeError
          Float(text, exception: false)
        end

        # XSD 1.0 Appendix E ordering: durations order by total months,
        # then by total seconds (days count as 24 hours).
        def duration_key(value)
          match = value.to_s.match(
            /\A(-)?P(?:(\d+)Y)?(?:(\d+)M)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?((?:\d+(?:\.\d*)?|\.\d+)S)?)?\z/,
          )
          return nil unless match
          return nil unless match[2] || match[3] || match[4] ||
            match[5] || match[6] || match[7]

          sign = match[1] ? -1 : 1
          months = sign * ((match[2].to_i * 12) + match[3].to_i)
          seconds = sign * ((match[4].to_i * 86_400) +
            (match[5].to_i * 3600) + (match[6].to_i * 60) +
            match[7].to_f)
          DurationKey.new(months, seconds)
        end

        # Calendar-derived types order by their fields; each XSD
        # lexical form maps to a comparable numeric tuple. A lexical
        # carrying a timezone orders by INSTANT (XSD 1.1 §3.3.10:
        # 2000-12-12+11:00 is later than 2000-12-12+13:00 — d3_3_10v01;
        # gDay anchors the fragment on the spec's 1972 reference year).
        # Naive forms keep the stripped calendar tuple.
        def temporal_key(value)
          text = value.to_s.strip
          return instant_key(text) if has_timezone?(text)

          stripped = strip_timezone(text)
          calendar_key(stripped) || begin
            require "date"
            DateTime.parse(text)
          end
        rescue StandardError
          nil
        end

        # Whether the lexical carries an XSD timezone (two-digit offsets
        # only — "-5:00" is an invalid timezone, not one to normalize).
        #
        # @return [Boolean]
        def has_timezone?(value)
          value.to_s.strip.match?(/(?:[+-]\d{2}:\d{2}|Z)\z/)
        end

        # @return [DateTime, nil]
        def instant_key(text)
          stripped = strip_timezone(text)
          offset = text[/([+-]\d{2}:\d{2}|Z)\z/, 1]
          require "date"
          if (date_part = stripped.match(DATE_LEXICAL))
            return DateTime.new(date_part[1].to_i, date_part[2].to_i,
                                date_part[3].to_i, 0, 0, 0,
                                tz_offset(offset))
          end
          if (year_month = stripped.match(/\A(-?\d{4,})-(\d{2})\z/))
            return DateTime.new(year_month[1].to_i, year_month[2].to_i, 1,
                                0, 0, 0, tz_offset(offset))
          end
          if (day = stripped.match(/\A---(\d{2})\z/))
            return DateTime.new(1972, 12, day[1].to_i, 0, 0, 0,
                                tz_offset(offset))
          end
          if (month_day = stripped.match(/\A--(\d{2})-(\d{2})\z/))
            return DateTime.new(1972, month_day[1].to_i, month_day[2].to_i,
                                0, 0, 0, tz_offset(offset))
          end
          if (month = stripped.match(/\A--(\d{2})(?:--)?\z/))
            return DateTime.new(1972, month[1].to_i, 1, 0, 0, 0,
                                tz_offset(offset))
          end
          if (year = stripped.match(/\A(-?\d{4,})\z/))
            return DateTime.new(year[1].to_i, 1, 1, 0, 0, 0,
                                tz_offset(offset))
          end

          DateTime.parse(text)
        rescue StandardError
          nil
        end

        # @return [Rational]
        def tz_offset(token)
          return 0 if token.nil? || token == "Z"

          sign = token.start_with?("-") ? -1 : 1
          hours, minutes = token[1..].split(":").map(&:to_i)
          Rational(sign * ((hours * 60) + minutes), 1440)
        end

        # The scale of a precisionDecimal lexical (XSD 1.1 §3.3.4):
        # fractional digits minus the exponent (-63.123E-1 → 3 - (-1)
        # = 4; -63.12345E1 → 5 - 1 = 4; -63e-4 → 0 - (-4) = 4). Special
        # values INF/-INF/NaN have no scale (nil).
        #
        # @return [Integer, nil]
        def precision_decimal_scale(value)
          text = value.to_s.strip
          match = text.match(/\A[+-]?(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?\z/)
          return nil unless match
          return nil unless match[1]&.match?(/\d/) || match[2]&.match?(/\d/)

          (match[2] || "").length - (match[3] || "").to_i
        end

        # @return [Array<Integer>, nil] the calendar fields of an XSD
        #   lexical form, or nil when the text is not one
        def calendar_key(text)
          year_month = text.match(/\A(-?\d{4,})-(\d{2})\z/)
          return [year_month[1].to_i, year_month[2].to_i] if year_month

          g_month_day = text.match(/\A--(\d{2})-(\d{2})\z/)
          return [g_month_day[1].to_i, g_month_day[2].to_i] if g_month_day

          g_day = text.match(/\A---(\d{2})\z/)
          return [g_day[1].to_i] if g_day

          # Both the post-erratum `--MM` and the original `--MM--`
          # spellings are in the suite.
          g_month = text.match(/\A--(\d{2})(?:--)?\z/)
          return [g_month[1].to_i] if g_month

          year = text.match(/\A(-?\d{4,})\z/)
          return [year[1].to_i] if year

          nil
        end

        # Length units follow the base type: binary types measure octets,
        # list types count items — including named types whose chain
        # reaches a list (stG002: maxLength on a restriction of a list
        # of integers counts entries).
        def measured_length(value, restriction, repository: nil,
                            base_local: nil)
          base = base_local || restriction.base.to_s.split(":").last
          text = value.to_s
          case base
          when "hexBinary"
            text.length / 2
          when "base64Binary"
            cleaned = text.gsub(XSD_WHITESPACE, "")
            (cleaned.length * 3 / 4) - cleaned.count("=")
          when *LIST_BASES
            text.split(/\s+/).reject(&:empty?).length
          else
            if repository && list_derived?(base, repository)
              text.split(/\s+/).reject(&:empty?).length
            else
              text.length
            end
          end
        end

        # @return [Boolean]
        def list_derived?(local, repository, depth = 0)
          return false if depth > 8

          type = repository.resolve_named_type(local)
          return false unless
            type.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)

          if type.list
            true
          elsif type.restriction
            list_derived?(
              type.restriction.base.to_s.split(":").last, repository,
              depth + 1
            )
          else
            false
          end
        end
      end
    end
  end
end
