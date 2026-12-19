# frozen_string_literal: true

require "spec_helper"

RSpec.describe Lutaml::Xsd::PackageConflictResolver do
  def build_package_source(package_path, priority, conflict_resolution)
    config = Lutaml::Xsd::BasePackageConfig.new(
      package: package_path,
      priority: priority,
      conflict_resolution: conflict_resolution,
    )
    Lutaml::Xsd::PackageSource.new(
      package_path: package_path,
      config: config,
      repository: Lutaml::Xsd::SchemaRepository.new,
    )
  end

  let(:source1) { build_package_source("pkg1.lxr", 0, "keep") }
  let(:source2) { build_package_source("pkg2.lxr", 10, "override") }
  let(:source3) { build_package_source("pkg3.lxr", 5, "error") }

  let(:empty_report) do
    Lutaml::Xsd::ConflictReport.new(
      namespace_conflicts: [],
      type_conflicts: [],
      schema_conflicts: [],
      package_info: [],
    )
  end

  let(:report_with_conflicts) do
    Lutaml::Xsd::ConflictReport.new(
      namespace_conflicts: [
        Lutaml::Xsd::Conflicts::NamespaceConflict.new(
          namespace_uri: "http://example.com/ns",
          package_paths: ["pkg1.lxr", "pkg2.lxr"],
          priorities: [0, 10],
        ),
      ],
      type_conflicts: [],
      schema_conflicts: [],
      package_info: [],
    )
  end

  describe "#initialize" do
    it "accepts conflict report and package sources" do
      resolver = described_class.new(empty_report, [source1, source2])

      expect(resolver.conflict_report).to eq(empty_report)
      expect(resolver.package_sources).to eq([source1, source2])
    end

    it "sorts package sources by priority" do
      resolver = described_class.new(empty_report, [source2, source1])

      # Should be sorted by priority (0 < 10)
      expect(resolver.package_sources).to eq([source1, source2])
    end
  end

  describe "#resolve" do
    context "with no conflicts" do
      it "returns sorted package sources" do
        resolver = described_class.new(empty_report,
                                       [source2, source1])
        result = resolver.resolve

        expect(result).to eq([source1, source2])
      end

      it "does not raise error even with error strategy" do
        resolver = described_class.new(empty_report, [source3])

        expect { resolver.resolve }.not_to raise_error
      end
    end

    context "with conflicts and 'keep' strategy" do
      it "returns sorted sources" do
        resolver = described_class.new(report_with_conflicts,
                                       [source1, source2])
        result = resolver.resolve

        expect(result).to eq([source1, source2])
      end
    end

    context "with conflicts and 'override' strategy" do
      it "returns sorted sources" do
        resolver = described_class.new(report_with_conflicts,
                                       [source1, source2])
        result = resolver.resolve

        expect(result).to eq([source1, source2])
      end
    end

    context "with conflicts and 'error' strategy" do
      it "raises PackageMergeError" do
        resolver = described_class.new(report_with_conflicts, [source3])

        expect do
          resolver.resolve
        end.to raise_error(Lutaml::Xsd::PackageMergeError) do |error|
          expect(error.message).to include("Conflicts detected with 'error' resolution strategy")
          expect(error.conflict_report).to eq(report_with_conflicts)
          expect(error.error_strategy_sources).to eq([source3])
        end
      end

      it "includes conflict report in error" do
        resolver = described_class.new(report_with_conflicts, [source3])

        expect { resolver.resolve }.to raise_error do |error|
          expect(error.conflict_report.has_conflicts?).to be true
          expect(error.conflict_report.namespace_conflicts.size).to eq(1)
        end
      end
    end

    context "with mixed strategies and conflicts" do
      it "raises error if any source has error strategy" do
        resolver = described_class.new(
          report_with_conflicts,
          [source1, source3, source2],
        )

        expect { resolver.resolve }.to raise_error(Lutaml::Xsd::PackageMergeError)
      end
    end
  end

  describe "#resolve_conflict" do
    let(:namespace_conflict) do
      Lutaml::Xsd::Conflicts::NamespaceConflict.from_sources(
        namespace_uri: "http://example.com/ns",
        sources: [source1, source2],
      )
    end

    let(:type_conflict) do
      Lutaml::Xsd::Conflicts::TypeConflict.from_sources(
        namespace_uri: "http://example.com/ns",
        type_name: "PersonType",
        sources: [source1, source2],
      )
    end

    let(:schema_conflict) do
      Lutaml::Xsd::Conflicts::SchemaConflict.new(
        schema_basename: "person.xsd",
        source_files: [
          Lutaml::Xsd::Conflicts::SchemaFileSource.new(
            package_path: "pkg1.lxr",
            schema_file: "schemas/person.xsd",
            priority: 0,
          ),
          Lutaml::Xsd::Conflicts::SchemaFileSource.new(
            package_path: "pkg2.lxr",
            schema_file: "xsd/person.xsd",
            priority: 10,
          ),
        ],
      )
    end

    context "with namespace conflict" do
      it "resolves using 'keep' strategy (first wins)" do
        resolver = described_class.new(empty_report,
                                       [source1, source2])
        winner = resolver.resolve_conflict(namespace_conflict)

        expect(winner).to eq(source1)
      end

      it "resolves using 'override' strategy (last wins)" do
        override1 = build_package_source("pkg1.lxr", 0, "override")
        override2 = build_package_source("pkg2.lxr", 10, "override")

        conflict = Lutaml::Xsd::Conflicts::NamespaceConflict.from_sources(
          namespace_uri: "http://example.com/ns",
          sources: [override1, override2],
        )

        resolver = described_class.new(empty_report,
                                       [override1, override2])
        winner = resolver.resolve_conflict(conflict)

        expect(winner).to eq(override2)
      end
    end

    context "with type conflict" do
      it "resolves using priority and strategy" do
        resolver = described_class.new(empty_report,
                                       [source1, source2])
        winner = resolver.resolve_conflict(type_conflict)

        expect(winner).to eq(source1)
      end
    end

    context "with schema conflict" do
      it "resolves using priority from source files" do
        resolver = described_class.new(empty_report,
                                       [source1, source2])
        winner = resolver.resolve_conflict(schema_conflict)

        expect(winner).to eq(source1)
      end
    end

    context "with error strategy" do
      it "raises PackageMergeError" do
        conflict_with_error = Lutaml::Xsd::Conflicts::NamespaceConflict.from_sources(
          namespace_uri: "http://example.com/ns",
          sources: [source3],
        )

        resolver = described_class.new(report_with_conflicts, [source3])

        expect do
          resolver.resolve_conflict(conflict_with_error)
        end.to raise_error(
          Lutaml::Xsd::PackageMergeError,
          /Conflict with 'error' strategy/,
        )
      end
    end
  end

  describe "resolution priority" do
    it "uses lowest priority number as highest priority" do
      sources = [
        build_package_source("pkg100.lxr", 100, "keep"),
        build_package_source("pkg1.lxr", 1, "keep"),
        build_package_source("pkg50.lxr", 50, "keep"),
      ]

      resolver = described_class.new(empty_report, sources)
      sorted = resolver.package_sources

      expect(sorted.map(&:priority)).to eq([1, 50, 100])
    end
  end
end
