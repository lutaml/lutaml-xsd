#!/usr/bin/env ruby
# frozen_string_literal: true

# Generate the SPA HTML fixtures consumed by the frontend Puppeteer tests:
#   tmp/metaschema_spa.html  (graphs view over examples/04-metaschema)
#   tmp/diff_spa.html        (diff view over spec/fixtures/schema_diff v1→v2)
#
# Requires frontend/dist (run `cd frontend && npm ci && npm run build` first).
require "fileutils"
require "tmpdir"
require "lutaml/xsd"

ROOT = File.expand_path("..", __dir__)
Dir.chdir(ROOT)
FileUtils.mkdir_p("tmp")

def build_package(version, path)
  files = Dir.glob(File.join(ROOT, "spec/fixtures/schema_diff", version,
                             "*.xsd"))
  repo = Lutaml::Xsd::SchemaRepository.new(files: files)
  repo.parse.resolve
  repo.to_package(
    path,
    xsd_mode: :include_all,
    resolution_mode: :resolved,
    serialization_format: :parse,
  )
  path
end

metaschema_package = Lutaml::Xsd::SchemaRepositoryPackage.load(
  File.join(ROOT, "examples", "04-metaschema", "metaschema.lxr"),
)
Lutaml::Xsd::Spa::Generator.new(
  metaschema_package,
  File.join(ROOT, "tmp", "metaschema_spa.html"),
  mode: "inlined",
).generate

Dir.mktmpdir do |dir|
  old_path = build_package("v1", File.join(dir, "v1.lxr"))
  new_path = build_package("v2", File.join(dir, "v2.lxr"))
  old_package = Lutaml::Xsd::SchemaRepositoryPackage.load(old_path)
  new_package = Lutaml::Xsd::SchemaRepositoryPackage.load(new_path)
  diff = Lutaml::Xsd::SchemaDiff.new(
    old_package.load_repository, new_package.load_repository
  ).diff
  Lutaml::Xsd::Spa::Generator.new(
    new_package,
    File.join(ROOT, "tmp", "diff_spa.html"),
    mode: "inlined",
    diff_changeset: diff,
  ).generate
end

puts "Generated tmp/metaschema_spa.html and tmp/diff_spa.html"
