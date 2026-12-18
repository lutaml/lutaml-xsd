# frozen_string_literal: true

# SOTA-2027 performance baseline: representative corpora for parse,
# validation, SPA generation and serialization.
#
#   bundle exec ruby benchmark/sota.rb
#
require "tmpdir"
require "lutaml/xsd"

def rss_kb
  IO.popen(["ps", "-o", "rss=", "-p", Process.pid.to_s], &:read).to_i
rescue StandardError
  0
end

def measure(label, iterations: 1, &block)
  GC.start
  before = rss_kb
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  iterations.times(&block)
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  after = rss_kb
  puts format("%-40s %10.1f ms/op  rss_delta=%+d KB",
              label, elapsed / iterations * 1000, after - before)
rescue StandardError => e
  puts format("%-40s SKIPPED (%s: %s)", label, e.class,
              e.message.lines.first&.strip)
end

root = File.expand_path("..", __dir__)
Dir.chdir(root)

# 1. Full-include corpus (converted rng/bsi grammar snapshot, when
# present; regenerate with `rake benchmark:engines`).
full_corpus = File.expand_path("tmp/bench_corpus.xsd")
if File.exist?(full_corpus)
  full_xsd = File.read(full_corpus)
  full_schema = nil
  measure("full_include_schema_parse", iterations: 2) do
    full_schema = Lutaml::Xml::Schema::Xsd.parse(full_xsd)
  end
  measure("full_include_schema_to_xml", iterations: 2) do
    full_schema.to_xml
  end
end

# 2. 100+ schema package (120 generated single-type schemas; isolates
# repository parse/resolve scaling from network imports).
measure("package_120_schemas_parse_resolve", iterations: 1) do
  Dir.mktmpdir("sota-corpus") do |dir|
    files = (1..120).map do |index|
      path = File.join(dir, "schema_#{index}.xsd")
      File.write(path, <<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="http://example.com/ns#{index}"
                   xmlns:tns="http://example.com/ns#{index}">
          <xs:element name="root#{index}" type="tns:Root#{index}Type"/>
          <xs:complexType name="Root#{index}Type">
            <xs:sequence>
              <xs:element name="value" type="xs:string"/>
            </xs:sequence>
          </xs:complexType>
        </xs:schema>
      XSD
      path
    end
    repo = Lutaml::Xsd::SchemaRepository.new(files: files)
    repo.parse.resolve
    raise "expected 120 schemas, got #{repo.all_schemas.size}" unless
      repo.all_schemas.size == 120
  end
end

# 3. Validation hot path: cached compiled engine context across
# repeated validate calls.
validator = Lutaml::Xsd::Validation::Validator.new(
  Lutaml::Xsd::SchemaRepository.from_package("examples/01-simple/simple.lxr"),
)
instance = File.read("examples/validation/sample_schemas/person_valid.xml")
validator.validate(instance) # warm lazy compiled-engine cache
measure("validator_cached_engine_validate", iterations: 10) do
  validator.validate(instance)
end
validator.close

# 4. Metaschema parse/serialization and SPA generation (122 types).
metaschema_xsd = File.read("spec/fixtures/metaschema.xsd")
metaschema = nil
measure("metaschema_parse", iterations: 2) do
  metaschema = Lutaml::Xml::Schema::Xsd.parse(metaschema_xsd)
end
measure("metaschema_to_xml", iterations: 2) do
  metaschema.to_xml
end

if File.exist?("frontend/dist/app.iife.js")
  package = Lutaml::Xsd::SchemaRepositoryPackage.load(
    "examples/04-metaschema/metaschema.lxr",
  )
  measure("spa_generate_metaschema", iterations: 1) do
    Dir.mktmpdir("sota-spa") do |dir|
      out = File.join(dir, "docs.html")
      Lutaml::Xsd::Spa::Generator.new(
        package, out, mode: "inlined"
      ).generate
      raise "missing SPA output" unless File.exist?(out)
    end
  end
else
  puts "spa_generate_metaschema                   SKIPPED (frontend/dist missing)"
end
