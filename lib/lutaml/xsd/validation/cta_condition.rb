# frozen_string_literal: true

module Lutaml
  module Xsd
    module Validation
      # Evaluates the XPath condition of an xs:alternative (XSD 1.1
      # §3.13.3) in the CTA data model: an element node carrying only
      # the element's attributes (including inherited ones) and no
      # parent or children, with the schema document's static
      # namespaces. XPath 2.0 forms used by the suite are lowered onto
      # the XPath 1.0 engine or evaluated directly.
      class CtaConditionEvaluator
        XSD_NAMESPACE = EngineContext::XSD_NAMESPACE

        CODPOINT_COLLATION =
          "http://www.w3.org/2005/xpath-functions/collation/codepoint"
        DEFAULT_NS_PREFIX = "__cta_default"
        WORD_OPERATORS = {
          "eq" => "=", "ne" => "!=", "lt" => "<", "le" => "<=",
          "gt" => ">", "ge" => ">="
        }.freeze
        CAST_OPERAND =
          '(?:@[A-Za-z_][\w.:-]*|\([^()]*\)|[A-Za-z_][\w.-]*\([^()]*\))'
        NUMERIC_CAST_TYPES = %w[
          int integer long short byte decimal float double
          nonNegativeInteger positiveInteger negativeInteger
          unsignedInt unsignedLong unsignedShort unsignedByte
        ].join("|")
        BOOLEAN_CAST_OPERAND =
          /(#{CAST_OPERAND})\s+cast\s+as\s+(?:xs|xsd):boolean/
        NUMERIC_CONSTRUCTOR =
          /\b(?:xs|xsd):(?:#{NUMERIC_CAST_TYPES})\(\s*([^()]*)\s*\)/
        NUMERIC_CAST_OPERAND =
          /(#{CAST_OPERAND})\s+cast\s+as\s+(?:xs|xsd):(?:#{NUMERIC_CAST_TYPES})/
        AXIS_NAME_TEST = /\b(self|child|parent|descendant|descendant-or-self|ancestor|ancestor-or-self|following|preceding|following-sibling|preceding-sibling)::([A-Za-z_][\w.-]*)(?![\w.:-])/

        # @param alternative [Lutaml::Xml::Schema::Xsd::Alternative]
        # @param xml_element [XmlElement]
        # @param schema_def [Lutaml::Xml::Schema::Xsd::Element]
        # @param repository [SchemaDefinitionResolver]
        def initialize(alternative, xml_element, schema_def, repository)
          @alternative = alternative
          @xml_element = xml_element
          @schema_def = schema_def
          @repository = repository
          @owner_schema = repository.owner_schema_for(schema_def)
          @namespaces = static_namespaces
          @default_element_ns = default_element_namespace
        end

        # @return [Boolean] whether the alternative's test holds
        def holds?
          expr = strip_comments(@alternative.test.to_s).strip
          return true if expr.empty?

          verdict = evaluate_direct(expr)
          return verdict unless verdict.nil?

          xpath_holds?(lower(expr))
        end

        # The builtin type reference (e.g. "xs:error", "xs:date") when
        # the alternative names a builtin in an XSD-namespace prefix,
        # normalized to the xs prefix; nil otherwise.
        #
        # @param reference [String]
        # @return [String, nil]
        def builtin_type_reference(reference)
          ref = reference.to_s.strip
          return nil unless ref.include?(":")

          prefix, local = ref.split(":", 2)
          return nil if local.to_s.empty?
          return nil unless @namespaces[prefix].to_s == XSD_NAMESPACE

          "xs:#{local}"
        end

        private

        def static_namespaces
          merged = {}
          [
            @owner_schema && namespace_declarations(@owner_schema),
            namespace_declarations(@schema_def),
            namespace_declarations(@alternative),
          ].each do |declarations|
            next unless declarations.is_a?(Hash)

            declarations.each do |prefix, uri|
              merged[prefix] = uri.to_s
            end
          end
          merged
        end

        def namespace_declarations(model)
          model.xmlns_declarations
        rescue StandardError
          nil
        end

        def default_element_namespace
          xdn = @alternative.xpath_default_namespace.to_s.strip
          if xdn.empty? && @owner_schema
            xdn = @owner_schema.xpath_default_namespace.to_s.strip
          end
          case xdn
          when "", "##local"
            nil
          when "##targetNamespace"
            @owner_schema&.target_namespace.to_s
          when "##defaultNamespace"
            @namespaces[nil].to_s
          else
            xdn
          end
        end

        def strip_comments(text)
          text.gsub(/\(:.*?:\)/m, " ")
        end

        def evaluate_direct(expr)
          verdict = qname_comparison(expr)
          return verdict unless verdict.nil?

          verdict = namespace_uri_comparison(expr)
          return verdict unless verdict.nil?

          verdict = ends_with_check(expr)
          return verdict unless verdict.nil?

          verdict = default_collation_check(expr)
          return verdict unless verdict.nil?

          verdict = self_identity(expr)
          return verdict unless verdict.nil?

          verdict = node_name_equality(expr)
          return verdict unless verdict.nil?

          verdict = element_instance_of(expr)
          return verdict unless verdict.nil?

          verdict = attribute_instance_of(expr)
          return verdict unless verdict.nil?

          integer_instance_of(expr)
        end

        # resolve-QName(@kind,.)=xs:QName('xs:decimal')
        def qname_comparison(expr)
          match = expr.match(
            /\A\s*resolve-QName\(\s*(.+?)\s*,\s*(.+?)\s*\)\s*=\s*xs:QName\(\s*(['"])(.*?)\3\s*\)\s*\z/m,
          )
          return nil unless match

          left = evaluate_string(match[1])
          return false if left.nil? || left.empty?

          left_qname = resolve_qname_lexical(left, instance_namespaces)
          right_qname = resolve_qname_lexical(match[4], @namespaces)
          return false unless left_qname && right_qname

          left_qname == right_qname
        end

        # namespace-uri-from-QName(xs:QName('p:ppp')) = 'http://...'
        def namespace_uri_comparison(expr)
          match = expr.match(
            /\A\s*namespace-uri-from-QName\(\s*xs:QName\(\s*(['"])(.*?)\1\s*\)\s*\)\s*(?:=|eq)\s*(['"])(.*?)\3\s*\z/m,
          )
          return nil unless match

          resolved = resolve_qname_lexical(match[2], @namespaces)
          return false unless resolved

          resolved.first == match[4]
        end

        # ends-with(base-uri(.), 'file.xml')
        # ends-with(static-base-uri(), 'schema.xsd')
        def ends_with_check(expr)
          match = expr.match(
            /\A\s*ends-with\(\s*base-uri\(\s*\.\s*\)\s*,\s*(['"])(.*?)\1\s*\)\s*\z/m,
          )
          if match
            base = instance_base_uri
            return false if base.nil?

            return base.to_s.end_with?(match[2])
          end
          match = expr.match(
            /\A\s*ends-with\(\s*static-base-uri\(\s*\)\s*,\s*(['"])(.*?)\1\s*\)\s*\z/m,
          )
          return nil unless match

          base = @repository.source_uri_for(@owner_schema)
          return false if base.nil?

          base.to_s.end_with?(match[2])
        end

        def instance_base_uri
          @xml_element.navigator&.base_uri
        end

        def default_collation_check(expr)
          match = expr.match(
            /\A\s*default-collation\(\)\s*=\s*(['"])(.*?)\1\s*\z/m,
          )
          return nil unless match

          match[2] == CODPOINT_COLLATION
        end

        # self::when is self::t:when
        def self_identity(expr)
          match = expr.match(
            /\A\s*self::([A-Za-z_][\w.:-]*)\s+is\s+self::([A-Za-z_][\w.:-]*)\s*\z/,
          )
          return nil unless match

          name_test_matches?(match[1]) && name_test_matches?(match[2])
        end

        # fn:node-name(.) = node-name(.)
        def node_name_equality(expr)
          match = expr.match(
            /\A\s*(?:fn:)?node-name\(\s*\.\s*\)\s*=\s*(?:fn:)?node-name\(\s*\.\s*\)\s*\z/,
          )
          return nil unless match

          true
        end

        # . instance of element(*, xs:untyped)
        def element_instance_of(expr)
          match = expr.match(
            /\A\s*\.\s+instance\s+of\s+element\(\s*([^,)]+?)\s*(?:,\s*([^)]+?))?\s*\)\s*\z/,
          )
          return nil unless match

          return false unless name_test_matches?(match[1].strip)
          return false unless element_type_annotation_matches?(match[2])

          true
        end

        def element_type_annotation_matches?(type)
          return true if type.nil?

          %w[xs:untyped xs:anyType].include?(type.strip)
        end

        # @type instance of attribute(*, xs:untypedAtomic)
        def attribute_instance_of(expr)
          match = expr.match(
            /\A\s*@([A-Za-z_][\w.:-]*)\s+instance\s+of\s+attribute\(\s*([^,)]*?)\s*(?:,\s*([^)]*?))?\s*\)\s*\z/,
          )
          return nil unless match

          return false unless attribute_type_annotation_matches?(match[3])
          return false unless attribute_value_for_test(match[1])

          true
        end

        def attribute_type_annotation_matches?(type)
          return true if type.nil?

          %w[xs:untypedAtomic xs:anyAtomicType].include?(type.strip)
        end

        # ((2 + position()) instance of xs:integer)
        def integer_instance_of(expr)
          stripped = strip_outer_parens(expr)
          match = stripped.match(
            /\A(.+?)\s+instance\s+of\s+xs:integer\z/m,
          )
          return nil unless match

          operand = strip_outer_parens(match[1])
          normalized = operand.gsub(/position\(\)|last\(\)/, "1")
          normalized.match?(/\A[\d\s()+*-]+\z/)
        end

        def strip_outer_parens(text)
          result = text.strip
          loop do
            break unless result.start_with?("(") && result.end_with?(")")

            depth = 0
            balanced = true
            result.each_char.with_index do |char, index|
              depth += 1 if char == "("
              depth -= 1 if char == ")"
              if depth.zero? && index < result.length - 1
                balanced = false
                break
              end
            end
            break unless balanced && depth.zero?

            result = result[1..-2].strip
          end
          result
        end

        def name_test_matches?(test)
          if test == "*"
            true
          elsif test.include?(":")
            prefix, local = test.split(":", 2)
            return false if local.nil? || @namespaces[prefix].nil?

            local == @xml_element.name &&
              @namespaces[prefix].to_s == @xml_element.namespace_uri.to_s
          else
            test == @xml_element.name &&
              @default_element_ns.to_s == @xml_element.namespace_uri.to_s
          end
        end

        def attribute_value_for_test(test)
          if test.include?(":")
            prefix, local = test.split(":", 2)
            uri = @namespaces[prefix]
            return nil if uri.nil?

            attribute_value(local, uri)
          else
            attribute_value(test, nil)
          end
        end

        # Lower the XPath 2.0 / synthetic-data-model forms onto the
        # XPath 1.0 engine.
        def lower(expr)
          lowered = expr.dup
          lowered = lowered.gsub(
            /\(\s*\.\s+is\s+root\(\s*\)\s*\)/, "true()"
          )
          lowered = lowered.gsub(/\.\s+is\s+root\(\s*\)/, "true()")
          lowered = lowered.gsub(
            /\(\s*\.\s+instance\s+of\s+element\([^)]*\)\s*\)/, "true()"
          )
          lowered = lowered.gsub(
            /\.\s+instance\s+of\s+element\([^)]*\)/, "true()"
          )
          lowered = lowered.gsub(
            /empty\(\s*(?:following|preceding)(?:-sibling)?::[^)]*\)/, "true()"
          )
          lowered = lowered.gsub(/empty\(\s*collection\(\s*\)\s*\)/, "true()")
          lowered = lowered.gsub(/empty\(\s*\.\.\s*\)/, "true()")
          lowered = lowered.gsub(/current-dateTime\(\s*\)/, "'__cta_now'")
          lowered = lowered.gsub(/implicit-timezone\(\s*\)/, "'__cta_tz'")
          lowered = lowered.gsub(/\bposition\(\s*\)/, "1")
          lowered = lowered.gsub(/\blast\(\s*\)/, "1")
          lowered = replace_casts(lowered)
          lowered = replace_idiv(lowered)
          lowered = replace_empty_calls(lowered)
          lowered = replace_word_operators(lowered)
          apply_default_element_namespace(lowered)
        end

        def replace_casts(expr)
          result = expr.gsub(BOOLEAN_CAST_OPERAND) do
            operand = Regexp.last_match(1).strip
            "((normalize-space(#{operand}) = 'true') or " \
              "(normalize-space(#{operand}) = '1'))"
          end
          result = result.gsub(NUMERIC_CONSTRUCTOR) do
            "number(#{Regexp.last_match(1)})"
          end
          result.gsub(NUMERIC_CAST_OPERAND) do
            "number(#{Regexp.last_match(1)})"
          end
        end

        def replace_idiv(expr)
          expr.gsub(
            /(\d+(?:\.\d+)?)\s+idiv\s+([A-Za-z_][\w.-]*\([^()]*\)|[A-Za-z_][\w.-]*|@[A-Za-z_][\w.:-]*)/,
            'floor(\1 div \2)',
          )
        end

        def replace_empty_calls(expr)
          loop do
            replaced = expr.gsub(/empty\(([^()]*)\)/) do
              "not(#{Regexp.last_match(1)})"
            end
            break expr if replaced == expr

            expr = replaced
          end
          expr
        end

        def replace_word_operators(expr)
          expr.gsub(/\b(eq|ne|lt|le|gt|ge)\b/) do
            WORD_OPERATORS[Regexp.last_match(1)]
          end
        end

        def apply_default_element_namespace(expr)
          uri = @default_element_ns.to_s
          return expr if uri.empty?

          @namespaces[DEFAULT_NS_PREFIX] = uri
          expr.gsub(AXIS_NAME_TEST) do
            "#{Regexp.last_match(1)}::#{DEFAULT_NS_PREFIX}:" \
              "#{Regexp.last_match(2)}"
          end
        end

        def xpath_holds?(expr)
          root = synthetic_root
          result = root.xpath(expr, xpath_namespaces)
          boolean_result(result)
        rescue StandardError
          false
        end

        def boolean_result(result)
          return result if [true, false].include?(result)
          if result.is_a?(Moxml::NodeSet)
            return !result.empty?
          end
          return !result.to_f.zero? if result.is_a?(Numeric)
          return !result.empty? if result.is_a?(String)

          !result.nil?
        end

        def xpath_namespaces
          result = { "xs" => XSD_NAMESPACE }
          @namespaces.each do |prefix, uri|
            next if prefix.nil? || uri.to_s.empty?

            result[prefix.to_s] = uri.to_s
          end
          result
        end

        def evaluate_string(expr)
          stripped = expr.strip
          match = stripped.match(
            /\A@(?:([A-Za-z_][\w.-]*):)?([A-Za-z_][\w.-]*)\z/,
          )
          if match
            prefix = match[1]
            local = match[2]
            uri = prefix ? @namespaces[prefix] : nil
            return nil if prefix && uri.nil?

            return attribute_value(local, uri)
          end
          evaluate_node_text(stripped)
        end

        def evaluate_node_text(expr)
          result = synthetic_root.xpath(expr, xpath_namespaces)
          return result.to_s if result.is_a?(String) ||
            result.is_a?(Numeric)
          return nil unless result.is_a?(Moxml::NodeSet)

          node = result.first
          return nil unless node
          return nil unless node.is_a?(Moxml::Wrappers::Attribute)

          node.value.to_s
        rescue StandardError
          nil
        end

        def attribute_value(local, uri)
          synthetic_attributes.each do |attr|
            next unless attr.name.to_s == local.to_s
            next unless attr.namespace_uri.to_s == uri.to_s

            return attr.value.to_s
          end
          nil
        end

        def resolve_qname_lexical(lexical, namespaces)
          text = lexical.to_s.strip
          return nil if text.empty?

          if text.include?(":")
            prefix, local = text.split(":", 2)
            return nil unless prefix.match?(/\S/) && local.match?(/\S/)

            uri = namespaces[prefix]
            return nil if uri.nil?

            [uri.to_s, local]
          else
            [namespaces[nil].to_s, text]
          end
        end

        def instance_namespaces
          @instance_namespaces ||= begin
            result = {}
            root = @xml_element.moxml_element
            root&.in_scope_namespaces&.each do |ns|
              result[ns.prefix] = ns.uri.to_s
            end
            result["xml"] ||= XmlBuiltins::NAMESPACE
            result
          end
        end

        def synthetic_attributes
          by_key = {}
          inherited_attributes.each do |attr|
            by_key[[attr.namespace_uri.to_s, attr.name.to_s]] = attr
          end
          @xml_element.attributes.each do |attr|
            by_key[[attr.namespace_uri.to_s, attr.name.to_s]] = attr
          end
          by_key.values
        end

        def inherited_attributes
          result = {}
          ancestors = []
          node = @xml_element.moxml_element&.parent
          while node
            if node.element?
              ancestors << XmlElement.new(node, @xml_element.navigator)
            end
            node = node.parent
          end
          ancestors.reverse.each do |ancestor|
            declaration = @repository.resolve(
              ancestor.name, ancestor.namespace_uri
            )
            next unless
              declaration.is_a?(Lutaml::Xml::Schema::Xsd::Element)

            names = inheritable_attribute_names(declaration)
            next if names.empty?

            ancestor.attributes.each do |attr|
              next unless names.include?(attr.name.to_s)

              result[[attr.namespace_uri.to_s, attr.name.to_s]] = attr
            end
          end
          result.values
        end

        def inheritable_attribute_names(declaration)
          names = []
          type = effective_type(declaration)
          collect_inheritable(type, names, {}.compare_by_identity)
          names
        end

        def effective_type(declaration)
          return declaration.complex_type if declaration.complex_type

          reference = declaration.type.to_s
          return nil if reference.empty?

          @repository.resolve_named_type(
            reference.split(":").last,
            @repository.target_namespace_for(declaration),
          )
        end

        def collect_inheritable(type, names, seen)
          return if type.nil? || seen.key?(type)
          return unless type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

          seen[type] = true
          Array(type.attribute).each { |attr| add_inheritable(attr, names) }
          content = type.complex_content || type.simple_content
          return unless content

          parts = Array(content.extension) + Array(content.restriction)
          parts.each do |part|
            Array(part.attribute).each { |attr| add_inheritable(attr, names) }
            base_ref = part.base.to_s
            next if base_ref.empty?

            base = @repository.resolve_base_type(base_ref, type)
            collect_inheritable(base, names, seen)
          end
        end

        def add_inheritable(attr, names)
          return unless attr

          model = attr
          ref = attr.ref.to_s
          if model.name.to_s.empty? && ref.match?(/\S/)
            model = @repository.resolve_attribute(ref.split(":").last, nil) ||
              attr
          end
          # XSD 1.1 §3.2.4: the attribute USE's inheritable wins over
          # the referenced global declaration's.
          flag = attr.inheritable
          flag = model.inheritable if flag.to_s.strip.empty?
          return unless inheritable_flag?(flag)

          name = (model.name.to_s.empty? ? attr.name : model.name).to_s
          names << name unless name.empty?
        end

        def inheritable_flag?(value)
          value.to_s.strip.match?(/\A(true|1)\z/)
        end

        def synthetic_root
          @synthetic_root ||= begin
            document = Moxml::Context.new.parse(synthetic_xml)
            document.root
          end
        end

        def synthetic_xml
          declarations = {}
          @namespaces.each do |prefix, uri|
            next if prefix.nil? || uri.to_s.empty?

            declarations[prefix.to_s] = uri.to_s
          end
          element_ns = @xml_element.namespace_uri.to_s
          declarations[nil] = element_ns unless element_ns.empty?
          attr_texts = synthetic_attributes.map do |attr|
            name = synthetic_attribute_name(attr, declarations)
            %(#{name}="#{escape_attribute(attr.value)}")
          end
          decl_texts = declarations.map do |prefix, uri|
            if prefix.nil?
              %(xmlns="#{escape_attribute(uri)}")
            else
              %(xmlns:#{prefix}="#{escape_attribute(uri)}")
            end
          end
          parts = [@xml_element.name] + decl_texts + attr_texts
          "<#{parts.join(' ')}></#{@xml_element.name}>"
        end

        def synthetic_attribute_name(attr, declarations)
          uri = attr.namespace_uri.to_s
          return attr.name if uri.empty?

          prefix = attr.prefix.to_s
          prefix = nil if prefix.empty?
          prefix ||= declarations.find do |candidate, declared_uri|
            !candidate.nil? && declared_uri == uri
          end&.first
          unless prefix
            prefix = "__cta_attr#{declarations.size}"
            declarations[prefix] = uri
          end
          declarations[prefix] ||= uri
          "#{prefix}:#{attr.name}"
        end

        def escape_attribute(value)
          value.to_s
            .gsub("&", "&amp;")
            .gsub("<", "&lt;")
            .gsub('"', "&quot;")
        end
      end
    end
  end
end
