# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # The checks a query reads: Steep's Rust checker (`SteepRust::Session`)
      # over the environment's signatures, the project's sidecars and the corpus.
      module Checking
        # What every bridge shares over one RBS environment, dropped with it.
        class Shared
          def initialize(builder)
            @builder = builder
            @sessions = {}
            @typings = {}.compare_by_identity
          end

          def over?(builder) = @builder.equal?(builder)

          def session(base_dir:, source_files:)
            @sessions[[base_dir, source_files]] ||= ::SteepRust::Session.new(
              signatures, base_dir, source_files.map { |path| File.expand_path(path) }, false, false
            )
          end

          # A caller file is checked once for every target that sees it, not
          # once per target: a check depends on its source and on what the
          # registry blocks, never on the class being analyzed.
          def typing(session, source_code, path, registry)
            typings = @typings[session] ||= {}
            key = [source_code, path, registry.to_a]
            typings.fetch(key) { typings[key] = session.type_check(source_code, path, registry) }
          end

          private

          def signatures
            @signatures ||= @builder.env.sources.grep(RBS::Source::RBS).map do |source|
              [source.buffer.name.to_s, source.buffer.content]
            end
          end
        end

        private

        # `[session, typing]`, or nothing where there is no environment to check
        # against; `typing` is nil where the source does not parse.
        def checked(source_code, file)
          return [] unless session

          ingest(source_code)
          [session, @shared.typing(session, source_code, CheckedPath.of(source_code, file).to_s, @registry)]
        end

        # nil where the environment could not be built.
        def session
          shared = self.class.shared
          renew(shared) unless @shared.equal?(shared)
          @session
        end

        def renew(shared)
          @shared = shared
          @typed_nodes = {}.compare_by_identity
          @checked_trees = {}.compare_by_identity
          @session = shared&.session(base_dir: RbsInfer::Project::BaseDir.current, source_files: @source_files)
          @registry = @session&.fork_registry
          @ingested.each { |source| @registry.ingest_source(source, CheckedPath::UNFILED.to_s) } if @registry
        end

        # A source may reopen a core method whose calls the checker folds. The
        # copy is this bridge's own: one target's source must not taint every
        # target analyzed after it.
        def ingest(source_code)
          @registry.ingest_source(source_code, CheckedPath::UNFILED.to_s) if @ingested.add?(source_code)
        end
      end
    end
  end
end
