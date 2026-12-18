# frozen_string_literal: true

module Lutaml
  module Xsd
    # Exports a resolved schema repository as LutaML model class
    # skeletons — Lutaml::Model::Serializable subclasses a Ruby project
    # would otherwise hand-write from the schema. One Ruby file is
    # emitted per target namespace; the lossy boundary is recorded in
    # docs/MODEL_EXPORT.adoc.
    class ModelExporter
      XSD_NAMESPACE = "http://www.w3.org/2001/XMLSchema"

      RUBY_KEYWORDS = %w[
        BEGIN END __ENCODING__ __END__ __FILE__ __LINE__ alias and begin
        break case class def defined? do else elsif end ensure false for
        if in module next nil not or redo rescue retry return self super
        then true undef unless until when while yield
      ].freeze

      BUILTIN_TYPES = {
        "string" => ":string",
        "normalizedString" => ":string",
        "token" => ":string",
        "language" => ":string",
        "Name" => ":string",
        "NCName" => ":string",
        "NMTOKEN" => ":string",
        "ID" => ":string",
        "IDREF" => ":string",
        "ENTITY" => ":string",
        "NMTOKENS" => ":string",
        "IDREFS" => ":string",
        "ENTITIES" => ":string",
        "anyURI" => ":uri",
        "QName" => ":qname",
        "NOTATION" => ":string",
        "boolean" => ":boolean",
        "decimal" => ":decimal",
        "float" => ":float",
        "double" => ":float",
        "integer" => ":integer",
        "nonPositiveInteger" => ":integer",
        "negativeInteger" => ":integer",
        "long" => ":integer",
        "int" => ":integer",
        "short" => ":integer",
        "byte" => ":integer",
        "nonNegativeInteger" => ":integer",
        "unsignedLong" => ":integer",
        "unsignedInt" => ":integer",
        "unsignedShort" => ":integer",
        "unsignedByte" => ":integer",
        "positiveInteger" => ":integer",
        "date" => ":date",
        "dateTime" => ":date_time",
        "time" => ":time",
        "duration" => ":duration",
        "dateTimeStamp" => ":date_time",
        "dayTimeDuration" => ":duration",
        "yearMonthDuration" => ":duration",
        "gYear" => ":string",
        "gYearMonth" => ":string",
        "gMonth" => ":string",
        "gMonthDay" => ":string",
        "gDay" => ":string",
        "base64Binary" => ":string",
        "hexBinary" => ":string",
        "anyType" => ":string",
        "anySimpleType" => ":string",
        "error" => ":string",
      }.freeze

      # Nested particle accessors per container shape.
      PARTICLE_ACCESSORS = {
        Lutaml::Xml::Schema::Xsd::ComplexType => %i[sequence choice all group],
        Lutaml::Xml::Schema::Xsd::ExtensionComplexContent =>
          %i[sequence choice all group],
        Lutaml::Xml::Schema::Xsd::RestrictionComplexContent =>
          %i[sequence choice all group],
        Lutaml::Xml::Schema::Xsd::Sequence => %i[sequence choice group],
        Lutaml::Xml::Schema::Xsd::Choice => %i[sequence choice group],
        Lutaml::Xml::Schema::Xsd::All => [],
      }.freeze

      Field = Struct.new(:kind, :xml_name, :method_name, :type, :enum_values,
                         :collection, keyword_init: true)

      # @param repository [SchemaRepository] resolved repository
      # @param module_name [String] outer Ruby module for the export
      def initialize(repository, module_name: "GeneratedModels")
        @repository = repository
        @module_name = module_name.to_s
        @schemas = source_schemas
        @namespace_modules = assign_namespace_modules
        @prefix_bindings = collect_prefix_bindings
        @type_registry = {}
        @element_registry = {}
        @group_registry = {}
        @attribute_group_registry = {}
        @attribute_registry = {}
        build_registries
      end

      # @return [Hash{String => String}] file name to Ruby source
      def export
        @schemas.group_by { |schema| namespace_of(schema) }
          .sort.to_h.each_with_object({}) do |(namespace, schemas), files|
            module_name = @namespace_modules[namespace]
            renderer = NamespaceRenderer.new(self, namespace, module_name,
                                             schemas)
            files["#{snake_case(module_name)}.rb"] = renderer.render
          end
      end

      # @return [String] all exported files joined (for quick inspection)
      def to_s
        export.map do |name, source|
          "# #{name}\n#{source}"
        end.join("\n")
      end

      # ---- resolution helpers shared with the namespace renderer ----

      attr_reader :module_name

      def type_registry_entries
        @type_registry
      end

      def element_registry_entries
        @element_registry
      end

      def namespace_of(schema)
        schema.target_namespace.to_s
      end

      def module_for(namespace)
        @namespace_modules[namespace]
      end

      def qualified_constant(info)
        "::#{@module_name}::#{info[:module]}::#{info[:class_name]}"
      end

      # lutaml-model resolves String attribute types lazily, so a
      # forward reference to a class defined later in the same file
      # (or a mutual reference cycle) is valid as a quoted constant
      # path.
      def type_reference(info)
        %("#{qualified_constant(info)}")
      end

      # @return [Hash, nil] { class_name:, module:, schema:, element: }
      def element_info(namespace, local)
        @element_registry[[namespace.to_s, local.to_s]]
      end

      # @return [Hash, nil] { schema:, definition: }
      def group_info(namespace, local)
        @group_registry[[namespace.to_s, local.to_s]]
      end

      # @return [Hash, nil] { schema:, definition: }
      def attribute_group_info(namespace, local)
        @attribute_group_registry[[namespace.to_s, local.to_s]]
      end

      # @return [Hash, nil] { schema:, definition: }
      def attribute_info(namespace, local)
        @attribute_registry[[namespace.to_s, local.to_s]]
      end

      def namespace_for_prefix(prefix, schema)
        declarations = schema.xmlns_declarations || {}
        return declarations[prefix].to_s if declarations.key?(prefix)
        return declarations[prefix.to_sym].to_s if declarations.key?(prefix.to_sym)

        if schema.target_namespace_prefix.to_s == prefix.to_s &&
            !schema.target_namespace.to_s.empty?
          return schema.target_namespace.to_s
        end

        @prefix_bindings[prefix.to_s]
      end

      # Resolve a schema type reference (`xs:string`, `tns:Foo`, `Foo`)
      # to a result used by the renderer.
      #
      # @return [Hash] { builtin:, values: } or { complex: info } or
      #   { simple: result } (never nil)
      def resolve_type_reference(reference, schema, seen = [])
        ref = reference.to_s.strip
        return { builtin: ":string" } if ref.empty?

        if ref.include?(":")
          prefix, local = ref.split(":", 2)
          return { builtin: ":string" } if local.nil? || local.empty?

          uri = namespace_for_prefix(prefix, schema)
          return { builtin: builtin_type(local) } if builtin_prefix?(prefix, uri)

          info = @type_registry[[uri.to_s, local]]
          return type_result_for(info, seen) if info

          by_local = unique_type_by_local(local)
          return type_result_for(by_local, seen) if by_local

          return { builtin: ":string" }
        end

        info = @type_registry[[schema.target_namespace.to_s, ref]]
        return type_result_for(info, seen) if info

        if builtin_prefix?(nil, schema.target_namespace.to_s)
          return { builtin: builtin_type(ref) }
        end

        { builtin: ":string" }
      end

      def resolve_element_reference(element, schema)
        return nil unless element.ref.to_s.match?(/\S/)

        prefix, local = split_qname(element.ref, schema)
        info = element_info(prefix, local)
        info || unique_element_by_local(local)
      end

      def split_qname(reference, schema)
        ref = reference.to_s.strip
        return [schema.target_namespace.to_s, ref] unless ref.include?(":")

        prefix, local = ref.split(":", 2)
        [namespace_for_prefix(prefix, schema).to_s, local]
      end

      def simple_type_result(simple_type, schema, seen = [])
        return { builtin: ":string" } if simple_type.nil?

        guard = simple_type.object_id
        return { builtin: ":string" } if seen.include?(guard)

        nested_seen = seen + [guard]
        restriction = simple_type.restriction
        if restriction
          base_ref = restriction.base.to_s.strip
          base = if !base_ref.empty?
                   resolve_type_reference(base_ref, schema, nested_seen)
                 elsif restriction.simple_type
                   simple_type_result(restriction.simple_type, schema,
                                      nested_seen)
                 end
          base = { builtin: ":string" } unless base && base[:builtin]

          values = Array(restriction.enumeration).filter_map do |entry|
            value = entry.value.to_s
            value.empty? ? nil : value
          end
          values = base[:values] if values.empty? && base[:values]
          result = { builtin: base[:builtin] }
          result[:values] = values if values && !values.empty?
          result
        elsif simple_type.list
          item = if simple_type.list.item_type.to_s.match?(/\S/)
                   resolve_type_reference(simple_type.list.item_type, schema,
                                          nested_seen)
                 elsif simple_type.list.simple_type
                   simple_type_result(simple_type.list.simple_type, schema,
                                      nested_seen)
                 end
          { builtin: item && item[:builtin] ? item[:builtin] : ":string" }
        else
          { builtin: ":string" }
        end
      end

      def camelize(name)
        parts = name.to_s.split(/[^A-Za-z0-9]+/).reject(&:empty?)
        result = parts.map do |part|
          part[0].upcase + part[1..].to_s
        end.join
        result = "X#{result}" if result.empty? || result.match?(/\A\d/)
        result
      end

      def snake_case(name)
        source = name.to_s
        result = +""
        previous = nil
        source.each_char.with_index do |char, index|
          if alphanumeric_char?(char)
            if uppercase_char?(char) && !result.empty? &&
                result[-1] != "_" &&
                camel_boundary?(previous, source[index + 1])
              result << "_"
            end
            result << char.downcase
          elsif !result.empty? && result[-1] != "_"
            result << "_"
          end
          previous = char
        end
        result.chop! while result.end_with?("_")
        result = "x" if result.empty? || digit_char?(result[0])
        result
      end

      def camel_boundary?(previous, next_char)
        return false unless previous

        lowercase_or_digit_char?(previous) ||
          (uppercase_char?(previous) && lowercase_char?(next_char))
      end

      def alphanumeric_char?(char)
        char.match?(/[A-Za-z0-9]/)
      end

      def uppercase_char?(char)
        char&.match?(/[A-Z]/)
      end

      def lowercase_char?(char)
        char&.match?(/[a-z]/)
      end

      def lowercase_or_digit_char?(char)
        char.match?(/[a-z0-9]/)
      end

      def digit_char?(char)
        char.match?(/[0-9]/)
      end

      def method_name_for(xml_name, kind)
        base = kind == :content ? xml_name.to_s : snake_case(xml_name)
        base = "value" if base.empty?
        base = "#{base}_value" if RUBY_KEYWORDS.include?(base)
        base
      end

      private

      def source_schemas
        owned = @repository.owned_schemas
        pairs = if owned.is_a?(Hash) && !owned.empty?
                  owned.to_a
                else
                  all = @repository.all_schemas
                  all.is_a?(Hash) ? all.to_a : []
                end
        pairs.sort_by { |path, schema| [path.to_s, schema.target_namespace.to_s] }
          .map(&:last).uniq(&:object_id)
      end

      def assign_namespace_modules
        namespaces = @schemas.map { |schema| namespace_of(schema) }.uniq.sort
        used = {}
        namespaces.each_with_object({}) do |namespace, result|
          base = namespace_module_base(namespace)
          candidate = base
          suffix = 2
          while used.key?(candidate)
            candidate = "#{base}#{suffix}"
            suffix += 1
          end
          used[candidate] = true
          result[namespace] = candidate
        end
      end

      def namespace_module_base(namespace)
        return "NoNamespace" if namespace.to_s.empty?

        uri = namespace.to_s.sub(%r{\A[a-z][a-z0-9+.-]*://}i, "")
        uri = uri.split(/[?#]/).first.to_s
        segments = uri.split(%r{[/:]}).reject do |segment|
          segment.empty? || segment.match?(/\A\d/)
        end
        generic = %w[www com org net edu gov io].freeze
        candidate = segments.reverse.find do |segment|
          segment.match?(/[A-Za-z]/) && !generic.include?(segment.downcase)
        end
        candidate ||= segments.find { |segment| segment.match?(/[A-Za-z]/) }
        candidate ||= "Namespace"
        camelize(candidate.sub(/\.(xsd|xml)\z/i, ""))
      end

      def collect_prefix_bindings
        bindings = {}
        @schemas.each do |schema|
          declarations = schema.xmlns_declarations || {}
          declarations.each do |prefix, uri|
            next if prefix.nil? || prefix.to_s.empty?

            bindings[prefix.to_s] ||= uri.to_s
          end
          prefix = schema.target_namespace_prefix.to_s
          unless prefix.empty? || schema.target_namespace.to_s.empty?
            bindings[prefix] ||= schema.target_namespace.to_s
          end
        end
        bindings
      end

      def build_registries
        @schemas.group_by { |schema| namespace_of(schema) }
          .each do |namespace, schemas|
            build_namespace_registries(namespace, schemas)
          end
      end

      def build_namespace_registries(namespace, schemas)
        module_name = module_for(namespace)
        used_names = { "Namespace" => true }

        complex_types = schemas.flat_map do |schema|
          Array(schema.complex_type).filter_map do |type|
            next unless type.name.to_s.match?(/\S/)

            { schema: schema, definition: type }
          end
        end.sort_by { |entry| entry[:definition].name.to_s }
        complex_types.each do |entry|
          name = entry[:definition].name.to_s
          key = [namespace, name]
          next if @type_registry.key?(key)

          class_name = reserve_class_name(camelize(name), used_names)
          @type_registry[key] = {
            kind: :complex,
            class_name: class_name,
            module: module_name,
            namespace: namespace,
            definition: entry[:definition],
            schema: entry[:schema],
          }
        end

        simple_types = schemas.flat_map do |schema|
          Array(schema.simple_type).filter_map do |type|
            next unless type.name.to_s.match?(/\S/)

            { schema: schema, definition: type }
          end
        end.sort_by { |entry| entry[:definition].name.to_s }
        simple_types.each do |entry|
          name = entry[:definition].name.to_s
          key = [namespace, name]
          next if @type_registry.key?(key)

          @type_registry[key] = {
            kind: :simple,
            class_name: nil,
            module: module_name,
            namespace: namespace,
            definition: entry[:definition],
            schema: entry[:schema],
          }
        end

        elements = schemas.flat_map do |schema|
          Array(schema.element).filter_map do |element|
            next unless element.name.to_s.match?(/\S/)

            { schema: schema, definition: element }
          end
        end.sort_by { |entry| entry[:definition].name.to_s }
        elements.each do |entry|
          name = entry[:definition].name.to_s
          key = [namespace, name]
          next if @element_registry.key?(key)

          class_name = reserve_class_name(camelize(name), used_names,
                                          suffix: "Element")
          @element_registry[key] = {
            class_name: class_name,
            module: module_name,
            namespace: namespace,
            schema: entry[:schema],
            element: entry[:definition],
          }
        end

        collect_simple_registries(namespace, schemas)
      end

      def collect_simple_registries(namespace, schemas)
        schemas.each do |schema|
          Array(schema.group).each do |group|
            next unless group.name.to_s.match?(/\S/)

            @group_registry[[namespace, group.name.to_s]] ||= {
              schema: schema, definition: group
            }
          end
          Array(schema.attribute_group).each do |group|
            next unless group.name.to_s.match?(/\S/)

            @attribute_group_registry[[namespace, group.name.to_s]] ||= {
              schema: schema, definition: group
            }
          end
          Array(schema.attribute).each do |attribute|
            next unless attribute.name.to_s.match?(/\S/)

            @attribute_registry[[namespace, attribute.name.to_s]] ||= {
              schema: schema, definition: attribute
            }
          end
        end
      end

      def reserve_class_name(base, used_names, suffix: "Type")
        candidate = base.to_s.empty? ? suffix : base
        candidate = "#{candidate}#{suffix}" if suffix && used_names[candidate]
        index = 2
        while used_names[candidate]
          candidate = "#{base}#{suffix}#{index}"
          index += 1
        end
        used_names[candidate] = true
        candidate
      end

      def type_result_for(info, seen)
        return { builtin: ":string" } unless info

        if info[:kind] == :complex
          { complex: info }
        else
          simple_type_result(info[:definition], info[:schema], seen)
        end
      end

      def unique_type_by_local(local)
        matches = @type_registry.select do |(_ns, name), _info|
          name == local
        end.values
        matches.size == 1 ? matches.first : nil
      end

      def unique_element_by_local(local)
        matches = @element_registry.select do |(_ns, name), _info|
          name == local
        end.values
        matches.size == 1 ? matches.first : nil
      end

      def builtin_prefix?(prefix, uri)
        uri == XSD_NAMESPACE ||
          ((uri.nil? || uri.empty?) && %w[xs xsd].include?(prefix.to_s))
      end

      def builtin_type(local)
        BUILTIN_TYPES.fetch(local.to_s, ":string")
      end

      # Renders one target-namespace Ruby file.
      class NamespaceRenderer
        attr_reader :exporter, :namespace, :module_name

        def initialize(exporter, namespace, module_name, schemas)
          @exporter = exporter
          @namespace = namespace
          @module_name = module_name
          @schemas = schemas
          @definitions = []
          @pending = []
          @used_class_names = {}
          @inline_class_cache = {}.compare_by_identity
          @prefix = derive_prefix
        end

        def render
          build_definitions
          lines = []
          lines << "# frozen_string_literal: true"
          lines << ""
          lines << "# Generated by lutaml-xsd model exporter. Do not edit."
          lines << "# Target namespace: #{namespace.empty? ? '(none)' : namespace}"
          lines << "# Loss table: docs/MODEL_EXPORT.adoc"
          lines << ""
          lines << 'require "lutaml/model"'
          lines << ""
          lines << "module #{exporter.module_name}"
          lines << "  module #{module_name}"
          unless namespace.empty?
            lines << render_namespace_class
            lines << ""
          end
          sorted = @definitions.sort_by { |definition| definition[:class_name] }
          sorted.each_with_index do |definition, index|
            lines << render_class(definition)
            lines << "" if index < sorted.length - 1
          end
          lines << "  end"
          lines << "end"
          lines << ""
          lines.join("\n")
        end

        private

        def derive_prefix
          return nil if namespace.empty?

          schemas = @schemas
          schemas.each do |schema|
            prefix = schema.target_namespace_prefix.to_s
            return prefix if !prefix.empty? && schema.target_namespace.to_s == namespace

            declarations = schema.xmlns_declarations || {}
            declared = declarations.find do |key, uri|
              !key.nil? && !key.to_s.empty? && uri.to_s == namespace
            end
            return declared.first.to_s if declared
          end
          module_name.downcase
        end

        def render_namespace_class
          return "" if namespace.empty?

          lines = []
          lines << "    class Namespace < Lutaml::Xml::W3c::XmlNamespace"
          lines << "      uri #{namespace.inspect}"
          lines << "      prefix_default #{@prefix.inspect}"
          lines << "    end"
          lines.join("\n")
        end

        def reserve_name(base)
          candidate = base.to_s.empty? ? "Type" : base
          candidate = "#{candidate}Type" if @used_class_names[candidate]
          index = 2
          while @used_class_names[candidate]
            candidate = "#{base}#{index}"
            index += 1
          end
          @used_class_names[candidate] = true
          candidate
        end

        def reserve_existing_names
          @used_class_names["Namespace"] = true
          exporter.type_registry_entries.each do |(ns, _name), info|
            next unless ns == namespace && info[:kind] == :complex

            @used_class_names[info[:class_name]] = true
          end
          exporter.element_registry_entries.each do |(ns, _name), info|
            next unless ns == namespace

            @used_class_names[info[:class_name]] = true
          end
        end

        def build_definitions
          reserve_existing_names
          type_registry = exporter.type_registry_entries
          type_registry.select { |(ns, _name), info| ns == namespace && info[:kind] == :complex }
            .sort_by { |(_ns, name), _info| name }.each do |(_ns, name), info|
              state = new_state(info[:class_name], info[:schema])
              collect_complex_fields(info[:definition], info[:schema], state)
              @definitions << {
                class_name: info[:class_name],
                source: "xs:complexType #{name}",
                root: nil,
                fields: state[:fields],
                schema: info[:schema],
              }
            end

          element_registry = exporter.element_registry_entries
          element_registry.select { |(ns, _name), _info| ns == namespace }
            .sort_by { |(_ns, name), _info| name }.each do |(_ns, name), info|
              state = new_state(info[:class_name], info[:schema])
              collect_element_fields(info[:element], info[:schema], state)
              @definitions << {
                class_name: info[:class_name],
                source: "xs:element #{name}",
                root: info[:element].name.to_s,
                fields: state[:fields],
                schema: info[:schema],
              }
            end

          drain_pending
        end

        def drain_pending
          until @pending.empty?
            pending = @pending.shift
            state = new_state(pending[:class_name], pending[:schema])
            collect_complex_fields(pending[:complex_type], pending[:schema],
                                   state)
            @definitions << {
              class_name: pending[:class_name],
              source: "inline xs:complexType",
              root: nil,
              fields: state[:fields],
              schema: pending[:schema],
            }
          end
        end

        def new_state(class_name, schema)
          { class_name: class_name, schema: schema, fields: [],
            used: {}, used_xml: {}, has_content: false }
        end

        def add_field(state, kind:, xml_name:, type:, values: nil,
                      collection: false, method_name: nil)
          name = xml_name.to_s
          key = [kind, name]
          return if state[:used_xml][key]

          method_name ||= exporter.method_name_for(name, kind)
          method_name = unique_method_name(method_name, state)
          state[:used_xml][key] = true
          state[:used][method_name] = true
          state[:has_content] = true if kind == :content
          state[:fields] << Field.new(
            kind: kind,
            xml_name: name,
            method_name: method_name,
            type: type,
            enum_values: values && !values.empty? ? values : nil,
            collection: collection,
          )
        end

        def unique_method_name(base, state)
          candidate = base
          index = 2
          while state[:used][candidate]
            candidate = "#{base}_#{index}"
            index += 1
          end
          candidate
        end

        def collect_complex_fields(complex_type, schema, state,
                                   seen_types = [])
          guard = complex_type.object_id
          return if seen_types.include?(guard)

          seen = seen_types + [guard]
          if complex_type.complex_content
            content = complex_type.complex_content
            body = content.extension || content.restriction
            if body
              if content.extension && body.base.to_s.match?(/\S/)
                collect_base_fields(body.base, schema, state, seen)
              end
              collect_particle_container(body, schema, state)
              collect_attributes(body, schema, state, [])
            end
            if content.mixed && !state[:has_content]
              add_field(state, kind: :content, xml_name: "content",
                               type: ":string")
            end
          elsif complex_type.simple_content
            simple = complex_type.simple_content
            body = simple.extension || simple.restriction
            base_ref = body ? body.base.to_s : ""
            type_result = if base_ref.match?(/\S/)
                            exporter.resolve_type_reference(base_ref, schema)
                          elsif body.is_a?(
                            Lutaml::Xml::Schema::Xsd::RestrictionSimpleContent,
                          ) && body.simple_type
                            exporter.simple_type_result(body.simple_type, schema)
                          end
            type_result ||= { builtin: ":string" }
            add_field(state, kind: :content, xml_name: "value",
                             type: type_for(type_result),
                             values: type_result[:values])
            collect_attributes(body, schema, state, []) if body
          else
            collect_particle_container(complex_type, schema, state)
            collect_attributes(complex_type, schema, state, [])
          end

          if complex_type.mixed && !state[:has_content]
            add_field(state, kind: :content, xml_name: "content",
                             type: ":string")
          end
        end

        def collect_base_fields(reference, schema, state, seen)
          result = exporter.resolve_type_reference(reference, schema)
          info = result[:complex]
          return unless info

          collect_complex_fields(info[:definition], info[:schema], state, seen)
        end

        def collect_particle_container(node, schema, state,
                                       collection: false, seen_groups: [])
          return unless node

          case node
          when Lutaml::Xml::Schema::Xsd::Sequence,
               Lutaml::Xml::Schema::Xsd::Choice,
               Lutaml::Xml::Schema::Xsd::All
            coll = collection || repeated?(node)
            Array(node.element).each do |element|
              add_element_field(element, schema, state, coll)
            end
            if node.is_a?(Lutaml::Xml::Schema::Xsd::All)
              return
            end

            Array(node.sequence).each do |child|
              collect_particle_container(child, schema, state,
                                         collection: coll,
                                         seen_groups: seen_groups)
            end
            Array(node.choice).each do |child|
              collect_particle_container(child, schema, state,
                                         collection: coll,
                                         seen_groups: seen_groups)
            end
            collect_group_refs(node, schema, state, coll, seen_groups)
          when Lutaml::Xml::Schema::Xsd::Group
            coll = collection || repeated?(node)
            Array(node.sequence).each do |child|
              collect_particle_container(child, schema, state,
                                         collection: coll,
                                         seen_groups: seen_groups)
            end
            Array(node.choice).each do |child|
              collect_particle_container(child, schema, state,
                                         collection: coll,
                                         seen_groups: seen_groups)
            end
            Array(node.all).each do |child|
              collect_particle_container(child, schema, state,
                                         collection: coll,
                                         seen_groups: seen_groups)
            end
          else
            kinds = ModelExporter::PARTICLE_ACCESSORS[node.class]
            return unless kinds

            kinds.each do |kind|
              value = node.public_send(kind)
              next if value.nil?

              if kind == :group
                Array(value).each do |group|
                  collect_single_group(group, schema, state, collection,
                                       seen_groups)
                end
              else
                Array(value).each do |child|
                  collect_particle_container(child, schema, state,
                                             collection: collection,
                                             seen_groups: seen_groups)
                end
              end
            end
          end
        end

        def collect_group_refs(node, schema, state, collection, seen_groups)
          return unless node.is_a?(Lutaml::Xml::Schema::Xsd::Sequence) ||
            node.is_a?(Lutaml::Xml::Schema::Xsd::Choice)

          Array(node.group).each do |group|
            collect_single_group(group, schema, state, collection, seen_groups)
          end
        end

        def collect_single_group(group, schema, state, collection, seen_groups)
          return unless group

          coll = collection || repeated?(group)
          ref = group.ref.to_s
          if ref.match?(/\S/)
            namespace, local = exporter.split_qname(group.ref, schema)
            info = exporter.group_info(namespace, local)
            definition = info && info[:definition]
            owner_schema = info ? info[:schema] : schema
          elsif group.name.to_s.match?(/\S/) &&
              Array(group.sequence).empty? && Array(group.choice).empty? &&
              Array(group.all).empty?
            namespace, local = exporter.split_qname(group.name, schema)
            info = exporter.group_info(namespace, local) ||
              exporter.group_info(schema.target_namespace.to_s, local)
            definition = info && info[:definition]
            owner_schema = info ? info[:schema] : schema
          else
            definition = group
            owner_schema = schema
          end
          return unless definition

          guard = definition.object_id
          return if seen_groups.include?(guard)

          collect_particle_container(definition, owner_schema, state,
                                     collection: coll,
                                     seen_groups: seen_groups + [guard])
        end

        def add_element_field(element, schema, state, collection)
          element_definition = element
          owner_schema = schema
          if element.ref.to_s.match?(/\S/) && element.name.to_s.empty?
            info = exporter.resolve_element_reference(element, schema)
            return unless info

            element_definition = info[:element]
            owner_schema = info[:schema]
            xml_name = element_definition.name.to_s
            collection ||= repeated?(element_definition)
          else
            xml_name = element.name.to_s
          end
          return if xml_name.empty?

          collection ||= repeated?(element)
          type_result, values = element_type_result(element_definition,
                                                    owner_schema,
                                                    state, xml_name)
          add_field(state, kind: :element, xml_name: xml_name,
                           type: type_result, values: values,
                           collection: collection)
        end

        def element_type_result(element, schema, state, xml_name)
          if element.complex_type
            info = inline_complex_type(element.complex_type, schema, state,
                                       xml_name)
            [exporter.type_reference(info), nil]
          elsif element.simple_type
            result = exporter.simple_type_result(element.simple_type, schema)
            [result[:builtin], result[:values]]
          elsif element.type.to_s.match?(/\S/)
            result = exporter.resolve_type_reference(element.type, schema)
            if result[:complex]
              [exporter.type_reference(result[:complex]), nil]
            else
              [result[:builtin], result[:values]]
            end
          else
            [":string", nil]
          end
        end

        def inline_complex_type(complex_type, schema, state, xml_name)
          cached = @inline_class_cache[complex_type]
          return cached if cached

          base = "#{state[:class_name]}#{exporter.camelize(xml_name)}"
          class_name = reserve_name(base)
          info = {
            class_name: class_name,
            module: module_name,
            namespace: namespace,
            definition: complex_type,
            schema: schema,
          }
          @inline_class_cache[complex_type] = info
          @pending << {
            class_name: class_name,
            complex_type: complex_type,
            schema: schema,
          }
          info
        end

        def collect_attributes(node, schema, state, seen_groups)
          return unless node

          Array(node.attribute).each do |attribute|
            add_attribute_field(attribute, schema, state)
          end
          Array(node.attribute_group).each do |group|
            collect_attribute_group(group, schema, state, seen_groups)
          end
        end

        def collect_attribute_group(group, schema, state, seen_groups)
          return unless group

          ref = group.ref.to_s
          if ref.match?(/\S/)
            namespace, local = exporter.split_qname(group.ref, schema)
            info = exporter.attribute_group_info(namespace, local)
          elsif Array(group.attribute).empty? &&
              !group.name.to_s.empty?
            namespace, local = exporter.split_qname(group.name, schema)
            info = exporter.attribute_group_info(namespace, local) ||
              exporter.attribute_group_info(schema.target_namespace.to_s,
                                            local)
          end
          definition = info ? info[:definition] : group
          owner_schema = info ? info[:schema] : schema
          guard = definition.object_id
          return if seen_groups.include?(guard)

          seen = seen_groups + [guard]
          Array(definition.attribute).each do |attribute|
            add_attribute_field(attribute, owner_schema, state)
          end
          Array(definition.attribute_group).each do |nested|
            collect_attribute_group(nested, owner_schema, state, seen)
          end
        end

        def add_attribute_field(attribute, schema, state)
          xml_name = attribute.name.to_s
          owner_schema = schema
          if xml_name.empty? && attribute.ref.to_s.match?(/\S/)
            namespace, local = exporter.split_qname(attribute.ref, schema)
            info = exporter.attribute_info(namespace, local)
            if info
              attribute = info[:definition]
              owner_schema = info[:schema]
              xml_name = attribute.name.to_s
            else
              xml_name = local.to_s
            end
          end
          xml_name = xml_name.split(":").last.to_s
          return if xml_name.empty?

          result = if attribute.simple_type
                     exporter.simple_type_result(attribute.simple_type,
                                                 owner_schema)
                   elsif attribute.type.to_s.match?(/\S/)
                     exporter.resolve_type_reference(attribute.type,
                                                     owner_schema)
                   else
                     { builtin: ":string" }
                   end
          if result[:complex]
            # Attributes cannot have complex types in valid XSD; fall back
            # to a scalar so the generated model still loads.
            add_field(state, kind: :attribute, xml_name: xml_name,
                             type: ":string")
          else
            add_field(state, kind: :attribute, xml_name: xml_name,
                             type: result[:builtin], values: result[:values])
          end
        end

        def collect_element_fields(element, schema, state)
          if element.complex_type
            collect_complex_fields(element.complex_type, schema, state)
          elsif element.simple_type
            result = exporter.simple_type_result(element.simple_type, schema)
            add_field(state, kind: :content, xml_name: "value",
                             type: result[:builtin],
                             values: result[:values])
          elsif element.type.to_s.match?(/\S/)
            result = exporter.resolve_type_reference(element.type, schema)
            if result[:complex]
              collect_complex_fields(result[:complex][:definition],
                                     result[:complex][:schema], state)
            else
              add_field(state, kind: :content, xml_name: "value",
                               type: result[:builtin],
                               values: result[:values])
            end
          else
            add_field(state, kind: :content, xml_name: "value",
                             type: ":string")
          end
        end

        def repeated?(node)
          max = node.max_occurs.to_s.strip
          return false if max.empty? || max == "1" || max == "0"

          true
        end

        def type_for(result)
          if result[:complex]
            exporter.type_reference(result[:complex])
          else
            result[:builtin] || ":string"
          end
        end

        def render_class(definition)
          lines = []
          lines << "    # #{definition[:source]}"
          lines << "    class #{definition[:class_name]} < Lutaml::Model::Serializable"
          definition[:fields].each do |field|
            lines << render_attribute(field)
          end
          lines << ""
          lines << "      xml do"
          if definition[:root]
            lines << "        root #{definition[:root].inspect}"
          end
          unless namespace.empty?
            lines << "        namespace Namespace"
          end
          definition[:fields].each do |field|
            lines << render_mapping(field)
          end
          lines << "      end"
          lines << "    end"
          lines.join("\n")
        end

        def render_attribute(field)
          options = []
          options << "collection: true" if field.collection
          if field.enum_values && !field.enum_values.empty?
            options << "values: #{field.enum_values.inspect}"
          end
          suffix = options.empty? ? "" : ", #{options.join(', ')}"
          "      attribute :#{field.method_name}, #{field.type}#{suffix}"
        end

        def render_mapping(field)
          case field.kind
          when :content
            "        map_content to: :#{field.method_name}"
          when :attribute
            "        map_attribute #{field.xml_name.inspect}, to: :#{field.method_name}"
          else
            "        map_element #{field.xml_name.inspect}, to: :#{field.method_name}"
          end
        end
      end
    end
  end
end
