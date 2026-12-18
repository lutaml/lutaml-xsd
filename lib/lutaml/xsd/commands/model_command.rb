# frozen_string_literal: true

require "fileutils"
require_relative "base_command"
require_relative "../model_exporter"

module Lutaml
  module Xsd
    module Commands
      # CLI command for exporting a package as LutaML model class
      # skeletons (one Ruby file per target namespace).
      class ModelCommand < BaseCommand
        def initialize(package_path, options = {})
          super(options)
          @package_path = package_path
          @output_dir = options[:output] || options["output"]
          @module_name = options[:module_name] || options["module_name"] ||
            "GeneratedModels"
        end

        def run
          validate_inputs
          repository = ensure_resolved(load_repository(@package_path))
          export_models(repository)
        rescue CommandError
          raise
        rescue StandardError => e
          error "Model export failed: #{e.message}"
          verbose_output e.backtrace.join("\n") if verbose?
          raise CommandError
        end

        private

        def validate_inputs
          unless @output_dir
            error "No output directory specified. Use --output DIR"
            raise CommandError
          end

          return if File.exist?(@package_path)

          error "Package file not found: #{@package_path}"
          raise CommandError
        end

        def export_models(repository)
          files = ModelExporter.new(
            repository, module_name: @module_name
          ).export
          FileUtils.mkdir_p(@output_dir)
          files.each do |name, source|
            path = File.join(@output_dir, name)
            File.write(path, source)
            verbose_output "✓ #{path}"
          end
          output "Exported #{files.size} model file(s) to #{@output_dir}"
        end
      end
    end
  end
end
