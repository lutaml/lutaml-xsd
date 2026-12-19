# frozen_string_literal: true

require "thor"
require_relative "commands/pkg_command"
require_relative "commands/xml_command"
require_relative "commands/build_command"
require_relative "commands/generate_spa_command"
require_relative "commands/serve_command"
require_relative "commands/model_command"

module Lutaml
  module Xsd
    # Main CLI class for lutaml-xsd command-line interface
    # Provides MECE command structure: pkg, xml, build, spa
    class Cli < Thor
      class_option :verbose,
                   type: :boolean,
                   default: false,
                   desc: "Enable verbose output"

      desc "pkg SUBCOMMAND", "Package inspection commands"
      long_desc <<~DESC
        Inspect and query schema repository packages.

        Commands:
          ls           - List all schemas in package
          tree         - Show package file tree
          inspect      - Show full package details
          stats        - Display package statistics
          extract      - Extract a schema from package
          coverage     - Analyze schema coverage
          verify       - Verify XSD specification compliance
          metadata     - Manage package metadata
          type         - Query and explore schema types
          search       - Search for types by name or documentation
          namespace    - Explore namespaces
          element      - Explore elements

        Examples:
          lutaml-xsd pkg ls my-schemas.lxr
          lutaml-xsd pkg tree my-schemas.lxr
          lutaml-xsd pkg stats my-schemas.lxr
          lutaml-xsd pkg type find "gml:CodeType" schemas.lxr
          lutaml-xsd pkg search "unit" schemas.lxr
      DESC
      subcommand "pkg", Commands::PkgCommand

      desc "xml SUBCOMMAND", "XML validation commands"
      long_desc <<~DESC
        Validate XML files against XSD schemas.

        Commands:
          validate     - Validate XML instance files

        Examples:
          lutaml-xsd xml validate instance.xml schemas.lxr
          lutaml-xsd xml validate *.xml schemas.lxr
      DESC
      subcommand "xml", Commands::XmlCommand

      desc "build SUBCOMMAND", "Package creation commands"
      long_desc <<~DESC
        Build and manage schema repository packages.

        Commands:
          from-config        - Build package from YAML configuration
          init               - Interactive package initialization
          quick              - Quick build + validate + stats workflow
          auto               - Auto-build with smart caching
          validate           - Validate a package
          validate-resolution - Validate all references are resolved

        Examples:
          lutaml-xsd build from-config config.yml
          lutaml-xsd build init schema.xsd
          lutaml-xsd build quick config.yml
      DESC
      subcommand "build", Commands::BuildCommand

      desc "spa PACKAGE", "Generate interactive SPA documentation"
      long_desc <<~DESC
        Generate interactive HTML Single Page Application documentation from XSD schemas.

        Examples:
          # Generate single-file documentation (works with file://)
          lutaml-xsd spa schemas.lxr --output docs.html

          # Generate documentation with separate asset files (requires HTTP server)
          lutaml-xsd spa schemas.lxr --output docs.html --mode cdn
      DESC
      option :mode,
             type: :string,
             default: "inlined",
             enum: %w[inlined cdn],
             desc: "Output mode: inlined (single HTML file), cdn (separate assets alongside HTML)"
      option :output,
             type: :string,
             required: true,
             desc: "Output file path"
      option :config,
             type: :string,
             desc: "Path to SPA configuration file"
      option :title,
             type: :string,
             desc: "Documentation title"
      option :diff,
             type: :string,
             desc: "Path to the PREVIOUS package version; embeds the " \
                   "component-level schema diff in the SPA"
      def spa(package_path)
        Commands::GenerateSpaCommand.new(package_path, options).run
      end

      desc "model PACKAGE", "Export package schemas as LutaML model classes"
      long_desc <<~DESC
        Export an LXR package's schemas as LutaML model class skeletons
        (Lutaml::Model::Serializable subclasses), one Ruby file per
        target namespace. See docs/MODEL_EXPORT.adoc for the mapping and
        the loss table.

        Examples:
          # Export to a models/ directory
          lutaml-xsd model schemas.lxr --output models/

          # Use a custom outer module name
          lutaml-xsd model schemas.lxr --output models/ --module-name MyModels
      DESC
      option :output,
             type: :string,
             required: true,
             desc: "Output directory for the generated model files"
      option :module_name,
             type: :string,
             default: "GeneratedModels",
             desc: "Outer Ruby module for the generated models"
      def model(package_path)
        Commands::ModelCommand.new(package_path, options).run
      end

      desc "serve PACKAGE", "Serve the SPA playground with live validation"
      long_desc <<~DESC
        Serve an LXR package's documentation with the live validation
        playground: paste or upload an XML instance and validate it
        against the package's schemas.

        Requires the `webrick` gem (a Gemfile-side dependency, not
        bundled with lutaml-xsd).

        Examples:
          # Serve on the default port 4567
          lutaml-xsd serve schemas.lxr

          # Serve on a custom port
          lutaml-xsd serve schemas.lxr --port 8080
      DESC
      option :port,
             type: :numeric,
             default: 4567,
             desc: "Port to listen on"
      option :bind_address,
             type: :string,
             default: "127.0.0.1",
             desc: "Address to bind (default loopback 127.0.0.1)"
      option :auth_token,
             type: :string,
             desc: "Require this token in X-Auth-Token or Authorization: Bearer"
      option :schematron,
             type: :string,
             desc: "Path to an ISO Schematron ruleset evaluated with the schema"
      option :schematron_phase,
             type: :string,
             desc: "ISO Schematron phase to activate"
      def serve(package_path)
        Commands::ServeCommand.new(package_path, options).run
      end

      desc "validate-schema SCHEMA_FILES...",
           "Validate XSD schema documents before parsing"
      long_desc <<~DESC
        Validate one or more XSD schema documents for XML well-formedness,
        schema root/namespace correctness, and XSD version compatibility.

        Examples:
          lutaml-xsd validate-schema schema.xsd
          lutaml-xsd validate-schema schemas/*.xsd
          lutaml-xsd validate-schema schema.xsd --version 1.1 --format json
      DESC
      option :version,
             type: :string,
             default: "1.0",
             desc: "XSD version to validate against (1.0 or 1.1)"
      option :format,
             type: :string,
             default: "text",
             enum: %w[text json yaml],
             desc: "Output format (text, json, yaml)"
      def validate_schema(*files)
        Commands::ValidateSchemaCommand.new(files, options).run
      end

      desc "version", "Display lutaml-xsd version"
      def version
        puts "lutaml-xsd version #{Lutaml::Xsd::VERSION}"
      end

      # Error handler
      def self.exit_on_failure?
        true
      end
    end
  end
end
