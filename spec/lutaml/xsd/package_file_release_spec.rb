# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "fileutils"
require "tmpdir"

RSpec.describe Lutaml::Xsd::SchemaRepositoryPackage, ".load" do
  # Entries read through a block-less get_input_stream kept the package's
  # zip input streams open, so a directory holding a loaded package could
  # not be removed on Windows (Errno::EACCES from the tmpdir cleanup of
  # the SPA --diff spec, where the previous-version package is loaded).
  let(:source_package) do
    File.expand_path("../../../examples/04-metaschema/metaschema.lxr",
                     __dir__)
  end

  it "releases the package file so its directory can be removed after loading" do
    dir = Dir.mktmpdir("lutaml_xsd_package_release")
    package_path = File.join(dir, "metaschema.lxr")
    FileUtils.cp(source_package, package_path)

    described_class.load(package_path)

    expect { FileUtils.remove_entry(dir) }.not_to raise_error
  end
end
