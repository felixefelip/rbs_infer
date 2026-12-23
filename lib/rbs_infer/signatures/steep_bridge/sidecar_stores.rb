# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      module SidecarStores
        # Loads Steep's auto-inferred precondition contracts from the project's
        # sidecar (`sig/generated/.steep_contracts.yml`). With these in hand,
        # `Steep::TypeConstruction#contract_narrowed_type` fires inside method
        # bodies — so `Comment#author_name` reads `user` (a pure attr-style
        # method) as non-nil when the contract for that method requires it, and
        # `user.name` typechecks cleanly. Without this hook the store stayed
        # empty and no narrowing applied, which made rbs_infer fall back to
        # `untyped`.
        # The read-only sidecars (`Steep::Contracts` / `Postconditions` /
        # `Callbacks`), loaded from YAML under the project root. Every bridge loaded
        # its own copy, so a run parsed the same three files once per target — 2% of
        # wall time in Psych alone. Shared per (kind, base dir) inside the context
        # bucket, which is also the right lifetime: they are read out of `sig/`, and
        # `sig/` is exactly what the CLI regenerates before each `reset!`.
        #
        # Without a context there is no bucket to share through — and no
        # type-checking either — so it falls back to the instance.
        def sidecar(kind)
          context = SteepEnvironment.steep_context
          store = context ? self.class.shared(context)[:sidecars] : (@sidecars ||= {})
          key = [kind, contracts_base_dir]
          return store[key] if store.key?(key)

          store[key] = yield Pathname(contracts_base_dir).expand_path
        end

        def contracts_store
          sidecar(:contracts) do |base|
            Steep::Contracts.load(base)
          rescue StandardError => e
            warn "[rbs_infer] failed to load Steep contracts from #{base}: #{e.class}: #{e.message}"
            Steep::Contracts::Store.empty
          end
        end

        # Loads conditional postconditions written by external generators
        # (rbs_rails, rbs_inline, hand-authored) into a glob under `sig/`.
        # Required by Steep's TypeCheckService since felixefelip/steep#10.
        def postconditions_store
          sidecar(:postconditions) do |base|
            Steep::Postconditions.load(base)
          rescue StandardError => e
            warn "[rbs_infer] failed to load Steep postconditions from #{base}: #{e.class}: #{e.message}"
            Steep::Postconditions::Store.empty
          end
        end

        # Loads the generic callback sidecar (felixefelip/steep#27) from
        # `sig/**/.steep_callbacks.yml`. rbs_rails emits this from
        # `before_action` declarations; combined with postconditions it
        # narrows ivars at the entry of every covered action without an
        # explicit setter call in the body. Required by `TypeCheckService`
        # since Steep made `callbacks:` a mandatory keyword.
        def callbacks_store
          sidecar(:callbacks) do |base|
            Steep::Callbacks.load(base)
          rescue StandardError => e
            warn "[rbs_infer] failed to load Steep callbacks from #{base}: #{e.class}: #{e.message}"
            Steep::Callbacks::Store.empty
          end
        end

        # Loads the per-argument-tuple return types (felixefelip/rbs_infer#345, stage
        # S4) from `sig/generated/.steep_specializations.yml`. `steep check` writes
        # it, so a call site passing a literal reads the return its own arguments
        # produce instead of the one the declaration states for every caller.
        def specializations_store
          sidecar(:specializations) do |base|
            Steep::Specializations.load(base)
          rescue StandardError => e
            warn "[rbs_infer] failed to load Steep specializations from #{base}: #{e.class}: #{e.message}"
            Steep::Specializations::Store.empty
          end
        end
      end
    end
  end
end
