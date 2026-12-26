# frozen_string_literal: true

require "steep_rust"

module RbsInfer
  module Signatures
    # The checker's rules rbs_infer asks outside a check.
    module SteepCalls
      module_function

      def marker_name_for(class_name, method_name) = SteepRust.marker_name_for(class_name.to_s, method_name.to_s)

      def pascal_case(method_name) = SteepRust.pascal_case(method_name.to_s)

      def valid_method_name?(method_name) = SteepRust.valid_method_name?(method_name.to_s)

      # `{ [method name, def line] => Set[local name] }`: the locals of each
      # method `Contracts::AliasResolver.local_aliases` reads as a reader of
      # `self`, for the methods that have any.
      def local_aliases(source, path:)
        SteepRust.local_aliases(source, path.to_s).each_with_object({}) do |(name, line, locals), result|
          result[[name, line]] = locals.to_set unless locals.empty?
        end
      end

      # `source` with `annotations` written into each declaration of the scope
      # `anchor` names, or appended where it has none.
      def inject_annotations(source, annotations:, anchor:)
        SteepRust.inject_annotations(source, Array(annotations), anchor.to_s)
      end

      # `source` with `# @type self:` on the signature line of each method of
      # the scope `anchor` names that `defs` gives a self type.
      def inject_defs(source, defs:, anchor:)
        return source unless defs.is_a?(Hash)

        SteepRust.inject_defs(source, defs.map { |name, type| [name.to_s, (type if type.is_a?(String))] }, anchor.to_s)
      end
    end
  end
end
