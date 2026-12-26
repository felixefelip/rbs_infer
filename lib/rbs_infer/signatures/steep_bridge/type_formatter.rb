class RbsInfer::Signatures::SteepBridge
  class TypeFormatter
    class << self
      def format_type(rbs_type) = format_text(rbs_type.to_s)

      # A type as `SteepRust::Session` answers it: `:logic`, a tuple's
      # elements, or the text of any other type.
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
    end
  end
end
