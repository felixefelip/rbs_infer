# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # What the typing of a source says of its nodes, from Ruby or from
      # `RustChecker`'s session.
      module TypedNodes
        RustNode = Struct.new(:kind, :first_line, :column, :last_line, :last_column, :type, :name, :method_name)

        # Returns { "var_name" => "Type" } for all local variable assignments
        # in all methods of the given source code.
        # Result is keyed by method name: { "method_name" => { "var" => "Type" } }
        def local_var_types_per_method(source_code, file:)
          answered(:local_var_types_per_method, file, source_code, file:)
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
        def local_var_read_types(source_code, file:) = answered(:local_var_read_types, file, source_code, file:)

        # Returns { "CONSTANT_NAME" => "Type" } for every `NAME = expr` /
        # `Foo::NAME = expr` in the source, typed from the RHS expression.
        # Keyed by the bare constant name (the `:casgn` node's name child), so
        # a path write (`Foo::BAR = ...`) keys as `"BAR"` — matching how
        # `ClassMemberCollector` records the member. Same oracle role as
        # `method_return_types`: Steep types the whole RHS (arrays, hashes,
        # comparison/arithmetic chains, and — once the class's RBS exists —
        # `new`-bearing collection builders), so rbs_infer#37 doesn't
        # re-implement chain typing.
        def constant_types(source_code, file:) = answered(:constant_types, file, source_code, file:)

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
          answered(:unreachable_branch_ranges, file, source_code, file:)
        end

        private

        def ruby_local_var_types_per_method(source_code, file:)
          typing = type_check(source_code, file:)
          return {} unless typing

          result = Hash.new { |h, k| h[k] = {} }

          typing.each_typing do |node, type|
            # :lvasgn = local variable assignment (x = expr)
            # :procarg0 = single block parameter (|x|)
            # :arg = block parameter in multi-param blocks (|x, y|);
            #        also matches def params, but those are typically untyped and get filtered below
            type_str = local_var_type(node, type) or next

            # A body checked with `@type self_method:` has no enclosing `def` — an ERB template
            # compiles to a method at runtime, so its code is top-level in the source. Dropping
            # those locals loses every block param a template binds (`@posts.each do |post|`),
            # which is what types a helper's argument at the call site.
            method_name = find_enclosing_method(node, typing) || self_method_name(typing) or next
            result[method_name][node.children[0].to_s] = type_str
          end

          result
        end

        def ruby_local_var_read_types(source_code, file:)
          typing = type_check(source_code, file:)
          return {} unless typing

          result = {}
          typing.each_typing do |node, type|
            next unless node.type == :lvar

            type_str = TypeFormatter.format_type(type)
            # An unusable answer defers to the per-method map rather than
            # overriding it with nothing.
            next if %w[untyped bot].include?(type_str)

            result[[node.loc.line, node.loc.column]] = type_str
          end
          result
        end

        def ruby_constant_types(source_code, file:)
          typing = type_check(source_code, file:)
          return {} unless typing

          result = {}
          typing.each_typing do |node, type|
            next unless node.type == :casgn

            type_str = TypeFormatter.format_type(type)
            next if %w[untyped bot void].include?(type_str)

            result[node.children[1].to_s] = type_str
          end
          result
        end

        def ruby_unreachable_branch_ranges(source_code, file:)
          typing = type_check(source_code, file:)
          return [] unless typing

          typing.errors.filter_map do |error|
            next unless error.is_a?(Steep::Diagnostic::Ruby::UnreachableBranch)

            range = error.node&.loc&.expression
            next unless range

            byte_offset(source_code, range.begin_pos)...byte_offset(source_code, range.end_pos)
          end
        end

        def local_var_type(node, type)
          return unless %i[lvasgn procarg0 arg].include?(node.type) && node.children[0].is_a?(Symbol)

          type_str = TypeFormatter.format_type(type)
          type_str unless %w[untyped nil bot].include?(type_str)
        end

        def rust_local_var_types_per_method(source_code, file:)
          nodes, self_method = rust_nodes(source_code, file)

          nodes.each_with_object(Hash.new { |h, k| h[k] = {} }) do |node, result|
            next unless local_var_node?(node)

            method_name = node.method_name || self_method or next
            result[method_name][node.name] = node.type
          end
        end

        def local_var_node?(node)
          %w[lvasgn procarg0 arg].include?(node.kind) && node.name && !%w[untyped nil bot].include?(node.type)
        end

        def rust_local_var_read_types(source_code, file:)
          nodes, = rust_nodes(source_code, file)

          nodes.each_with_object({}) do |node, result|
            next unless node.kind == "lvar" && !%w[untyped bot].include?(node.type)

            result[[node.first_line, node.column]] = node.type
          end
        end

        def rust_constant_types(source_code, file:)
          nodes, = rust_nodes(source_code, file)

          nodes.each_with_object({}) do |node, result|
            next unless node.kind == "casgn" && !%w[untyped bot void].include?(node.type)

            result[node.name] = node.type
          end
        end

        def rust_unreachable_branch_ranges(source_code, file:)
          session, typing = rust_checked(source_code, file)
          return [] unless typing

          session.unreachable_branches(typing).map do |first, last|
            byte_offset(source_code, first)...byte_offset(source_code, last)
          end
        end

        def rust_nodes(source_code, file)
          session, typing = rust_checked(source_code, file)
          return [[], nil] unless typing

          @rust_nodes ||= {}.compare_by_identity
          @rust_nodes[typing] ||= [
            session.typed_nodes(typing).map do |kind, *range, answer, name, method|
              RustNode.new(kind, *range, TypeFormatter.format_answer(answer), name, method)
            end,
            session.self_method(typing)
          ]
        end

        def self_method_name(typing)
          root = typing.source.node or return nil
          (typing.source.mapping[root] || []).each do |annot|
            return annot.method_name.to_s if annot.is_a?(Steep::AST::Annotation::SelfMethod)
          end
          nil
          nil
        end

        def find_enclosing_method(node, typing)
          # Walk up from the node to find the enclosing def
          # Since Parser AST nodes don't have parent pointers, we search
          # through the typing's source node tree
          source_node = typing.source.node
          find_method_for_node(source_node, node)
        end

        def find_method_for_node(root, target)
          current_method = nil
          search_for_method(root, target, current_method)
        end

        def search_for_method(node, target, current_method)
          return nil unless node.is_a?(Parser::AST::Node)

          if node.type == :def
            current_method = node.children[0].to_s
          elsif node.type == :defs
            current_method = node.children[1].to_s
          end

          return current_method if node.equal?(target)

          node.children.each do |child|
            result = search_for_method(child, target, current_method)
            return result if result
          end

          nil
        end
      end
    end
  end
end
