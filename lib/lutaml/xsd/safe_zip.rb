# frozen_string_literal: true

module Lutaml
  module Xsd
    # Path validation for archive extraction (ZIP-slip prevention).
    module SafeZip
      class UnsafeEntryPathError < Error; end

      module_function

      # Resolve a ZIP entry name inside the extraction root, rejecting
      # absolute paths, parent traversal, drive prefixes and NUL bytes.
      #
      # @param root [String]
      # @param name [String]
      # @return [String] absolute path under root
      # @raise [UnsafeEntryPathError]
      def safe_entry_path(root, name)
        entry = name.to_s
        if entry.empty? || entry.include?("\0")
          raise UnsafeEntryPathError, "Unsafe package entry path: #{name.inspect}"
        end

        normalized = entry.tr("\\", "/")
        if normalized.start_with?("/") || normalized.match?(/\A[A-Za-z]:/)
          raise UnsafeEntryPathError, "Unsafe package entry path: #{name.inspect}"
        end

        if normalized.split("/").include?("..")
          raise UnsafeEntryPathError, "Unsafe package entry path: #{name.inspect}"
        end

        root_path = File.expand_path(root)
        candidate = File.expand_path(normalized, root_path)
        unless candidate == root_path ||
            candidate.start_with?("#{root_path}#{File::SEPARATOR}")
          raise UnsafeEntryPathError, "Unsafe package entry path: #{name.inspect}"
        end

        candidate
      end

      # @param root [String]
      # @param name [String]
      # @return [Boolean]
      def safe_entry_path?(root, name)
        safe_entry_path(root, name)
        true
      rescue UnsafeEntryPathError
        false
      end
    end
  end
end
