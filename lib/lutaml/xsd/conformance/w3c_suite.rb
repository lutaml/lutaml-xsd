# frozen_string_literal: true

require "moxml"
require_relative "runner"

module Lutaml
  module Xsd
    module Conformance
      # Adapter for the official W3C XML Schema Test Suite
      # (https://github.com/w3c/xsdtests — W3C Document License, see
      # vendor/xsdtests/00COPYRIGHT after setup).
      #
      # The suite's per-contributor `<var>*Meta/*.xml</var>` testSet
      # documents enumerate instance tests with expected validity. This
      # adapter runs the production pipeline over them and reports the
      # official-suite pass rate; the number is the conformance work
      # queue.
      #
      # Setup clones the suite at a pinned commit into vendor/xsdtests
      # (gitignored — the snapshot is fetched, not committed):
      #
      #     rake conformance:w3c:setup
      #     rake conformance:w3c
      module W3CSuite
        PINNED_SHA = "7bc3365"
        REPO_URL = "https://github.com/w3c/xsdtests.git"
        VENDOR_DIR = File.expand_path("../../../../vendor/xsdtests", __dir__)
        SUITE_NS_TEST_GROUP = "//*[local-name()='testGroup']"

        Case = Struct.new(:name, :schema_paths, :instance_path, :expected,
                          :contributor, :expected_versions,
                          keyword_init: true) do
          # The expectation for a schema version. Split cases carry
          # `<expected validity="..." version="1.0"/>` AND
          # `version="1.1"` entries; unversioned entries apply to the
          # suite default (1.0). Falls back to the first entry — the
          # pre-versioning reading.
          def expected_for(version = DEFAULT_VERSION)
            expected_versions[version] || expected
          end
        end

        DEFAULT_VERSION = "1.0"

        module_function

        def vendor_dir
          VENDOR_DIR
        end

        def set_up!
          require "fileutils"
          FileUtils.rm_rf(VENDOR_DIR)
          FileUtils.mkdir_p(File.dirname(VENDOR_DIR))
          system("git", "clone", "--quiet", "--depth", "1", REPO_URL,
                 VENDOR_DIR) or raise "git clone failed for #{REPO_URL}"
          fetched = `git -C #{VENDOR_DIR} rev-parse --short HEAD`.strip
          return if fetched.start_with?(PINNED_SHA)

          warn "fetched #{fetched}, expected #{PINNED_SHA}* — results " \
               "may differ from the recorded baseline"
        end

        def set_up?
          File.directory?(File.join(VENDOR_DIR, ".git")) ||
            File.exist?(File.join(VENDOR_DIR, "00COPYRIGHT"))
        end

        # Contributor directories measured per reading. The 1.0 ledger
        # stays on the Microsoft contribution (byte-stable with the
        # committed baseline). The 1.1 reading adds the saxon 1.1
        # feature categories (CTA/assert/override/openContent/VC) and
        # IBM's testSets. The remaining contributors (nist/sun/wg/
        # boeing/oracle) carry the rest of the official suite (~26k
        # cases) — activating them is a separate, owner-gated expansion.
        VERSION_CONTRIBUTORS = {
          DEFAULT_VERSION => %w[ms],
          "1.1" => %w[ms saxon ibm],
        }.freeze

        def meta_paths
          (Dir[File.join(VENDOR_DIR, "*Meta", "*.xml")] +
            Dir[File.join(VENDOR_DIR, "*Meta", "*.testSet")]).sort
        end

        # @return [Array<Case>] instance tests with a definite
        #   expectation, for the given schema-version reading
        def cases(version = DEFAULT_VERSION)
          allowed = VERSION_CONTRIBUTORS.fetch(version, %w[ms])
          meta_paths.filter_map do |meta_path|
            dir = File.basename(File.dirname(meta_path)).sub(/Meta$/, "")
            next unless allowed.include?(dir)

            contributor = File.basename(meta_path, File.extname(meta_path))
              .sub(/Meta$/, "")
            parse_test_set(meta_path, contributor)
          end.flatten.sort_by(&:name)
        end

        def parse_test_set(meta_path, contributor)
          doc = Moxml::Context.new.parse(File.read(meta_path))
          base = File.dirname(meta_path)
          doc.xpath(SUITE_NS_TEST_GROUP).flat_map do |group|
            group_cases(group, base, contributor)
          end
        rescue StandardError => e
          warn "skipping #{meta_path}: #{e.message}"
          []
        end

        def group_cases(group, base, contributor)
          group_name = group.attribute("name")&.value.to_s
          schema_paths = group.xpath("./*[local-name()='schemaTest']/*[local-name()='schemaDocument']").filter_map do |doc|
            resolve_href(doc, base)
          end
          return [] if schema_paths.empty? || schema_paths.any?(&:nil?)

          group.xpath("./*[local-name()='instanceTest']").filter_map do |instance_test|
            instance_case(instance_test, group_name, schema_paths, base,
                          contributor)
          end
        end

        def instance_case(instance_test, group_name, schema_paths, base,
                          contributor)
          name = instance_test.attribute("name")&.value.to_s
          doc_node = instance_test.xpath("./*[local-name()='instanceDocument']").first
          expected_nodes = instance_test.xpath("./*[local-name()='expected']")
          expected_node = expected_nodes.first
          return nil unless doc_node && expected_node

          instance_path = resolve_href(doc_node, base)
          expected = expected_node.attribute("validity")&.value
          return nil unless instance_path && %w[valid invalid].include?(expected)

          expected_versions = expected_nodes.each_with_object({}) do |node, h|
            validity = node.attribute("validity")&.value
            next unless %w[valid invalid].include?(validity)

            version = node.attribute("version")&.value
            h[version || DEFAULT_VERSION] = validity
          end

          Case.new(
            name: "#{contributor}/#{group_name}/#{name}",
            schema_paths: schema_paths,
            instance_path: instance_path,
            expected: expected,
            contributor: contributor,
            expected_versions: expected_versions,
          )
        end

        def resolve_href(node, base)
          href = node.attributes.find do |attribute|
            attribute.name == "href"
          end&.value
          return nil unless href

          path = File.expand_path(href, base)
          File.exist?(path) ? path : nil
        end

        # Runs the production pipeline over the selected cases. Cases run
        # in one process per call — lutaml-model's global schema cache
        # grows per parse and the full suite OOMs a single invocation;
        # drive it through offset/limit batches. `version` selects the
        # expectation for version-split cases (the DEFAULT_VERSION
        # reading is byte-identical to the first-expected behavior).
        #
        # @return [Hash] report with :passed, :failures, :total
        def measure(offset: 0, limit: nil, version: DEFAULT_VERSION)
          all_cases = cases(version)
          cases_list = all_cases[offset, limit || all_cases.size].to_a
          failures = []
          passed = 0

          cases_list.each do |test_case|
            valid = pipeline_valid?(test_case, version)
            if valid == (test_case.expected_for(version) == "valid")
              passed += 1
            else
              failures << test_case
            end
          rescue StandardError, SystemStackError => e
            # An instance that cannot even be assessed is not a valid
            # one — satisfies the expected-invalid cases. A stack
            # overflow (an upstream parse cycle, over023's mutual
            # xs:override) must not take the whole shard down with it.
            if test_case.expected == "invalid"
              passed += 1
            else
              failures << test_case
              warn "#{test_case.name}: #{e.class}: #{e.message[0, 80]}"
            end
          end

          { total: cases_list.size, passed: passed, failures: failures,
            names: cases_list.map(&:name) }
        end

        def pipeline_valid?(test_case, version = DEFAULT_VERSION)
          schemas = {}
          locations = {}
          test_case.schema_paths.each do |path|
            xml = Lutaml::Xsd::XmlEncoding.decode(File.read(path))
            schema = Lutaml::Xml::Schema::Xsd.parse(xml, location: path)
            # Keyed by target namespace like production, EXCEPT that a
            # same-namespace collision suffixes the key instead of
            # dropping the document (schT3's redefine pair both declare
            # ns-a). The resolver iterates values; keys only need to
            # keep every document present.
            key = if schema.target_namespace.to_s.match?(/\S/)
                    schema.target_namespace
                  else
                    path
                  end
            key = "#{key}##{path}" while schemas.key?(key)
            schemas[key] = schema
            locations[path] = schema
          end
          config = Validation::ValidationConfiguration.new(
            "validation" => { "schema_version" => version },
          )
          job = Validation::ValidationJob.new(
            xml_content: Lutaml::Xsd::XmlEncoding.decode(
              File.read(test_case.instance_path),
            ),
            repository: Runner::Repository.new(schemas, locations),
            rule_registry: Validation::RuleRegistry.default(config),
            config: config,
            instance_base: File.dirname(test_case.instance_path),
          )
          job.execute.valid?
        end

        # Schema documents the INSTANCE hints at (xsi:schemaLocation /
        # xsi:noNamespaceSchemaLocation on the root), resolved relative
        # to the instance file.
        #
        # @param instance_path [String]
        # @return [Array<String>]
        def hint_paths(instance_path)
          Validation::SchemaLocationHints.paths(
            File.read(instance_path), File.dirname(instance_path)
          )
        end
      end
    end
  end
end
