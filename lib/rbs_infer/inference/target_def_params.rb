# frozen_string_literal: true

module RbsInfer
  module Inference
    # The parameter names the target's defs declare, for mapping a call site's
    # arguments onto them.
    #
    # Keywords come AFTER positionals: `NewCallCollector::CallArguments#for_params` maps
    # positional args by index (which can only reach the requireds+optionals
    # prefix) and kwargs by name, so the order preserves the positional mapping.
    #
    # A rest param sits between the two, where its index is, marked by
    # `RestParamMarker` — see there for what the marker is and why it travels
    # in the list itself.
    #
    # A def that takes `...` takes, past its own parameters, those its signature
    # gives `...` (`ForwardedParams`), so a call site's arguments reach them too.
    class TargetDefParams
      def initialize(target_class:, parsed_target:, method_type_resolver:)
        @target_class = target_class
        @method_type_resolver = method_type_resolver
        @collector = RbsInfer::AST::DefCollector.new(target_class: target_class)
        parsed_target&.tree&.accept(@collector)
      end

      # `{ "notify" => ["user", "message"] }`.
      def by_name
        methods.to_h { |defn, names| [defn.name.to_s, names] }
      end

      # `by_name` plus each list under its method's `MethodKey`, which is what an
      # owner-matched call site is filed under: two nested owners' homonyms share
      # the bare entry, and only one of them wrote its parameters there.
      def by_key
        by_name.merge(methods.to_h { |defn, names| [key(defn), names] })
      end

      def initialize_positionals
        init_def = @collector.defs.find { |d| d.name == :initialize }
        init_def&.parameters ? positionals(init_def.parameters) : []
      end

      private

      def methods
        @methods ||= @collector.defs.filter_map do |defn|
          next if defn.name == :initialize || defn.parameters.nil?

          names = positionals(defn.parameters) + forwarded(defn) + keywords(defn.parameters)
          [defn, names] unless names.empty?
        end
      end

      def positionals(params)
        names = (params.requireds + params.optionals).filter_map { |p| p.name.to_s if p.respond_to?(:name) }
        rest = RestParamMarker.name_from(params)
        rest ? names << RestParamMarker.mark(rest) : names
      end

      def forwarded(defn)
        params = defn.parameters
        return [] unless ForwardedParams.forwarding?(params)

        owner = MethodKey.qualify_owner(@target_class, @collector.owner_of(defn)) || @target_class
        kind = @collector.class_method?(defn) ? :singleton : :instance
        ForwardedParams.of(@method_type_resolver, kind, owner, defn.name.to_s, params.requireds.size)&.names || []
      end

      def keywords(params)
        params.keywords.map { |p| p.name.to_s } + RestParamMarker.keyword_markers(params)
      end

      def key(defn)
        owner = MethodKey.qualify_owner(@target_class, @collector.owner_of(defn))
        MethodKey.for(defn.name, owner: owner, kind: @collector.class_method?(defn) ? :class_method : :method)
      end
    end
  end
end
