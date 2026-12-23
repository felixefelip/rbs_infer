# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # What the sidecar stores say of a class, from Ruby's stores or from
      # `RustChecker`'s session.
      module SidecarReads
        # Returns `{ "method_name" => "Self & Self::Validated" }` for `class_name`,
        # derived from the `applies_self` callback sidecar entries
        # (`.steep_callbacks.yml`, felixefelip/steep#27) loaded into the
        # callbacks store. rbs_rails' `ModelCallbacksGenerator` emits these for
        # after-validation lifecycle callbacks (`after_create`, `after_save`, …)
        # and their transitive self-call closure — so inside such a handler the
        # record is known validated and `self` refines to `Model & Model::Validated`.
        #
        # rbs_infer needs this because Steep keeps a `self` node as the abstract
        # `self` token in its typing output (the refinement only affects dispatch,
        # never the recorded node type), so the narrowed self type can't be read
        # back from `each_typing`. Reading the sidecar — the same source of truth
        # Steep consumes — lets call-site inference resolve `Klass.new(self)`
        # inside a callback to the validated type instead of the bare class.
        def callback_self_types(class_name) = answered(:callback_self_types, nil, class_name)

        # `{ "set_post" => { "@post" => "(::Post & ::Post::Validated)" } }` — for each
        # instance method of `class_name`, the ivars its postcondition proves populated
        # once it has run.
        #
        # rbs_infer needs this for the same reason it needs `callback_self_types`: the
        # narrowing is a FLOW fact, and the analyzer has no flow analysis. A controller's
        # declared `@post` is `(Post | (Post & Post::Validated))?` — nilable, because the
        # ivar is assigned in `set_post` rather than in `initialize` — but at a call site
        # that the pseudo-code shows running AFTER `set_post`, the narrowed type holds.
        # Reading the same sidecar Steep consumes lets call-site inference use it
        # (felixefelip/rbs_infer#109).
        def postcondition_established_ivars(class_name) = answered(:postcondition_established_ivars, nil, class_name)

        # `{ "render" => [{ param: "target", pattern: ":edit", ivars: { "@post" => "..." } }] }`
        # — the argument-sensitive partitions of `class_name`'s methods
        # (felixefelip/steep#89, #91, #95).
        #
        # The fork records, per (method, parameter, literal), what the callers passing that
        # literal had established. Inside a `when :edit` branch the facts of the `:edit`
        # partition hold, which is how a shared dispatcher like a controller's `render`
        # override stays precise instead of collapsing to the meet over all its callers.
        # rbs_infer needs it for the same reason it needs `postcondition_established_ivars`:
        # the narrowing is a flow fact and the analyzer has no flow analysis.
        def argument_entry_partitions(class_name) = answered(:argument_entry_partitions, nil, class_name)

        # `"Class#method"` for each method a class body defines only in a branch
        # the checker found it never takes (felixefelip/steep#378).
        def unreached_definitions = answered(:unreached_definitions, nil)

        private

        def ruby_callback_self_types(class_name)
          key = sidecar_key(class_name, callbacks_store) or return {}

          (callbacks_store.entries_by_class[key] || []).select(&:applies_self).each_with_object({}) do |entry, result|
            entry.runs_before.each { |method_sym| result[method_sym.to_s] ||= entry.applies_self }
          end
        end

        def ruby_postcondition_established_ivars(class_name)
          key = sidecar_key(class_name, postconditions_store) or return {}

          postconditions_store.entries.each_with_object({}) do |((entry_class, method_name), entry), result|
            next unless entry_class == key

            types = entry.unconditional&.ivar_type_strings.to_h
            result[method_name.to_s] = types.transform_keys(&:to_s) unless types.empty?
          end
        end

        def ruby_argument_entry_partitions(class_name)
          key = sidecar_key(class_name, postconditions_store) or return {}

          result = Hash.new { |h, k| h[k] = [] }
          postconditions_store.argument_entry_facts.each do |(entry_class, method_name), partitions|
            next unless entry_class == key

            rows = partition_rows(partitions)
            result[method_name.to_s].concat(rows) if rows.any?
          end
          result
        end

        def sidecar_key(class_name, store)
          class_name.to_s.delete_prefix("::") if class_name && store && !store.empty?
        end

        def partition_rows(partitions)
          partitions.filter_map do |partition|
            ivars = partition[:ivars]
            next unless ivars&.any?

            { param: partition[:param_name].to_s, pattern: partition[:pattern].to_s,
              ivars: ivars.transform_keys(&:to_s).transform_values(&:to_s) }
          end
        end

        def ruby_unreached_definitions = postconditions_store&.unreached_definitions || Set[]

        def rust_callback_self_types(class_name)
          return {} unless class_name

          rust_session(SteepEnvironment.steep_context).callback_self_types(class_name.to_s)
        end

        def rust_postcondition_established_ivars(class_name)
          return {} unless class_name

          rust_session(SteepEnvironment.steep_context).postcondition_established_ivars(class_name.to_s)
        end

        def rust_argument_entry_partitions(class_name)
          return {} unless class_name

          rows = rust_session(SteepEnvironment.steep_context).argument_entry_partitions(class_name.to_s)
          rows.each_with_object(Hash.new { |h, k| h[k] = [] }) do |(method_name, partitions), result|
            result[method_name] = partitions.map { |row| rust_partition_row(*row) }
          end
        end

        def rust_partition_row(param, pattern, ivars)
          { param:, pattern:, ivars: ivars.to_h { |ivar, text| [ivar, fact_text(text)] } }
        end

        def rust_unreached_definitions = Set.new(rust_session(SteepEnvironment.steep_context).unreached_definitions)

        def fact_text(text) = RBS::Parser.parse_type(text.to_s).to_s
      end
    end
  end
end
