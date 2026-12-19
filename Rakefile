# frozen_string_literal: true

require "bundler/gem_tasks"
require "open3"
require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)

require "rubocop/rake_task"

RuboCop::RakeTask.new

namespace :deps do
  desc "Fail when Gemfile.lock resolution drifts from Gemfile/gemspec"
  task :lockfile_check do
    fresh, status = Bundler.with_unbundled_env do
      Open3.capture2("bundle", "lock", "--print")
    end
    unless status.success? && !fresh.empty?
      abort("deps:lockfile_check failed: could not resolve the Gemfile")
    end
    committed = File.exist?("Gemfile.lock") ? File.read("Gemfile.lock") : ""

    signature = lambda do |text|
      parsed = Bundler::LockfileParser.new(text)
      {
        dependencies: parsed.dependencies.keys.sort,
        # name→version only: platform variant/listing noise differs
        # across environments (and bundler generations) and is not the
        # behavior contract we guard.
        versions: parsed.specs.map do |s|
          "#{s.name} #{s.version}"
        end.uniq.sort,
      }
    end

    fresh_sig = signature.call(fresh)
    committed_sig = signature.call(committed)

    if fresh_sig != committed_sig
      deltas = fresh_sig.keys.flat_map do |key|
        (fresh_sig[key] - committed_sig[key]).map { |v| "fresh-only #{key}: #{v}" } +
          (committed_sig[key] - fresh_sig[key]).map { |v| "lock-only #{key}: #{v}" }
      end
      warn <<~MSG
        Gemfile.lock is out of sync with the current Gemfile/gemspec.
        A fresh resolution differs from the committed lockfile — run
        `bundle install` locally and commit the updated Gemfile.lock.
        (Unlocked CI resolutions have shipped silent dependency behavior
        changes before, e.g. rng 0.3.8; the lockfile is the contract.)
      MSG
      deltas.first(20).each { |line| warn "  #{line}" }
      abort("deps:lockfile_check failed")
    end
  end
end

task default: %i[deps:lockfile_check spec rubocop]

namespace :conformance do
  desc "Run the conformance corpus and write tmp/conformance_report.md"
  task :run do
    require "lutaml/xsd"
    require_relative "lib/lutaml/xsd/conformance/runner"

    runner = Lutaml::Xsd::Conformance::Runner.new(
      File.join(__dir__, "spec", "conformance", "cases"),
    )
    results = runner.run
    report = runner.report(results)
    puts report
    FileUtils.mkdir_p(File.join(__dir__, "tmp"))
    File.write(File.join(__dir__, "tmp", "conformance_report.md"),
               "# Conformance report\n\n```\n#{report}\n```\n")
  end
end

desc "Run the conformance suite"
task conformance: "conformance:run"

