# frozen_string_literal: true

require "json"
require "yaml"

module Lutaml
  module Xsd
    module Commands
      # Validate XSD schema documents for XML well-formedness, schema
      # root/namespace, and XSD version compatibility before parsing.
      class ValidateSchemaCommand < BaseCommand
        DEFAULT_VERSION = "1.0"
        SUPPORTED_FORMATS = %w[text json yaml].freeze

        attr_reader :files, :version, :format

        def initialize(files, options = {})
          super(options)
          @files = Array(files).flatten.compact
          @version = option_value(:version) || DEFAULT_VERSION
          @format = (option_value(:format) || "text").to_s
        end

        def run
          validate_options
          paths = expand_files(@files)
          if paths.empty?
            error "No schema files provided"
            raise CommandError
          end

          results = paths.map { |path| validate_file(path) }
          output_report(results)
          raise CommandError unless results.all? { |result| result[:valid] }
        end

        private

        def option_value(key)
          options[key] || options[key.to_s]
        end

        def validate_options
          unless SUPPORTED_FORMATS.include?(@format)
            error "Unsupported format: #{@format}. Must be one of: " \
                  "#{SUPPORTED_FORMATS.join(', ')}"
            raise CommandError
          end

          return if SchemaValidator::SUPPORTED_VERSIONS.include?(@version)

          error "Invalid XSD version: #{@version}. Must be '1.0' or '1.1'"
          raise CommandError
        end

        def expand_files(args)
          args.flat_map do |arg|
            if File.exist?(arg) || !arg.match?(/[*?\[{]/)
              [arg]
            else
              matches = Dir.glob(arg).select { |path| File.file?(path) }.sort
              matches.empty? ? [arg] : matches
            end
          end
        end

        def validate_file(path)
          unless File.exist?(path)
            return { file: path, valid: false,
                     error: "File not found: #{path}" }
          end

          result = { file: path }
          content = File.read(path)
          if verbose?
            result[:detected_version] =
              SchemaValidator.detect_version(content)
          end

          SchemaValidator.new(version: @version).validate(content)
          result.merge(valid: true)
        rescue SchemaValidationError => e
          result.merge(valid: false, error: e.message)
        rescue StandardError => e
          (result || { file: path }).merge(valid: false, error: e.message)
        end

        def output_report(results)
          case @format
          when "json"
            output JSON.pretty_generate(report_hash(results))
          when "yaml"
            output report_hash(results).to_yaml
          else
            output_text(results)
          end
        end

        def report_hash(results)
          entries = results.map do |result|
            entry = { "file" => result[:file], "valid" => result[:valid] }
            entry["error"] = result[:error] if result.key?(:error)
            if result[:detected_version]
              entry["detected_version"] = result[:detected_version]
            end
            entry
          end

          {
            "summary" => {
              "total" => results.size,
              "valid" => results.count { |result| result[:valid] },
              "invalid" => results.count { |result| !result[:valid] },
            },
            "results" => entries,
          }
        end

        def output_text(results)
          lines = results.flat_map do |result|
            if result[:valid]
              suffix = if verbose? && result[:detected_version]
                         " (XSD #{result[:detected_version]})"
                       else
                         ""
                       end
              ["✓ #{result[:file]}#{suffix}"]
            else
              ["✗ #{result[:file]}", "  Error: #{result[:error]}"]
            end
          end

          valid = results.count { |result| result[:valid] }
          lines.push(
            "",
            "Summary:",
            "  Total: #{results.size}",
            "  Valid: #{valid}",
            "  Invalid: #{results.size - valid}",
          )
          output lines.join("\n")
        end
      end
    end
  end
end
