# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # What `Steep::Postconditions::Inferrer` proves of each method, as the
      # facts the predicate markers read, types as text.
      module PostconditionEntries
        Entry = Data.define(:class_name, :method_name, :singleton, :when_true_ivars, :when_true_methods)

        # Ordered by method, since the inferrer lists a class's attribute
        # writers in the order its definition holds them, and that order is
        # the Ruby RBS builder's.
        def postcondition_inferred_entries(source_code, file:)
          answered(:postcondition_inferred_entries, file, source_code, file:)
        end

        private

        def ruby_postcondition_inferred_entries(source_code, file:)
          typing = type_check(source_code, file:)
          subtyping = steep_subtyping
          return [] unless typing && subtyping

          ordered(Steep::Postconditions::Inferrer.infer(typing.source, typing, subtyping).map { |entry| plain(entry) })
        rescue StandardError => e
          Steep.logger.warn { "[rbs_infer] postcondition inferrer failed: #{e.message}" }
          []
        end

        def rust_postcondition_inferred_entries(source_code, file:)
          session, typing = rust_checked(source_code, file)
          return [] unless typing

          ordered(session.postcondition_entries(typing).map do |class_name, method_name, singleton, ivars, methods|
            Entry.new(class_name:, method_name:, singleton:, when_true_ivars: ivars.to_h,
                      when_true_methods: methods.to_h)
          end)
        end

        def plain(entry)
          Entry.new(class_name: entry.class_name.to_s, method_name: entry.method_name.to_s,
                    singleton: entry.singleton, when_true_ivars: texts(entry.when_true_ivars),
                    when_true_methods: texts(entry.when_true_methods))
        end

        def ordered(entries)
          entries.each_with_index.sort_by do |entry, index|
            [entry.class_name, entry.singleton ? 1 : 0, entry.method_name, index]
          end.map(&:first)
        end

        def texts(types) = types.to_h { |name, type| [name.to_s, type.to_s] }
      end
    end
  end
end
