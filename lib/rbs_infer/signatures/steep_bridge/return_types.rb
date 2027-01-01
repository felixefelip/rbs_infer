# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # What Steep says each method's body evaluates to, keyed by name and by
      # receiver kind.
      #
      # This is ONE source of return type, not the decision: combining it with
      # chain resolution, attr types and previously-generated RBS is the job of
      # `RbsInfer::Inference::ReturnTypeResolver`, which consumes this class.
      module ReturnTypes
        # What Steep gave each method's body, for one receiver kind, keyed by the
        # module that owns the `def` as well as by its name.
        #
        # By name alone, two classes in one file defining `name` wrote one entry,
        # and each read the other's: `Account#name` (`user.name`, `"Ana"`) came
        # out `"Ana"?` from `Order#name` (`_&.name`) written below it, and the
        # wrong type then stood as `Account#name`'s own declaration on the next
        # run.
        class ReturnTable
          def initialize
            @types = {} # : Hash[[String, String], String]
            @owners = Hash.new { |hash, name| hash[name] = [] } # : Hash[String, Array[String]]
          end

          # Every `def` is recorded as defining its name, typed or not: an owner
          # whose body Steep could not type still makes the name ambiguous.
          def define(owner, name, type)
            @owners[name] |= [owner]
            @types[[owner, name]] = type if type
          end

          def empty?
            @types.empty?
          end

          # Whether Steep typed the body of `owner#name` as `untyped`, which
          # `lookup` answers as it does a method the file does not define.
          def untyped?(owner, name)
            @owners.fetch(name, []).include?(owner) && !@types.key?([owner, name])
          end

          # The type of `owner#name`'s body. Read by name alone only where one
          # owner in the file defines that name, which is every case the name-keyed
          # table read correctly: a `def` this walk attributes to another module
          # than the caller does (one inside a `Struct.new do … end`) is still
          # found, and an ambiguous name is not answered with another owner's
          # type.
          def lookup(owner, name)
            own = @types[[owner, name]]
            return own if own

            owners = @owners.fetch(name, [])
            @types[[owners.first, name]] if owners.size == 1
          end

          # `{ name => type }` for the names one owner defines.
          def to_h
            @owners.each_with_object({}) do |(name, owners), hash|
              next unless owners.size == 1

              type = @types[[owners.first, name]]
              hash[name] = type if type
            end
          end
        end

        module_function

        # The tables `method_return_types_by_kind` answers, from the rows
        # `SteepRust::Session#method_returns` gives.
        def tables(rows)
          tables = { instance: ReturnTable.new, singleton: ReturnTable.new }
          rows.each do |singleton, owner, name, *answers|
            type = returned(*answers)
            tables[singleton ? :singleton : :instance].define(owner, name, type == "untyped" ? nil : type)
          end
          tables
        end

        # `answer` is nil for a `def` with no body, which evaluates to nil.
        def returned(answer, mismatch, block_body)
          return "nil" if answer.nil?

          type = TypeFormatter.format_answer(answer)
          block_generic(type, mismatch, block_body) || type
        end

        # For `.map`/`.collect` the return is always `Array[block body type]`: the
        # actual type of a `BlockBodyTypeMismatch` when there is one, or the type of
        # the block's last expression when it is more precise.
        def block_generic(type, mismatch, block_body)
          element = usable(mismatch)
          return "Array[#{element}]" if element

          element = usable(block_body) or return nil
          "Array[#{element}]" unless type == "Array[#{element}]"
        end

        def usable(answer)
          type = answer && TypeFormatter.format_answer(answer)
          type unless %w[untyped bot].include?(type)
        end
      end
    end
  end
end
