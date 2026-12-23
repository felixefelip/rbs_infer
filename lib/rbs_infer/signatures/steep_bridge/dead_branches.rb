# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # The branches the checker proved cannot run (`Ruby::UnreachableBranch`),
      # as the character ranges of their nodes.
      class DeadBranches
        def initialize(ranges)
          @ranges = ranges
        end

        def cover?(node)
          range = node.loc&.expression or return false

          @ranges.any? { |first, last| first <= range.begin_pos && range.end_pos <= last }
        end
      end
    end
  end
end
