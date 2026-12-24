class RbsInfer::Signatures::SteepBridge
  class TypeFormatter
    class << self
      def format_type(steep_type)
        # `Steep::AST::Types::Logic::*` are internal types Steep uses for
        # predicate-narrowing flow analysis (e.g., the body of
        # `def x?; !@y.nil?; end` types as `Logic::Not`). They have no
        # valid RBS surface form — `to_s` emits `<% Steep::AST::Types::Logic::Not %>`,
        # which then leaks into generated RBS. Collapse all of them to
        # `bool` since that's the user-visible meaning of any predicate
        # return.
        return "bool" if steep_type.is_a?(Steep::AST::Types::Logic::Base)

        # A type RBS cannot spell (`Steep::AST::Types::NotInRBS`) — the members
        # of a set, the method a reflection names, what an object built with
        # known values holds — is where the exactness stops, here as in the
        # checker: each one is written as its `back_type`, the way
        # `Factory#type_1` and the specialization sidecar write it. An RBS type
        # handed in is left alone.
        if steep_type.class.name&.start_with?("Steep::AST::Types::")
          steep_type = Steep::Specializations.rbs_writable(steep_type)
        end

        # Steep writes a tuple `["a", "b"]` and RBS writes it `[ "a", "b" ]`.
        # The file being written is RBS, and the same type reaching it by two
        # routes — Steep's answer here, an RBS type object elsewhere — must not
        # come out spelled two ways in one signature.
        if steep_type.is_a?(Steep::AST::Types::Tuple)
          return "[ #{steep_type.types.map { |element| format_type(element) }.join(", ")} ]"
        end

        format_text(erase_type_variables(steep_type).to_s)
      end

      # A type as `SteepRust::Session` answers it: `:logic`, a tuple's
      # elements, or the text `format_type` rewrites.
      def format_answer(answer)
        case answer
        when :logic then "bool"
        when Array then "[ #{answer.map { |element| format_answer(element) }.join(", ")} ]"
        else format_text(answer)
        end
      end

      def format_text(str) # rubocop:todo Metrics/MethodLength
        # Remove leading :: from all type names
        str = str.gsub(/(^|[\[(, |])::/) { ::Regexp.last_match(1) }

        # Normalize record key format: { :sym => Type } → { sym: Type }
        str = str.gsub(/:(\w+) =>/, '\1:')

        # Normalize nilable types in nested contexts: (Type | nil) → Type?
        #
        # Through `nilablize` rather than by appending, here and in the four
        # spellings below: what the `?` may be appended to bare is one question
        # with one answer, and hand-rolling it got the answer wrong for a proc —
        # `^() -> Symbol?` is a proc whose RETURN is optional
        # (felixefelip/rbs_infer#237).
        str = str.gsub(/\(([^|()]+) \| nil\)/) { nilablize(::Regexp.last_match(1).strip) }
        str = str.gsub(/\(nil \| ([^|()]+)\)/) { nilablize(::Regexp.last_match(1).strip) }

        # Normalize void out of union types: (void | T) → T?
        # void in a union means "return value not used in that branch", treat as nil
        if str =~ /\A\(/ && str.include?("void")
          parts = str.gsub(/\A\(|\)\z/, "").split(/\s*\|\s*/)
          parts.reject! { |p| p == "void" }
          parts.reject! { |p| p == "nil" }
          if parts.empty?
            return "void"
          elsif parts.size == 1
            return nilablize(parts.first)
          else
            return nilablize("(#{parts.join(" | ")})")
          end
        end

        # Normalize (T | nil) to T?
        if str =~ /\A\((.+) \| nil\)\z/
          inner = ::Regexp.last_match(1).strip
          return nilablize(inner) unless inner.include?("|")
        end
        if str =~ /\A\(nil \| (.+)\)\z/
          inner = ::Regexp.last_match(1).strip
          return nilablize(inner) unless inner.include?("|")
        end

        str
      end

      def nilablize(type_str)
        RbsInfer::Signatures::RbsParserUtil.nilablize(type_str)
      end

      def erase_type_variables(steep_type)
        return steep_type unless steep_type.respond_to?(:subst)

        variables = steep_type.free_variables
        return steep_type if variables.empty?

        steep_type.subst(
          Steep::Interface::Substitution.new(
            dictionary: variables.to_h { |variable| [variable, Steep::AST::Types::Any.instance] },
            instance_type: Steep::AST::Types::Instance.instance,
            module_type: Steep::AST::Types::Class.instance,
            self_type: Steep::AST::Types::Self.instance
          )
        )
      end

      def intrinsic_type_of(node, typing) # rubocop:todo Metrics/MethodLength
        case node.type
        when :nil
          Steep::AST::Builtin.nil_type
        when :str, :dstr
          Steep::AST::Builtin::String.instance_type
        when :int
          Steep::AST::Builtin::Integer.instance_type
        when :float
          Steep::AST::Builtin::Float.instance_type
        when :sym, :dsym
          Steep::AST::Builtin::Symbol.instance_type
        when :true
          Steep::AST::Types::Literal.new(value: true)
        when :false
          Steep::AST::Types::Literal.new(value: false)
        when :regexp
          Steep::AST::Builtin::Regexp.instance_type
        else
          begin
            typing.type_of(node: node)
          rescue StandardError
            nil
          end
        end
      end
    end
  end
end
