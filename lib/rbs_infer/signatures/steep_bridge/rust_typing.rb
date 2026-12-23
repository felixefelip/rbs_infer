# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # What a query asks of `RustChecker`'s session: a typing of the source, and
      # the registry it was checked with.
      module RustTyping
        def answered(query, file, *arguments, **keywords)
          return send(:"rust_#{query}", *arguments, **keywords) if RustChecker.mode == "rust"

          ruby = send(:"ruby_#{query}", *arguments, **keywords)
          RustChecker.compare(query, file, ruby) { send(:"rust_#{query}", *arguments, **keywords) }
          ruby
        end

        def rust_checked(source_code, file)
          context = SteepEnvironment.steep_context or return []
          session = rust_session(context)
          [session, rust_type_check(source_code, CheckedPath.of(source_code, file), context)]
        end

        def rust_type_check(source_code, path, context)
          session = rust_session(context)
          cache = (self.class.shared(context)[:rust_type_checks] ||= {}.compare_by_identity)[session] ||= {}
          key = [source_code, path, @literal_method_registry.to_set.freeze]
          cache.fetch(key) { cache[key] = session.type_check(source_code, path.to_s, rust_registry(context)) }
        end

        # The checks a store remembers answers across: in `compare`, Rust checks
        # every source Ruby checks, in the same order.
        def rust_shadow_check(source_code, path)
          return unless RustChecker.mode == "compare"

          rust_type_check(source_code, path, SteepEnvironment.steep_context)
        rescue StandardError => e
          RustChecker.log("type_check #{path}: #{e.class}: #{e.message}")
        end

        def rust_session(context)
          RustChecker.session(self.class.shared(context), base_dir: Pathname(contracts_base_dir).expand_path,
                                                          source_files: @source_files)
        end

        def rust_ingest(context, source_code)
          return unless RustChecker.enabled?

          registry = rust_registry(context)
          (@rust_ingested ||= []) << source_code
          registry.ingest_source(source_code, CheckedPath::UNFILED.to_s)
        end

        # The bridge's copy of the session's literal method registry, scanned
        # with every source this bridge scanned into its own, which outlives
        # each environment.
        def rust_registry(context)
          @rust_registries ||= {}.compare_by_identity
          @rust_registries[context] ||= rust_session(context).fork_registry.tap do |registry|
            (@rust_ingested || []).each { |source| registry.ingest_source(source, CheckedPath::UNFILED.to_s) }
          end
        end
      end
    end
  end
end
