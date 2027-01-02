# frozen_string_literal: true

module RbsInfer
  module Signatures
    # Whether a type is a declared one with some of its `untyped` replaced.
    module UntypedHoles
      module_function

      # Whether `filled` is `holed` with some of its `untyped` replaced: the same
      # shape everywhere else.
      def filled?(holed, filled)
        untyped_holes_filled?(RBS::Parser.parse_type(holed), RBS::Parser.parse_type(filled))
      rescue RBS::ParsingError
        false
      end

      def untyped_holes_filled?(holed, filled)
        return true if holed.is_a?(RBS::Types::Bases::Any)
        return union_fills_holes?(holed, filled) if filled.is_a?(RBS::Types::Union) && !holed.is_a?(RBS::Types::Union)
        return literal_fills_holes?(holed, filled) if literal_collection?(holed, filled)

        same_shape?(holed, filled) &&
          holed.each_type.zip(filled.each_type).all? { |hole, value| untyped_holes_filled?(hole, value) }
      end

      def same_shape?(holed, filled)
        return holed == filled unless holed.respond_to?(:map_type) && filled.respond_to?(:map_type)

        untyped_shape(holed) == untyped_shape(filled)
      end

      def literal_collection?(*types)
        types.any? { |type| type.is_a?(RBS::Types::Record) || type.is_a?(RBS::Types::Tuple) }
      end

      def literal_fills_holes?(holed, filled)
        return record_holes_filled?(holed, filled) if holed.is_a?(RBS::Types::Record)
        return untyped_hash?(holed) if filled.is_a?(RBS::Types::Record)

        untyped_array?(holed)
      end

      # A union fills the holes of one type where each of its members does and
      # none is that type again, its `nil` being the `?` of an optional.
      def union_fills_holes?(holed, filled)
        nils, values = filled.types.partition { |member| member.is_a?(RBS::Types::Bases::Nil) }
        optional = holed.is_a?(RBS::Types::Optional)
        return false unless optional == nils.any?

        type = optional ? holed.type : holed
        values.all? { |member| member != type && untyped_holes_filled?(type, member) }
      end

      # Whether `filled` is the nilable `holed` without its `nil`, and with some
      # of its `untyped` replaced.
      def filled_without_nil?(holed, filled)
        holes = union_members(RBS::Parser.parse_type(holed))
        values = union_members(RBS::Parser.parse_type(filled))
        kept = holes.grep_v(RBS::Types::Bases::Nil)
        return false if kept.size == holes.size || values.grep(RBS::Types::Bases::Nil).any?

        values.all? { |value| kept.any? { |hole| untyped_holes_filled?(hole, value) } }
      rescue RBS::ParsingError
        false
      end

      def union_members(type)
        case type
        when RBS::Types::Union then type.types.flat_map { |member| union_members(member) }
        when RBS::Types::Optional then union_members(type.type) + [RBS::Types::Bases::Nil.new(location: nil)]
        else [type]
        end
      end

      def record_holes_filled?(holed, filled)
        return false unless filled.is_a?(RBS::Types::Record)

        %i[fields optional_fields].all? do |kind|
          holes = holed.public_send(kind)
          values = filled.public_send(kind)
          holes.keys.sort == values.keys.sort && holes.all? { |key, hole| untyped_holes_filled?(hole, values[key]) }
        end
      end

      # `Hash[Symbol, untyped]` is the record with its keys and values unknown.
      def untyped_hash?(holed)
        return false unless holed.is_a?(RBS::Types::ClassInstance) && holed.name.name == :Hash && holed.args.size == 2

        key, value = holed.args
        symbol_key = key.is_a?(RBS::Types::Bases::Any) || key.to_s.delete_prefix("::") == "Symbol"
        symbol_key && value.is_a?(RBS::Types::Bases::Any)
      end

      # `Array[untyped]` is the tuple with its elements unknown.
      def untyped_array?(type) = type.is_a?(RBS::Types::ClassInstance) && type.to_s.sub(/\A::/, "") == "Array[untyped]"

      def untyped_shape(type)
        type.map_type { RBS::Types::Bases::Any.new(location: nil) }.to_s
      end
    end
  end
end
