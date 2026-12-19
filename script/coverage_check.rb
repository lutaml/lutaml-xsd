#!/usr/bin/env ruby
# frozen_string_literal: true

# Merge coverage reports written by spec/support/coverage_reporter.rb and
# enforce config/coverage_baseline.json. Run the specs with COVERAGE=1 first.
#
#   bundle exec rake coverage:run
#   bundle exec rake coverage:check
#
# Chunked runs can write multiple files via COVERAGE_OUTPUT=tmp/coverage/chunk-N.json;
# this script merges every JSON report in the coverage directory.

require "json"
require "fileutils"

ROOT = File.expand_path("..", __dir__)
DEFAULT_DIR = File.join(ROOT, "tmp", "coverage")
BASELINE = File.join(ROOT, "config", "coverage_baseline.json")

def report_paths(report_files, dir)
  return report_files unless report_files.empty?

  Dir.glob(File.join(dir, "*.json"))
end

def merge_files(files, merged)
  files.each do |path, counts|
    target = merged[path] ||= []
    counts.each_with_index do |hit, index|
      if target.length <= index
        target.concat(Array.new(index - target.length + 1))
      end
      next if hit.nil?

      target[index] = (target[index] || 0) + hit
    end
  end
end

def summarize(merged)
  covered = 0
  executable = 0
  merged.each_value do |line_counts|
    line_counts.each do |hit|
      next if hit.nil?

      executable += 1
      covered += 1 if hit.positive?
    end
  end
  percent = executable.zero? ? 0.0 : (covered * 100.0 / executable).round(2)
  [covered, executable, percent]
end

args = ARGV.dup
update_baseline = args.delete("--update-baseline") ? true : false
dir = DEFAULT_DIR
dir_flag = args.index("--dir")
if dir_flag
  dir = File.expand_path(args[dir_flag + 1], ROOT)
  args.delete_at(dir_flag)
  args.delete_at(dir_flag)
end

paths = report_paths(args, dir)
if paths.empty?
  abort "coverage_check: no coverage reports in #{dir}. " \
        "Run `COVERAGE=1 bundle exec rspec` first."
end

merged = {}
paths.each do |path|
  report = JSON.parse(File.read(path))
  merge_files(report.fetch("files", {}), merged)
end

covered, executable, percent = summarize(merged)
puts format("Coverage: %.2f%% (%d/%d executable lines across %d files from %d report(s))",
            percent, covered, executable, merged.size, paths.size)

if update_baseline
  FileUtils.mkdir_p(File.dirname(BASELINE))
  payload = JSON.pretty_generate(
    "line_percent" => percent,
    "covered_lines" => covered,
    "executable_lines" => executable,
    "files_count" => merged.size,
  )
  File.write(BASELINE, "#{payload}\n")
  puts "Baseline written: #{BASELINE} (#{percent}%)"
  exit 0
end

unless File.exist?(BASELINE)
  abort "coverage_check: missing baseline #{BASELINE} " \
        "(create it with --update-baseline)"
end

minimum = JSON.parse(File.read(BASELINE)).fetch("line_percent").to_f
if percent < minimum
  abort format("coverage_check: FAIL — %.2f%% is below the baseline %.2f%%",
               percent, minimum)
end

puts format("coverage_check: PASS — %.2f%% >= baseline %.2f%%",
            percent, minimum)
