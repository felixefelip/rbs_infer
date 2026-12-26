# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # What the sidecars the session loaded say of a class.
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
        def callback_self_types(class_name)
          return {} unless class_name && session

          session.callback_self_types(class_name.to_s)
        end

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
        def postcondition_established_ivars(class_name)
          return {} unless class_name && session

          session.postcondition_established_ivars(class_name.to_s)
        end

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
        def argument_entry_partitions(class_name)
          return {} unless class_name && session

          rows = session.argument_entry_partitions(class_name.to_s)
          rows.each_with_object(Hash.new { |h, k| h[k] = [] }) do |(method_name, partitions), result|
            result[method_name] = partitions.map { |row| partition_row(*row) }
          end
        end

        # `"Class#method"` for each method a class body defines only in a branch
        # the checker found it never takes (felixefelip/steep#378).
        def unreached_definitions = Set.new(session&.unreached_definitions)

        private

        def partition_row(param, pattern, ivars)
          { param:, pattern:, ivars: ivars.to_h { |ivar, text| [ivar, fact_text(text)] } }
        end

        def fact_text(text) = RBS::Parser.parse_type(text.to_s).to_s
      end
    end
  end
end
