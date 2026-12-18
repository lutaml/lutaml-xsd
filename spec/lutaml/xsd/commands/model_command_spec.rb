# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "lutaml/xsd"
require "lutaml/xsd/commands/model_command"

RSpec.describe Lutaml::Xsd::Commands::ModelCommand do
  it "writes one model file per target namespace" do
    Dir.mktmpdir do |dir|
      xsd_path = File.join(dir, "test.xsd")
      File.write(xsd_path, <<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   xmlns:tns="http://example.com/test"
                   targetNamespace="http://example.com/test">
          <xs:element name="person" type="tns:TPerson"/>
          <xs:complexType name="TPerson">
            <xs:sequence>
              <xs:element name="name" type="xs:string"/>
            </xs:sequence>
          </xs:complexType>
        </xs:schema>
      XSD
      package_path = File.join(dir, "test.lxr")
      repository = Lutaml::Xsd::SchemaRepository.new(files: [xsd_path])
      repository.parse.resolve
      repository.to_package(package_path, xsd_mode: :include_all,
                                          resolution_mode: :resolved,
                                          serialization_format: :marshal)

      output_dir = File.join(dir, "models")
      described_class.new(package_path, { output: output_dir }).run

      model_file = File.join(output_dir, "test.rb")
      expect(File.exist?(model_file)).to be(true)
      source = File.read(model_file)
      expect(source).to include("class TPerson < Lutaml::Model::Serializable")
      expect(source).to include("attribute :name, :string")
    end
  end

  it "errors without an output directory" do
    command = described_class.new("missing.lxr", {})
    expect { command.run }.to raise_error(Lutaml::Xsd::CommandError)
  end
end
