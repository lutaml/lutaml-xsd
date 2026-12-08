# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd/conformance/w3c_suite"
require "fileutils"
require "tmpdir"

RSpec.describe Lutaml::Xsd::Conformance::W3CSuite, "suite setup" do
  describe ".set_up?" do
    it "is false for an uninitialized submodule path (an empty directory)" do
      Dir.mktmpdir do |dir|
        expect(described_class.set_up?(dir)).to be(false)
      end
    end

    it "is false for a missing path" do
      missing = File.join(Dir.tmpdir, "lutaml-xsd-no-such-suite")

      expect(described_class.set_up?(missing)).to be(false)
    end

    it "is true once the suite is checked out" do
      Dir.mktmpdir do |dir|
        FileUtils.touch(File.join(dir, "00COPYRIGHT"))

        expect(described_class.set_up?(dir)).to be(true)
      end
    end
  end

  describe ".pinned?" do
    it "accepts the commit PINNED_SHA names" do
      expect(described_class.pinned?(described_class::PINNED_SHA)).to be(true)
    end

    it "rejects any other commit" do
      expect(described_class.pinned?("0" * 40)).to be(false)
      expect(described_class.pinned?(nil)).to be(false)
    end
  end

  describe ".submodule_checkout?" do
    it "is true for a checkout with both .git and .gitmodules" do
      Dir.mktmpdir do |dir|
        FileUtils.touch(File.join(dir, ".git"))
        FileUtils.touch(File.join(dir, ".gitmodules"))

        expect(described_class.submodule_checkout?(dir)).to be(true)
      end
    end

    it "is false for a packaged gem (gitmodules without .git)" do
      Dir.mktmpdir do |dir|
        FileUtils.touch(File.join(dir, ".gitmodules"))

        expect(described_class.submodule_checkout?(dir)).to be(false)
      end
    end

    it "is false for a checkout without .gitmodules" do
      Dir.mktmpdir do |dir|
        FileUtils.touch(File.join(dir, ".git"))

        expect(described_class.submodule_checkout?(dir)).to be(false)
      end
    end
  end

  describe "the vendor/xsdtests submodule" do
    it "records the commit PINNED_SHA names" do
      root = described_class::REPO_ROOT
      skip "not a git checkout" unless
        File.exist?(File.join(root, ".gitmodules"))

      entry = IO.popen(
        ["git", "-C", root, "ls-tree", "HEAD", described_class::SUBMODULE_PATH],
        &:read
      ).split

      expect(entry[2]).to start_with(described_class::PINNED_SHA)
    end
  end

  describe ".set_up!" do
    it "leaves a checked-out suite in place" do
      skip "vendor/xsdtests not checked out" unless described_class.set_up?

      expect { described_class.set_up! }.not_to(change { described_class.suite_sha })
    end
  end
end