# The conformance namespace accumulates the suite/ride/ledger task
# bodies; splitting them into rakelib/ would scatter the setup
# dependency graph.
# rubocop:disable Metrics/BlockLength
namespace :conformance do
  desc "Ride check: probe the pinned train against the ride battery " \
       "(ADOPT/PIN BACK verdict; a full `conformance:w3c:run` remains " \
       "the adoption gate)"
  task ride: "conformance:w3c:setup" do
    require_relative "lib/lutaml/xsd/conformance/ride_battery"
    Lutaml::Xsd::Conformance::RideBattery.run!
  end

  desc "Run the pipeline over the official W3C suite instance tests"
  task w3c: "conformance:w3c:run"

  namespace :ledger do
    version = -> {
      ENV.fetch("LEDGER_VERSION",
                Lutaml::Xsd::Conformance::Ledger::DEFAULT_VERSION)
    }

    desc "Regenerate the committed baseline ledger from the current tmp/ " \
         "measure (LEDGER_VERSION=1.1 selects the 1.1 baseline)"
    task :generate do
      require_relative "lib/lutaml/xsd/conformance/ledger"
      v = version.call
      snapshot = Lutaml::Xsd::Conformance::Ledger.regenerate!(v)
      puts "baseline written (#{v}): #{snapshot['passed']}/#{snapshot['total']} " \
           "(#{snapshot['failures'].size} failures, " \
           "#{snapshot['excluded'].size} excluded) at " \
           "#{Lutaml::Xsd::Conformance::Ledger.paths(v).last}"
    end

    desc "Compare the current tmp/ measure against the committed " \
         "baseline (LEDGER_VERSION=1.1 selects the 1.1 baseline)"
    task :check do
      require_relative "lib/lutaml/xsd/conformance/ledger"
      Lutaml::Xsd::Conformance::Ledger.check!(version.call)
    end
  end

  namespace :w3c do
    desc "Check out the official W3C XML Schema Test Suite at its pinned " \
         "commit (the vendor/xsdtests submodule)"
    task :setup do
      require "lutaml/xsd"
      require_relative "lib/lutaml/xsd/conformance/w3c_suite"
      Lutaml::Xsd::Conformance::W3CSuite.set_up!
      puts "vendored #{Lutaml::Xsd::Conformance::W3CSuite.vendor_dir}"
    end

    desc "Run the pipeline over the official W3C suite instance tests " \
         "(W3C_SCHEMA_VERSION=1.1 selects the 1.1 expectations for " \
         "version-split cases; batch files land in tmp/w3c_batch_11/)"
    task run: "conformance:w3c:setup" do
      # One process per batch: lutaml-model's global schema cache grows
      # per parse and the full suite OOMs a single invocation.
      require "lutaml/xsd"
      require "json"
      require_relative "lib/lutaml/xsd/conformance/w3c_suite"
      version = ENV.fetch("W3C_SCHEMA_VERSION",
                          Lutaml::Xsd::Conformance::W3CSuite::DEFAULT_VERSION)
      out_dir = if version == Lutaml::Xsd::Conformance::W3CSuite::DEFAULT_VERSION
                  "tmp"
                else
                  File.join("tmp", "w3c_batch_#{version.tr('.', '')}")
                end
      FileUtils.mkdir_p(out_dir)
      all_cases = Lutaml::Xsd::Conformance::W3CSuite.cases(version)
      total = all_cases.size
      manifest = File.expand_path(
        File.join("tmp", "w3c_cases_#{version.tr('.', '_')}.json"),
      )
      Lutaml::Xsd::Conformance::W3CSuite.write_cases_manifest(
        version, manifest, all_cases
      )
      batch = 50
      # Batch processes are independent, so the measure shards across
      # worker processes (the engine is CPU-bound; processes bypass
      # the GVL). W3C_JOBS=1 restores the sequential run. The default
      # leaves headroom on the 8-performance-core dev machines.
      jobs = ENV.fetch("W3C_JOBS", "8").to_i
      offsets = Queue.new
      (0...total).step(batch) { |offset| offsets << offset }
      statuses = Queue.new
      # The batch child MUST ride the lockfile train: plain RbConfig.ruby
      # resolves the system gem set, which drifts ahead of the Gemfile
      # (a 0.6.31/0.8.196 measure read ~95 1.1 regressions off-train).
      # RUBYOPT -rbundler/setup pins the child to this Gemfile.
      child_env = {
        "RUBYOPT" => "-rbundler/setup",
        "BUNDLE_GEMFILE" => File.join(__dir__, "Gemfile"),
        "W3C_CASES_MANIFEST" => manifest,
      }
      workers = Array.new([jobs, 1].max) do
        Thread.new do
          while (offset = offsets.pop(true))
            ok = system(
              child_env,
              RbConfig.ruby, "-Ilib", "-e",
              "require 'lutaml/xsd'; " \
              "require 'lutaml/xsd/conformance/w3c_suite'; " \
              "require 'json'; " \
              "r = Lutaml::Xsd::Conformance::W3CSuite.measure(" \
              "offset: #{offset}, limit: #{batch}, " \
              "version: '#{version}'); " \
              "r[:failures] = r[:failures].map { |f| " \
              "{ name: f.name, expected: f.expected, " \
              "contributor: f.contributor } }; " \
              "File.write(File.join('#{out_dir}', " \
              "'w3c_batch_#{format('%05d', offset)}.json'), " \
              "JSON.generate(total: r[:total], passed: r[:passed], " \
              "failures: r[:failures], names: r[:names]))"
            )
            statuses << "#{offset}: #{ok ? 'ok' : 'CRASHED'}"
          end
        rescue ThreadError
          # queue drained — worker exits
        end
      end
      workers.each(&:join)
      drained = Array.new(statuses.size) { statuses.pop(true) }
      puts "batches (#{jobs} jobs): #{drained.size}" \
           " — #{drained.map { |s| s.split(': ').first }.sort.join(', ')}"
    end
  end
end

# rubocop:enable Metrics/BlockLength

namespace :benchmark do
  desc "Benchmark leptris vs nokogiri through Moxml on a real corpus"
  task :engines do
    %w[leptris nokogiri].each do |adapter|
      puts
      sh({ "ADAPTER" => adapter }, "bundle exec ruby benchmark/engines.rb")
    end
  end
end

# Build the frontend SPA (frontend/dist/)
desc "Build frontend SPA assets"
task :build_frontend do
  frontend_dir = File.join(__dir__, "frontend")
  File.join(frontend_dir, "dist")

  puts "Building frontend..."
  system("cd #{frontend_dir} && npm install && npm run build") || raise("Frontend build failed")
end

# Hook into bundler's release task to ensure frontend is built
Rake::Task["release"].enhance(["build_frontend"])

desc "axe-core accessibility audit of the generated SPA (needs Chrome; skips on browser-less lanes)"
task :axe do
  system("bundle exec ruby script/axe_audit") || raise("axe audit failed")
end

namespace :coverage do
  desc "Run the full spec suite with line coverage (COVERAGE=1)"
  task :run do
    sh({ "COVERAGE" => "1" }, "bundle", "exec", "rspec")
  end

  desc "Merge coverage reports and enforce config/coverage_baseline.json"
  task :check do
    ruby "script/coverage_check.rb"
  end

  desc "Run specs with coverage and enforce the baseline"
  task all: %i[run check]
end

desc "Run the full spec suite with line coverage and enforce the baseline"
task coverage: "coverage:all"
