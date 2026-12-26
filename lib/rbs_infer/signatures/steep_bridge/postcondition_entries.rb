# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # What Steep's postconditions inferrer proves of each method, as the facts
      # the predicate markers read, types as text.
      module PostconditionEntries
        Entry = Data.define(:class_name, :method_name, :singleton, :when_true_ivars, :when_true_methods)

        # Ordered by method, since the inferrer lists a class's attribute
        # writers in the order its definition holds them, and that order is
        # the Ruby RBS builder's.
        def postcondition_inferred_entries(source_code, file:)
          session, typing = checked(source_code, file)
          return [] unless typing

          ordered(session.postcondition_entries(typing).map do |class_name, method_name, singleton, ivars, methods|
            Entry.new(class_name:, method_name:, singleton:, when_true_ivars: ivars.to_h,
                      when_true_methods: methods.to_h)
          end)
        end

        private

        def ordered(entries)
          entries.each_with_index.sort_by do |entry, index|
            [entry.class_name, entry.singleton ? 1 : 0, entry.method_name, index]
          end.map(&:first)
        end
      end
    end
  end
end
