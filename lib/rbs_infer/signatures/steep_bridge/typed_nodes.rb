# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # What the typing of a source says of its nodes.
      module TypedNodes
        TypedNode = Struct.new(:kind, :first_line, :column, :last_line, :last_column, :type, :name, :method_name)

        # Returns { "var_name" => "Type" } for all local variable assignments
        # in all methods of the given source code.
        # Result is keyed by method name: { "method_name" => { "var" => "Type" } }
        def local_var_types_per_method(source_code, file:)
          nodes, self_method = typed_nodes(source_code, file)

          nodes.each_with_object(Hash.new { |h, k| h[k] = {} }) do |node, result|
            next unless local_var_node?(node)

            method_name = node.method_name || self_method or next
            result[method_name][node.name] = node.type
          end
        end

        # Types of local variable READS, keyed by `[line, column]` of the read.
        #
        # `local_var_types_per_method` above answers "what type does this variable
        # have in this method": one answer per variable, which therefore cannot
        # express narrowing, a positional property. Steep has already computed the
        # narrowed type — it is sitting on the `:lvar` node:
        #
        #   if session = find_session_by_cookie   # :lvasgn -> (Session & Validated)?
        #     set_current_session session          # :lvar   -> (Session & Validated)
        #   end
        #
        # Reading the assignment's type for that argument is what had a caller
        # passing "possibly nil" where the code cannot (felixefelip/rbs_infer#142).
        #
        # Keyed by line and CHARACTER column so a Prism node can look itself up:
        # Prism counts columns in bytes (`start_column`) and in characters
        # (`start_character_column`), while Parser counts characters — matching on
        # the character column is what keeps a source with multibyte text aligned.
        def local_var_read_types(source_code, file:)
          nodes, = typed_nodes(source_code, file)

          nodes.each_with_object({}) do |node, result|
            next unless node.kind == "lvar" && !%w[untyped bot].include?(node.type)

            result[[node.first_line, node.column]] = node.type
          end
        end

        # Returns { "CONSTANT_NAME" => "Type" } for every `NAME = expr` /
        # `Foo::NAME = expr` in the source, typed from the RHS expression.
        # Keyed by the bare constant name (the `:casgn` node's name child), so
        # a path write (`Foo::BAR = ...`) keys as `"BAR"` — matching how
        # `ClassMemberCollector` records the member. Same oracle role as
        # `method_return_types`: Steep types the whole RHS (arrays, hashes,
        # comparison/arithmetic chains, and — once the class's RBS exists —
        # `new`-bearing collection builders), so rbs_infer#37 doesn't
        # re-implement chain typing.
        def constant_types(source_code, file:)
          nodes, = typed_nodes(source_code, file)

          nodes.each_with_object({}) do |node, result|
            next unless node.kind == "casgn" && !%w[untyped bot void].include?(node.type)

            result[node.name] = node.type
          end
        end

        # Byte ranges of the branches Steep proved cannot run in `source_code`.
        #
        # Steep decides this while typing an `if`/`unless`: when the condition makes
        # the truthy (or falsy) environment `unreachable`, the clause is dead, and it
        # says so as a `Ruby::UnreachableBranch`. That verdict is the entire answer to
        # "does this `return` happen" — a question a syntactic walk over the body
        # cannot ask, and the reason a guard the checker has already refuted still
        # widened the method's return type (felixefelip/rbs_infer#286).
        #
        # Answered in BYTE offsets, because the caller reads Prism nodes: Steep's
        # parser indexes its buffer by CHARACTER, so one non-ASCII byte earlier in the
        # file is enough to slide every range onto the wrong node.
        def unreachable_branch_ranges(source_code, file:)
          session, typing = checked(source_code, file)
          return [] unless typing

          session.unreachable_branches(typing).map do |first, last|
            byte_offset(source_code, first)...byte_offset(source_code, last)
          end
        end

        private

        def local_var_node?(node)
          %w[lvasgn procarg0 arg].include?(node.kind) && node.name && !%w[untyped nil bot].include?(node.type)
        end

        def typed_nodes(source_code, file)
          session, typing = checked(source_code, file)
          return [[], nil] unless typing

          @typed_nodes[typing] ||= [
            session.typed_nodes(typing).map do |kind, *range, answer, name, method|
              TypedNode.new(kind, *range, TypeFormatter.format_answer(answer), name, method)
            end,
            session.self_method(typing)
          ]
        end
      end
    end
  end
end
