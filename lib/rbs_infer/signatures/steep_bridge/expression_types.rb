# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      module ExpressionTypes
        # Returns the type of a specific node within the typing result.
        # Useful for resolving argument types in call sites.
        # Returns { expression_key => "Type" } for all typed expressions.
        def all_expression_types(source_code, file:)
          return rust_expression_types(source_code, file:) if RustChecker.mode == "rust"

          ruby = ruby_expression_types(source_code, file:)
          RustChecker.compare("all_expression_types", file, ruby) { rust_expression_types(source_code, file:) }
          ruby
        end

        def ruby_expression_types(source_code, file:)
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

        def rust_expression_types(source_code, file:)
          context = SteepEnvironment.steep_context or return {}
          typing = rust_type_check(source_code, CheckedPath.of(source_code, file), context) or return {}

          RustChecker.expression_types(rust_session(context), typing)
        end
      end
    end
  end
end
