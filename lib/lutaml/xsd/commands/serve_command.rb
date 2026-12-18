# frozen_string_literal: true

require_relative "base_command"
require "json"
require "fileutils"
require "tmpdir"

module Lutaml
  module Xsd
    module Commands
      # Serve an LXR package with the SPA playground: static frontend
      # plus a JSON validation API. WEBrick is loaded LAZILY and is a
      # Gemfile-side dependency — never a gemspec runtime requirement
      # (the optional-tooling rule).
      class ServeCommand < BaseCommand
        DEFAULT_PORT = 4567
        DEFAULT_BIND_ADDRESS = "127.0.0.1"
        MAX_BODY_BYTES = 1_000_000
        REQUEST_TIMEOUT = 30

        def initialize(package_path, options = {})
          @package_path = package_path
          @port = options[:port] || DEFAULT_PORT
          @bind_address = options[:bind_address] || DEFAULT_BIND_ADDRESS
          @auth_token = options[:auth_token]
          @max_body_bytes = options[:max_body_bytes] || MAX_BODY_BYTES
          @frontend_dir = options[:frontend_dir] ||
            File.join(__dir__, "..", "..", "..", "..", "frontend", "dist")
          @schematron = options[:schematron]
          @schematron_phase = options[:schematron_phase]
          super(options)
        end

        def run
          validate_inputs
          schemas = load_schemas
          start_server(schemas)
        rescue StandardError => e
          error "Serve failed: #{e.message}"
          verbose_output e.backtrace.join("\n") if verbose?
          raise CommandError
        end

        private

        def validate_inputs
          return if File.exist?(@package_path)

          error "Package file not found: #{@package_path}"
          raise CommandError
        end

        # The proven harness recipe: extract the package, parse every
        # schema with its location, build the collision-suffixing
        # repository the suite measures with. The temp dir survives
        # the server's lifetime (no-block mktmpdir) — the engine
        # compiles file-backed schemas and hint resolution read it
        # on every request.
        #
        # @return [Hash] { repository:, base: } for the job
        def load_schemas
          require "lutaml/xsd"
          require_relative "../conformance/runner"

          dir = Dir.mktmpdir("lutaml-xsd-serve")
          extract_package(dir)
          schemas = {}
          locations = {}
          Dir[File.join(dir, "**", "*.xsd")].each do |path|
            schema = Lutaml::Xml::Schema::Xsd.parse(File.read(path),
                                                    location: path)
            key = if schema.target_namespace.to_s.match?(/\S/)
                    schema.target_namespace
                  else
                    path
                  end
            key = "#{key}##{path}" while schemas.key?(key)
            schemas[key] = schema
            locations[path] = schema
          end
          repository = Lutaml::Xsd::Conformance::Runner::Repository.new(
            schemas, locations
          )
          engine = Lutaml::Xsd::Validation::EngineContext.compile(repository)
          engine = nil unless engine&.supported?
          { repository: repository, base: dir, engine_context: engine }
        end

        def extract_package(dir)
          require "zip"
          Zip::File.open(@package_path) do |zipfile|
            zipfile.each do |entry|
              next unless entry.name.end_with?(".xsd")

              target = Lutaml::Xsd::SafeZip.safe_entry_path(dir, entry.name)
              FileUtils.mkdir_p(File.dirname(target))
              File.write(target, zipfile.get_input_stream(entry, &:read))
            end
          end
          unless Dir[File.join(dir, "**", "*.xsd")].any?
            error "Package contains no XSD schemas: #{@package_path}"
            raise CommandError
          end
        end

        def start_server(schemas)
          require "webrick"
          require_relative "../validation/validation_job"

          unless File.exist?(File.join(@frontend_dir, "index.html"))
            error "frontend assets not found at #{@frontend_dir} — " \
                  "run `rake build_frontend` first (the API still works: " \
                  "POST /api/validate)"
          end

          config_hash = {}
          if @schematron
            schematron = { "rulesets" => [@schematron] }
            if @schematron_phase.to_s.match?(/\S/)
              schematron["phase"] = @schematron_phase
            end
            config_hash["validation"] = { "schematron" => schematron }
          end
          config = Lutaml::Xsd::Validation::ValidationConfiguration.new(
            config_hash,
          )
          server = WEBrick::HTTPServer.new(
            Port: @port,
            BindAddress: @bind_address,
            RequestTimeout: REQUEST_TIMEOUT,
            MaxClients: 32,
            DocumentRoot: File.expand_path(@frontend_dir),
            Logger: WEBrick::Log.new($stderr, WEBrick::Log::INFO),
            AccessLog: [],
          )
          server.mount_proc "/api/validate" do |req, res|
            if authorized?(req)
              handle_validate(req, res, schemas, config)
            else
              unauthorized_response(res)
            end
          end
          server.mount_proc "/api/json-schema" do |req, res|
            if authorized?(req)
              handle_json_schema(res, schemas)
            else
              unauthorized_response(res)
            end
          end
          verbose_output "Serving #{@package_path} on " \
                         "http://#{@bind_address}:#{@port}"
          server.start
        ensure
          schemas[:engine_context]&.release
        end

        def authorized?(req)
          return true if @auth_token.nil? || @auth_token.empty?

          supplied = req["X-Auth-Token"].to_s
          if supplied.empty?
            supplied = req["Authorization"].to_s.sub(/\ABearer\s+/i, "")
          end
          supplied == @auth_token
        end

        def unauthorized_response(res)
          res.status = 401
          res["Content-Type"] = "application/json"
          res.body = JSON.generate(error: "unauthorized")
        end

        def handle_validate(req, res, schemas, config)
          raw_body = req.body.to_s
          if raw_body.bytesize > @max_body_bytes
            res.status = 413
            res["Content-Type"] = "application/json"
            res.body = JSON.generate(
              valid: false,
              errors: [{
                "code" => "request_too_large",
                "message" => "Request body exceeds #{@max_body_bytes} bytes",
              }],
            )
            return
          end
          body = JSON.parse(raw_body)
          content = body["instance"].to_s
          job = Lutaml::Xsd::Validation::ValidationJob.new(
            xml_content: content,
            repository: schemas[:repository],
            rule_registry: Lutaml::Xsd::Validation::RuleRegistry.default(config),
            config: config,
            instance_base: schemas[:base],
            engine_context: schemas[:engine_context],
          )
          result = job.execute
          res["Content-Type"] = "application/json"
          res.body = JSON.generate(
            valid: result.valid?,
            errors: result.errors.map { |finding| finding_h(finding) },
            warnings: result.warnings.map { |finding| finding_h(finding) },
          )
        rescue StandardError => e
          res.status = 400
          res["Content-Type"] = "application/json"
          res.body = JSON.generate(valid: false, errors: [
                                     { "code" => "request_error", "message" => e.message },
                                   ])
        end

        # GET /api/json-schema — every schema in the package as a
        # draft-2020-12 document (the JsonSchemaExporter contract;
        # lutaml-jsonschema consumes this shape). Keyed by source file.
        def handle_json_schema(res, schemas)
          require_relative "../json_schema_exporter"
          exported = schemas[:repository].all_schemas.map do |key, schema|
            {
              key: key,
              target_namespace: schema.target_namespace,
              json_schema: JsonSchemaExporter.new(schema).export,
            }
          end
          res["Content-Type"] = "application/json"
          res.body = JSON.generate(schemas: exported)
        rescue StandardError => e
          res.status = 500
          res["Content-Type"] = "application/json"
          res.body = JSON.generate(
            error: "export failed: #{e.message}",
          )
        end

        def finding_h(finding)
          {
            code: finding.code,
            message: finding.message,
            severity: finding.severity,
            location: finding.location,
          }
        end
      end
    end
  end
end
