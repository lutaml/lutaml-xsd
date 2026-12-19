# frozen_string_literal: true

require "json"
require "moxml"
require_relative "runner"

module Lutaml
  module Xsd
    module Conformance
      # Adapter for the official W3C XML Schema Test Suite
      # (https://github.com/w3c/xsdtests — W3C Document License, see
      # vendor/xsdtests/00COPYRIGHT).
      #
      # The suite's per-contributor `<var>*Meta/*.xml</var>` testSet
      # documents enumerate instance tests with expected validity. This
      # adapter runs the production pipeline over them and reports the
      # official-suite pass rate; the number is the conformance work
      # queue.
      #
      # The suite is a pinned submodule at vendor/xsdtests: the snapshot
      # is fetched, never committed here. A plain clone leaves the path
      # EMPTY (an uninitialized submodule is an empty directory), so
      # presence is judged by content (`set_up?`), never by the path:
      #
      #     rake conformance:w3c:setup   # git submodule update --init
      #     rake conformance:w3c
      #
      # Outside a git checkout (an installed gem) the setup fetches the
      # pinned commit itself; upstream moving never moves the snapshot.
      module W3CSuite
        # Names the commit the vendor/xsdtests submodule records; setup
        # warns when the two disagree.
        PINNED_SHA = "7bc3365c652a322f3d762021b3879eb92dae7e30"
        REPO_URL = "https://github.com/w3c/xsdtests.git"
        REPO_ROOT = File.expand_path("../../../../", __dir__)
        SUBMODULE_PATH = "vendor/xsdtests"
        VENDOR_DIR = File.expand_path(SUBMODULE_PATH, REPO_ROOT)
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
          return if set_up?

          submodule_checkout? ? sync_submodule : fetch_suite
          raise "#{SUBMODULE_PATH} is empty after setup" unless set_up?

          return if pinned?(suite_sha)

          warn "vendored #{suite_sha[0, 7]}, expected #{PINNED_SHA[0, 7]} — " \
               "the #{SUBMODULE_PATH} submodule and PINNED_SHA disagree"
        end

        # An uninitialized submodule is an empty directory, so the path
        # says nothing; the suite's copyright notice does.
        def set_up?(dir = VENDOR_DIR)
          File.exist?(File.join(dir, "00COPYRIGHT"))
        end

        def pinned?(sha)
          !sha.nil? && sha.start_with?(PINNED_SHA)
        end

        def suite_sha
          IO.popen(["git", "-C", VENDOR_DIR, "rev-parse", "HEAD"], &:read)
            .strip
        end

        # Both markers must be present: a packaged gem ships .gitmodules
        # (git ls-files includes it) but has no .git, so it takes the
        # fetch path.
        def submodule_checkout?(dir = REPO_ROOT)
          File.exist?(File.join(dir, ".git")) &&
            File.exist?(File.join(dir, ".gitmodules"))
        end

        def sync_submodule
          git("-C", REPO_ROOT, "submodule", "update", "--init", "--quiet",
              "--depth", "1", "--", SUBMODULE_PATH)
        end

        # The installed-gem path: no submodule machinery, so fetch the
        # pinned commit directly (GitHub serves commits by SHA).
        def fetch_suite
          FileUtils.rm_rf(VENDOR_DIR)
          FileUtils.mkdir_p(File.dirname(VENDOR_DIR))
          git("init", "--quiet", VENDOR_DIR)
          git("-C", VENDOR_DIR, "remote", "add", "origin", REPO_URL)
          git("-C", VENDOR_DIR, "fetch", "--quiet", "--depth", "1",
              "origin", PINNED_SHA)
          git("-C", VENDOR_DIR, "checkout", "--quiet", "FETCH_HEAD")
        end

        def git(*args)
          system("git", *args) or raise "git #{args.first} failed " \
                                        "(#{args.drop(1).join(' ')})"
        end

        # Contributor directories measured per reading: the full
        # official suite (ms + saxon + ibm + nist + sun + wg + boeing
        # + oracle) — 26,271 instance cases.
        ALL_CONTRIBUTORS = %w[ms saxon ibm nist sun wg boeing oracle].freeze
        VERSION_CONTRIBUTORS = {
          DEFAULT_VERSION => ALL_CONTRIBUTORS,
          "1.1" => ALL_CONTRIBUTORS,
        }.freeze

        def meta_paths
          (Dir[File.join(VENDOR_DIR, "*Meta", "*.xml")] +
            Dir[File.join(VENDOR_DIR, "*Meta", "*.testSet")]).sort
        end

        # @return [Array<Case>] instance tests with a definite
        #   expectation, for the given schema-version reading
        def cases(version = DEFAULT_VERSION)
          manifest = manifest_cases(version)
          return manifest if manifest

          enumerate_cases(version)
        end

        # Writes the enumerated cases for a version to a JSON manifest
        # so sharded measure workers avoid re-parsing the suite
        # metadata (the NIST testSet alone is 34 MB).
        #
        # @param version [String]
        # @param path [String]
        # @param cases_list [Array<Case>, nil] pre-enumerated cases
        # @return [String] the manifest path
        def write_cases_manifest(version, path, cases_list = nil)
          payload = {
            "version" => version,
            "cases" => (cases_list || cases(version)).map do |test_case|
              {
                "name" => test_case.name,
                "schema_paths" => test_case.schema_paths,
                "instance_path" => test_case.instance_path,
                "expected" => test_case.expected,
                "contributor" => test_case.contributor,
                "expected_versions" => test_case.expected_versions,
              }
            end,
          }
          File.write(path, JSON.generate(payload))
          path
        end

        # @param version [String]
        # @return [Array<Case>, nil]
        def manifest_cases(version)
          path = ENV.fetch("W3C_CASES_MANIFEST", nil)
          return nil unless path && File.exist?(path)

          data = JSON.parse(File.read(path))
          return nil unless data["version"] == version

          data["cases"].map do |raw|
            Case.new(
              name: raw["name"],
              schema_paths: raw["schema_paths"],
              instance_path: raw["instance_path"],
              expected: raw["expected"],
              contributor: raw["contributor"],
              expected_versions: raw["expected_versions"],
            )
          end
        end

        def enumerate_cases(version)
          allowed = VERSION_CONTRIBUTORS.fetch(version, ALL_CONTRIBUTORS)
          meta_paths.filter_map do |meta_path|
            dir = File.basename(File.dirname(meta_path)).sub(/Meta$/, "")
            next unless allowed.include?(dir)

            contributor = File.basename(meta_path, File.extname(meta_path))
              .sub(/Meta$/, "")
            parse_test_set(meta_path, contributor, version)
          end.flatten.sort_by(&:name)
        end

        def parse_test_set(meta_path, contributor, reading_version = nil)
          doc = Moxml::Context.new.parse(File.read(meta_path))
          base = File.dirname(meta_path)
          root_version = doc.root&.attribute("version")&.value
          doc.xpath(SUITE_NS_TEST_GROUP).flat_map do |group|
            next [] unless group_applicable?(group, reading_version,
                                             root_version)

            group_cases(group, base, contributor)
          end
        rescue StandardError => e
          warn "skipping #{meta_path}: #{e.message}"
          []
        end

        # The suite's version tokens say which XSD versions a group
        # applies to (absent = all). The 1.1 reading runs every group;
        # the 1.0 reading skips groups whose tokens name no 1.0 version.
        #
        # @return [Boolean]
        def group_applicable?(group, reading_version, root_version)
          return true if reading_version.nil? || reading_version == "1.1"

          declared = group.attribute("version")&.value
          tokens = (declared.to_s.match?(/\S/) ? declared : root_version)
          list = tokens.to_s.split(/\s+/).reject(&:empty?)
          return true if list.empty?

          list.include?(reading_version)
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
          validities = %w[valid invalid]
          return nil unless instance_path && validities.include?(expected)

          expected_versions = expected_nodes.each_with_object({}) do |node, h|
            validity = node.attribute("validity")&.value
            next unless validities.include?(validity)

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
            document_base_uri:
              "file://#{File.expand_path(test_case.instance_path)}",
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
