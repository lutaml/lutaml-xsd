# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "lutaml/xsd"

RSpec.describe "repository-scoped schema storage" do
  def write_schema(dir, name)
    path = File.join(dir, "#{name}.xsd")
    File.write(path, <<~XSD)
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 targetNamespace="http://example.com/#{name}"
                 xmlns:tns="http://example.com/#{name}">
        <xs:complexType name="#{name.capitalize}Type">
          <xs:sequence>
            <xs:element name="value" type="xs:string"/>
          </xs:sequence>
        </xs:complexType>
      </xs:schema>
    XSD
    path
  end

  it "keeps adjacent repositories isolated from the global cache" do
    Dir.mktmpdir do |dir|
      a_path = write_schema(dir, "alpha")
      b_path = write_schema(dir, "beta")
      first = Lutaml::Xsd::SchemaRepository.new(files: [a_path])
      second = Lutaml::Xsd::SchemaRepository.new(files: [b_path])
      first.parse.resolve
      second.parse.resolve

      expect(first.all_schemas.values.map(&:target_namespace))
        .to eq(["http://example.com/alpha"])
      expect(second.all_schemas.values.map(&:target_namespace))
        .to eq(["http://example.com/beta"])
      expect(first.find_type("{http://example.com/alpha}AlphaType").resolved?)
        .to be(true)
      expect(first.find_type("{http://example.com/beta}BetaType").resolved?)
        .to be(false)
    end
  end

  it "does not bleed schemas across concurrent repository parses" do
    Dir.mktmpdir do |dir|
      paths = (1..4).map { |i| write_schema(dir, "ns#{i}") }
      repos = paths.map { |path| Lutaml::Xsd::SchemaRepository.new(files: [path]) }
      threads = repos.map do |repo|
        Thread.new do
          repo.parse.resolve
          repo
        end
      end
      threads.each(&:join)

      repos.each_with_index do |repo, index|
        namespaces = repo.all_schemas.values.map(&:target_namespace)
        expect(namespaces).to eq(["http://example.com/ns#{index + 1}"])
        expect(repo.find_type("{http://example.com/ns#{index + 1}}Ns#{index + 1}Type").resolved?)
          .to be(true)
        other = ((index + 1) % 4) + 1
        expect(repo.find_type("{http://example.com/ns#{other}}Ns#{other}Type").resolved?)
          .to be(false)
      end
    end
  end
end
