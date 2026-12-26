# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # The queries answered by walking a checked source's tree.
      module TreeQueries
        extend Forwardable

        def_delegators :block_analyzer, :forwarded_block_requirements, :handed_block_params, :stored_block_self_types
        def_delegators :forwarding_analyzer, :forwarded_call_targets
        def_delegators :ivar_write_analyzer, :ivar_write_types, :ivar_write_types_per_method, :with_stored_keys

        # `{ owner => { "@@x" => "T" } }` for the class variables `parsed`'s code
        # assigns; see `ClassVariableWriteAnalyzer#by_owner`.
        def class_variable_types(parsed, target_class:, owners:)
          ClassVariableWriteAnalyzer.new(steep_bridge: self).by_owner(parsed, target_class:, owners:)
        end

        # The `CheckedTree` of a source, or nil where it could not be checked.
        def checked_tree(source_code, file:)
          session, typing = checked(source_code, file)
          return nil unless typing

          @checked_trees[typing] ||= CheckedTree.new(session, typing, registry: @registry)
        end

        private

        def block_analyzer = @block_analyzer ||= BlockAnalyzer.new(steep_bridge: self)

        def forwarding_analyzer = @forwarding_analyzer ||= ForwardingAnalyzer.new(steep_bridge: self)

        def ivar_write_analyzer = @ivar_write_analyzer ||= IvarWriteAnalyzer.new(steep_bridge: self)
      end
    end
  end
end
