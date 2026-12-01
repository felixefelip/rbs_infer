# frozen_string_literal: true

module RbsInfer
  module Inference
    # What `...` holds in a method that takes it after `leading` required
    # positionals of its own: the parameters its signature declares past those,
    # as the previous pass wrote them (`ForwardedParametersResolver` gives them
    # the names of the method the body forwards to).
    #
    # `positionals` are `[name, type]` for the required positionals, the only ones
    # every call passes in order; `keywords` are `{ name => type }`. Nil where the
    # signature is not one list, or does not reach past `leading`.
    ForwardedParams = Struct.new(:positionals, :keywords) do
      def self.of(method_type_resolver, kind, owner, method_name, leading)
        lists = method_type_resolver.resolve_method_parameters(kind, owner, method_name)
        function = parsed(lists.first) if lists.size == 1
        return unless function && function.required_positionals.size >= leading

        new(positionals_past(function, leading), keywords_of(function))
      end

      def self.positionals_past(function, leading)
        function.required_positionals.drop(leading).map { |param| [param.name&.to_s, param.type.to_s] }
      end

      def self.parsed(list)
        function = RBS::Parser.parse_method_type("#{list} -> untyped").type
        function if function.is_a?(RBS::Types::Function)
      rescue RBS::ParsingError
        nil
      end

      def self.keywords_of(function)
        function.required_keywords.merge(function.optional_keywords).to_h { |name, param| [name.to_s, param.type.to_s] }
      end

      def self.forwarding?(params)
        params.respond_to?(:keyword_rest) && params.keyword_rest.is_a?(Prism::ForwardingParameterNode)
      end

      def names = positionals.map(&:first).take_while(&:itself) + keywords.keys
    end
  end
end
