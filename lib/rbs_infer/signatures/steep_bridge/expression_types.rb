# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      module ExpressionTypes
        # Returns the type of a specific node within the typing result.
        # Useful for resolving argument types in call sites.
        # Returns { expression_key => "Type" } for all typed expressions.
        def all_expression_types(source_code, file:) = answered(:all_expression_types, file, source_code, file:)

        private

        def ruby_all_expression_types(source_code, file:)
          typing = type_check(source_code, file:) or return {}

          typed_expressions(typing).merge(
            CallSelves.types(typing, specializations: specializations_store, factory: steep_subtyping.factory)
          )
        end

        def typed_expressions(typing)
          result = {}
          typing.each_typing do |node, type|
            loc = node.loc&.expression or next
            type_str = TypeFormatter.format_type(type)
            next if %w[untyped bot].include?(type_str)

            result[SteepBridge.expression_key(loc.first_line, loc.column, loc.last_line, loc.last_column)] = type_str
          end
          result
        end

        def rust_all_expression_types(source_code, file:)
          session, typing = rust_checked(source_code, file)
          return {} unless typing

          nodes, = rust_nodes(source_code, file)

          typed = nodes.each_with_object({}) do |node, result|
            next if %w[untyped bot].include?(node.type)

            result[SteepBridge.expression_key(node.first_line, node.column, node.last_line, node.last_column)] =
              node.type
          end
          typed.merge(RustChecker.keyed(session.call_self_types(typing)))
        end
      end
    end
  end
end
