# frozen_string_literal: true

require "json"
require "fileutils"
require_relative "w3c_suite"

module Lutaml
  module Xsd
    module Conformance
      # The W3C ledger baseline: a committed JSON snapshot of the
      # per-case failures the register's headline number was measured
      # at. `conformance:ledger:check` compares a fresh measure
      # against it — wins and regressions per case, with one rerun of
      # regressed batches to absorb the known batch-crosstalk flakes.
      # The baseline moves ONLY via register commits (a register
      # round regenerates it from tmp/); the nightly job never writes
      # it.
      module Ledger
        BASELINE_DIR = File.join(__dir__, "..", "..", "..", "..",
                                 "baseline")
        DEFAULT_VERSION = "1.0"

        module_function

        # The reading's batch directory and committed baseline path —
        # the 1.0 ledger lives at baseline/w3c_ledger.json over tmp/,
        # the 1.1 ledger at baseline/w3c_ledger_11.json over
        # tmp/w3c_batch_11/.
        #
        # @param version [String]
        # @return [Array<String>]
        def paths(version = DEFAULT_VERSION)
          if version == DEFAULT_VERSION
            ["tmp", File.join(BASELINE_DIR, "w3c_ledger.json")]
          else
            [File.join("tmp", "w3c_batch_#{version.tr('.', '')}"),
             File.join(BASELINE_DIR, "w3c_ledger_#{version.tr('.', '')}.json")]
          end
        end

        # Loads the fresh per-batch results (tmp/w3c_batch_*.json as
        # written by conformance:w3c:run), keeping each shard's full
        # case-name list when present — name-aware merging is what
        # makes the aggregate immune to tiling shifts (a shard whose
        # enumeration drifted overlaps its neighbors; summing file
        # totals double-counts those cases silently).
        #
        # @param dir [String]
        # @return [Hash{String => Hash}]
        def load_batches(dir = paths.first)
          Dir.glob(File.join(dir, "w3c_batch_*.json"))
            .each_with_object({}) do |path, h|
            data = JSON.parse(File.read(path))
            file = File.basename(path)
            h[file] = {
              "passed" => data["passed"],
              "total" => data["total"],
              "failures" => data["failures"].map { |f| f["name"] },
              "excluded" => data["excluded"] || [],
              "names" => data["names"],
            }
          end
        end

        # The name-merged measure: a case's verdict from the union of
        # shards. Same-verdict duplicates coalesce; a case failing in
        # one shard and absent (passed) in another is a tiling race —
        # refused by regenerate! and surfaced by compare.
        #
        # @param batches [Hash{String => Hash}]
        # @return [Hash] names, failures, conflicts
        def merge_by_name(batches)
          shards = batches.values.select { |b| b["names"] }
          seen = {}
          failures = {}
          conflicts = []
          shards.each do |batch|
            failed = batch["failures"].to_set
            batch["names"].each do |name|
              verdict = failed.include?(name)
              prior = seen[name]
              if prior.nil?
                seen[name] = verdict
                failures[name] = true if verdict
              elsif prior != verdict
                conflicts << name
              end
            end
          end
          legacy = batches.values.reject { |b| b["names"] }
          unless legacy.empty?
            legacy.flat_map { |b| b["failures"] }.each do |name|
              next if seen.key?(name)

              seen[name] = true
              failures[name] = true
            end
          end
          { "names" => seen.keys, "failures" => failures.keys.sort,
            "conflicts" => conflicts.sort.uniq }
        end

        # The committed baseline.
        #
        # @param version [String]
        # @return [Hash]
        def baseline(version = DEFAULT_VERSION)
          JSON.parse(File.read(paths(version).last))
        end

        # Regenerates the baseline from the measured batch dir — the
        # live tmp/ dir by default, or a SNAPSHOT copy (a concurrent
        # session re-measuring into tmp/ mid-read reads as a partial
        # dir; copy it first and ledger the copy).
        #
        # @param version [String]
        # @param batch_dir [String, nil] measured batch dir override
        # @return [Hash]
        def regenerate!(version = DEFAULT_VERSION, batch_dir: nil)
          dir = batch_dir || paths(version).first
          merged = merge_by_name(load_batches(dir))
          # A mixed/raced batch dir (stale files from a prior measure,
          # or shards tiled against a drifted enumeration) shows up as
          # a name measured twice with conflicting verdicts, or a
          # union of names off the live case count — the committed
          # baselines carried phantom wins this way. Refuse to write
          # one.
          expected_total = Conformance::W3CSuite.cases(version).size
          if merged["conflicts"].any? ||
              merged["names"].size != expected_total
            raise "batch dir for #{version} is not coherent: " \
                  "#{merged['conflicts'].size} conflicting verdicts, " \
                  "#{merged['names'].size} unique names != " \
                  "#{expected_total} live cases. " \
                  "Clean the batch dir and re-run the measure."
          end
          excluded = load_batches(dir)
            .values.flat_map { |b| b["excluded"] }.sort.uniq
          snapshot = {
            "provenance" => {
              "generated" => Time.now.utc.strftime("%Y-%m-%d"),
              "git" => `git rev-parse --short HEAD`.strip,
            },
            "passed" => merged["names"].size - merged["failures"].size,
            "total" => merged["names"].size,
            "failures" => merged["failures"],
            "excluded" => excluded,
          }
          FileUtils.mkdir_p(File.dirname(paths(version).last))
          File.write(paths(version).last,
                     "#{JSON.pretty_generate(snapshot)}\n")
          snapshot
        end

        # Compares the fresh measure against the baseline. Regressed
        # batches are re-run once (the crosstalk families flake one
        # case at a time); the rerun verdict stands.
        #
        # @param version [String]
        # @return [Hash] wins/regressions/flakes + the headline
        def compare(version = DEFAULT_VERSION, rerun: true)
          base_failures = baseline(version)["failures"]
          merged = merge_by_name(load_batches(paths(version).first))
          new_failures = merged["failures"]

          wins = (base_failures - new_failures).sort
          regressions = (new_failures - base_failures).sort

          if rerun && regressions.any?
            regressions = rerun_regressions(regressions, version)
          end

          {
            "passed" => merged["names"].size - new_failures.size,
            "total" => merged["names"].size,
            "wins" => wins,
            "regressions" => regressions,
          }
        end

        # Reruns the batches containing the regressed cases (one
        # subprocess per batch, the measure's own invocation) and
        # recomputes the regression list from the fresh files.
        #
        # @param regressions [Array<String>]
        # @param version [String]
        # @return [Array<String>]
        def rerun_regressions(regressions, version)
          batch_dir, = paths(version)
          batches = load_batches(batch_dir)
          files = regressions.filter_map do |name|
            batches.find { |_, b| b["failures"].include?(name) }
          end.map(&:first).uniq
          files.each do |file|
            offset = file[/\d+/].to_i
            limit = 50
            system(
              RbConfig.ruby, "-Ilib", "-e",
              "require 'lutaml/xsd'; " \
              "require 'lutaml/xsd/conformance/w3c_suite'; " \
              "require 'json'; " \
              "r = Lutaml::Xsd::Conformance::W3CSuite.measure(" \
              "offset: #{offset}, limit: #{limit}, " \
              "version: '#{version}'); " \
              "r[:failures] = r[:failures].map { |f| " \
              "{ name: f.name, expected: f.expected, " \
              "contributor: f.contributor } }; " \
              "File.write(File.join('#{batch_dir}', '#{file}'), " \
              "JSON.generate(total: r[:total], passed: r[:passed], " \
              "failures: r[:failures], names: r[:names]))"
            )
          end
          fresh = load_batches(paths(version).first)
          fresh_failures = fresh.values.flat_map { |b| b["failures"] }
          base_failures = baseline(version)["failures"]
          (fresh_failures - base_failures).sort
        end

        # The rake-task body for ledger:check — prints the headline
        # and the per-case diff, aborts on real regressions (the
        # crosstalk rerun already applied inside compare).
        #
        # @param version [String]
        # @return [void]
        def self.check!(version = DEFAULT_VERSION)
          result = compare(version)
          puts "ledger: #{result['passed']}/#{result['total']} measured"
          puts "wins (#{result['wins'].size}):"
          result["wins"].each { |name| puts "  + #{name}" }
          if result["regressions"].empty?
            puts "regressions (0)"
          else
            puts "regressions (#{result['regressions'].size}):"
            result["regressions"].each { |name| puts "  - #{name}" }
            abort("conformance:ledger:check failed: " \
                  "#{result['regressions'].size} regressions")
          end
        end
      end
    end
  end
end
