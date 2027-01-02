# frozen_string_literal: true

require "yaml"
require "pathname"

module RbsInfer
  module Project
    # The `self`s every call of a method runs its body on, as `steep check`
    # recorded them for the ones that run on another class than their own:
    #
    #     selves:
    #       Issues#issue:
    #       - singleton(::Badge)
    #       - singleton(::StaffBadge)
    #
    # A method with a call the checker could not read has no entry, so an entry
    # names all of them.
    class RecordedSelfTypes
      PATH = "sig/generated/.steep_specializations.yml"
      SCHEMA_VERSION = 1

      class << self
        def load(base_dir)
          path = Pathname(base_dir) + PATH
          new(path.file? ? read(path) : {})
        rescue Psych::Exception, SystemCallError => e
          warn "[rbs_infer] failed to load #{path}: #{e.class}: #{e.message}"
          new({})
        end

        private

        def read(path)
          raw = YAML.safe_load(path.read) || {}
          return raw["selves"] || {} if raw["version"] == SCHEMA_VERSION

          warn "[rbs_infer] unsupported #{PATH} version #{raw["version"]} (expected #{SCHEMA_VERSION}); ignoring"
          {}
        end
      end

      def initialize(selves)
        @selves = selves
      end

      # The types of `method_key` (`"Issues#issue"`), without the root `::`, or
      # nil where none is recorded.
      def of(method_key)
        @selves[method_key]&.map { |type| type.sub(/\A(singleton\()?::/, '\1') }
      end
    end
  end
end
