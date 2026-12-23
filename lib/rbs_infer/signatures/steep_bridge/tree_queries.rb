# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # The queries answered by walking a checked source's tree, each asked of
      # the side `RBS_INFER_BRIDGE` names: the analyzers read a `CheckedTree`,
      # never a typing.
      module TreeQueries
        Trees = Data.define(:bridge, :side) do
          def checked(source_code, file:) = bridge.checked_tree(side, source_code, file:)
        end

        def forwarded_block_requirements(source_code, file:, open_signatures:)
          answered(:forwarded_block_requirements, file, source_code, file:, open_signatures:)
        end

        def forwarded_call_targets(source_code, file:) = answered(:forwarded_call_targets, file, source_code, file:)

        def handed_block_params(source_code, file:) = answered(:handed_block_params, file, source_code, file:)

        def stored_block_self_types(source_code, file:) = answered(:stored_block_self_types, file, source_code, file:)

        def ivar_write_types(source_code, file:, target_class:, singleton:)
          answered(:ivar_write_types, file, source_code, file:, target_class:, singleton:)
        end

        def ivar_write_types_per_method(source_code, file:, target_class:)
          answered(:ivar_write_types_per_method, file, source_code, file:, target_class:)
        end

        def with_stored_keys(source_code, file:, target_class:, ivar:, type:)
          answered(:with_stored_keys, file, source_code, file:, target_class:, ivar:, type:)
        end

        # `{ owner => { "@@x" => "T" } }` for the class variables `parsed`'s code
        # assigns; see `ClassVariableWriteAnalyzer#by_owner`.
        def class_variable_types(parsed, target_class:, owners:)
          answered(:class_variable_types, parsed&.path, parsed, target_class:, owners:)
        end

        def checked_tree(side, source_code, file:)
          return rust_checked_tree(source_code, file) if side == :rust

          typing = type_check(source_code, file:) or return nil
          checked_trees[typing] ||= CheckedTree::Steep.new(typing, constructor_bindings: @constructor_bindings,
                                                                   literal_methods: @literal_method_registry)
        end

        private

        %i[forwarded_block_requirements forwarded_call_targets handed_block_params stored_block_self_types
           ivar_write_types ivar_write_types_per_method with_stored_keys class_variable_types].each do |query|
          define_method(:"ruby_#{query}") { |*arguments, **keywords| tree_query(:ruby, query, *arguments, **keywords) }
          define_method(:"rust_#{query}") { |*arguments, **keywords| tree_query(:rust, query, *arguments, **keywords) }
        end

        def tree_query(side, query, *, **keywords)
          case query
          when :forwarded_call_targets then ForwardingAnalyzer.new(trees: trees(side))
          when :class_variable_types
            return ClassVariableWriteAnalyzer.new(trees: trees(side)).by_owner(*, **keywords)
          when :ivar_write_types, :ivar_write_types_per_method, :with_stored_keys then ivar_write_analyzer(side)
          else BlockAnalyzer.new(trees: trees(side))
          end.public_send(query, *, **keywords)
        end

        def trees(side) = (@trees ||= {})[side] ||= Trees.new(self, side)

        def ivar_write_analyzer(side)
          (@ivar_write_analyzers ||= {})[side] ||=
            IvarWriteAnalyzer.new(trees: trees(side))
        end

        def rust_checked_tree(source_code, file)
          session, typing = rust_checked(source_code, file)
          return nil unless typing

          checked_trees[typing] ||= CheckedTree::Rust.new(session, typing,
                                                          registry: rust_registry(SteepEnvironment.steep_context))
        end

        def checked_trees = @checked_trees ||= {}.compare_by_identity
      end
    end
  end
end
