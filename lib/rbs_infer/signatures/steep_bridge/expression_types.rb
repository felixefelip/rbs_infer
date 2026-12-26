# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      module ExpressionTypes
        # Returns the type of a specific node within the typing result.
        # Useful for resolving argument types in call sites.
        # Returns { expression_key => "Type" } for all typed expressions.
        def all_expression_types(source_code, file:)
          session, typing = checked(source_code, file)
          return {} unless typing

          nodes, = typed_nodes(source_code, file)

          typed = nodes.each_with_object({}) do |node, result|
            next if %w[untyped bot].include?(node.type)

            result[SteepBridge.expression_key(node.first_line, node.column, node.last_line, node.last_column)] =
              node.type
          end
          typed.merge(keyed(session.call_self_types(typing)))
        end

        private

        def keyed(rows)
          rows.to_h do |first_line, column, last_line, last_column, answer|
            [SteepBridge.expression_key(first_line, column, last_line, last_column),
             TypeFormatter.format_answer(answer)]
          end
        end
      end
    end
  end
end
