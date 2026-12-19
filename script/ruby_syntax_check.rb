#!/usr/bin/env ruby
# frozen_string_literal: true

# Syntax-check every Ruby source file with the running Ruby interpreter.
# Used by the legacy Ruby (3.0/3.1) CI compatibility lanes.
require "rbconfig"

ROOT = File.expand_path("..", __dir__)
FILES = Dir.chdir(ROOT) do
  files = Dir.glob("{lib,spec,exe,script,benchmark}/**/*.rb")
  files << "Rakefile" if File.exist?("Rakefile")
  files << "lutaml-xsd.gemspec" if File.exist?("lutaml-xsd.gemspec")
  files << "exe/lutaml-xsd" if File.exist?("exe/lutaml-xsd")
  files << "script/axe_audit" if File.exist?("script/axe_audit")
  files.uniq.sort
end

failures = FILES.reject do |relative|
  system(RbConfig.ruby, "-c", File.join(ROOT, relative),
         out: File::NULL, err: File::NULL)
end

if failures.empty?
  puts "Ruby syntax OK: #{FILES.size} files (#{RUBY_VERSION})"
else
  abort "Ruby syntax failures (#{RUBY_VERSION}):\n  #{failures.join("\n  ")}"
end
