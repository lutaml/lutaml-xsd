# frozen_string_literal: true

require "coverage"
require "fileutils"
require "json"

# Zero-dependency line-coverage reporter for the full RSpec suite
# (COVERAGE=1). Writes per-file line hit arrays plus a summary so
# multiple chunk runs can be merged by script/coverage_check.rb.
module CoverageReporter
  ROOT = File.expand_path("../..", __dir__)
  LIB_ROOT = File.join(ROOT, "lib")
  DEFAULT_OUTPUT = File.join(ROOT, "tmp", "coverage", "coverage.json")

  module_function

  def start
    Coverage.start(lines: true)
  end

  def write_report
    files = collect_files(Coverage.result)
    report = summary(files).merge("files" => files)
    FileUtils.mkdir_p(File.dirname(output_path))
    File.write(output_path, JSON.pretty_generate(report))
    puts format("Coverage: %.2f%% (%d/%d lines across %d files) -> %s",
                report["line_percent"], report["covered_lines"],
                report["executable_lines"], files.size, output_path)
  rescue StandardError => e
    warn "CoverageReporter: #{e.class}: #{e.message}"
  end

  def collect_files(result)
    files = {}
    result.each do |path, entry|
      expanded = File.expand_path(path)
      next unless expanded.start_with?("#{LIB_ROOT}/")

      lines = entry.is_a?(Hash) ? entry[:lines] : entry
      next unless lines

      relative = expanded.delete_prefix("#{ROOT}/")
      files[relative] = lines.map { |hit| hit&.to_i }
    end
    files
  end

  def summary(files)
    covered = 0
    executable = 0
    files.each_value do |lines|
      lines.each do |hit|
        next if hit.nil?

        executable += 1
        covered += 1 if hit.positive?
      end
    end
    percent = executable.zero? ? 0.0 : (covered * 100.0 / executable).round(2)
    {
      "line_percent" => percent,
      "covered_lines" => covered,
      "executable_lines" => executable,
      "files_count" => files.size,
    }
  end

  def output_path
    if ENV["COVERAGE_OUTPUT"]
      File.expand_path(ENV["COVERAGE_OUTPUT"], ROOT)
    else
      DEFAULT_OUTPUT
    end
  end
end
