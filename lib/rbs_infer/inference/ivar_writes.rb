# frozen_string_literal: true

module RbsInfer
  module Inference
    # The types a class, or a module nested in it, writes to its ivars, as the
    # checker answers them, with the literals of an ivar other code may set to
    # another value widened (`OpenIvars`).
    class IvarWrites
      def initialize(steep_bridge:, open_ivars:)
        @steep_bridge = steep_bridge
        @open_ivars = open_ivars
      end

      def types(parsed_target, scope, singleton:)
        found = @steep_bridge.ivar_write_types(parsed_target.source, file: parsed_target.path,
                                                                     target_class: scope, singleton:)
        widen_open(found, scope, parsed_target)
      end

      # By method name.
      def per_method(parsed_target, scope)
        return {} unless @steep_bridge && parsed_target&.source

        @steep_bridge.ivar_write_types_per_method(parsed_target.source, file: parsed_target.path, target_class: scope)
                     .transform_values { |ivars| widen_open(ivars, scope, parsed_target) }
      end

      def widen_open(types, scope, parsed_target)
        types.to_h { |name, type| [name, @open_ivars.widen(type, name, class_name: scope, file: parsed_target.path)] }
      end
    end
  end
end
