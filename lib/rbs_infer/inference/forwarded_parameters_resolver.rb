# frozen_string_literal: true

module RbsInfer::Inference
  # The parameter list of a method that takes `...`, filled in after the fact.
  # `def create(model, ...) = build(model, ...)` keeps `model` and takes, past
  # it, what `build` takes past its first positional.
  #
  # `def email(...) = user.email(...)` accepts exactly what `User#email` does —
  # `...` is "the same arguments, passed on". The collector cannot say what that
  # is (it does not know where `user` points), so it emits what `...` accepts in
  # general, `(*untyped, **untyped) ?{ (*untyped) -> untyped }`, and marks the
  # member. Here the checker says which method the forwarding call resolves to,
  # and that method's declaration supplies the list: one overload per declared
  # overload, block included. The return the earlier passes resolved stays.
  #
  # This is how `delegate` gets its parameters now that nothing reads the macro:
  # ActiveSupport writes `def email(...)` for every target whose parameters it
  # does not reflect on, and the signature `delegate` used to copy by hand
  # (felixefelip/rbs_infer#294) comes from the same declaration, through the
  # call the generated body makes.
  #
  # A list that names `self`, `instance` or `class` is declined: those mean the
  # callee's class there, and something else here.
  class ForwardedParametersResolver
    CONTEXTUAL = /(?<![\w:])(self|instance|class)(?![\w?!])/

    # What the collector writes for `...`, past the method's own parameters.
    FORWARDED = "(*untyped, **untyped) ?{ (*untyped) -> untyped } -> untyped"

    # Both are required: the bridge says where each `...` goes, and the
    # resolver reads what is declared there.
    def initialize(parsed_target:, steep_bridge:, method_type_resolver:)
      @parsed_target = parsed_target
      @steep_bridge = steep_bridge
      @method_type_resolver = method_type_resolver
    end

    def apply(members)
      return if @parsed_target.nil?

      selected = members.select { |m| %i[method class_method].include?(m.kind) && m.params_forward }
      return if selected.empty?

      targets = forwarded_call_targets
      return if targets.empty?

      selected.each do |member|
        target = targets[method_key(member)] or next
        member.signature = forward_lists(member, target)
      end
    end

    private

    def forwarded_call_targets = @steep_bridge.forwarded_call_targets(@parsed_target.source, file: @parsed_target.path)

    # The parameter lists alone, under the return the earlier passes resolved.
    def forward_lists(member, target)
      lists = callee_lists(target)
      return member.signature if lists.empty? || lists.any? { |list| list.match?(CONTEXTUAL) }

      forwarded(member.signature, lists, target[:leading]) || member.signature
    end

    # Every list a method the call reaches declares; none where one of them
    # declares none.
    def callee_lists(target)
      lists = callee_classes(target).map do |kind, class_name|
        @method_type_resolver.resolve_method_parameters(kind, class_name, target[:method_name])
      end
      lists.any?(&:empty?) ? [] : lists.flatten.uniq
    end

    # The method's own parameters, then each list past the positionals the
    # call writes ahead of `...`, one overload each, the return kept. Only the
    # collector's placeholder is replaced: anything else was settled by better
    # evidence.
    def forwarded(signature, lists, leading)
      name, written = signature.split(": ", 2)
      method_type = RBS::Parser.parse_method_type(written)
      return unless placeholder(method_type).to_s == FORWARDED

      overloads = lists.map { |list| past_leading(list, leading, method_type.type) or return nil }
      "#{name}: #{overloads.join(" | ")}"
    rescue RBS::ParsingError
      nil
    end

    # `list` past its first `leading` positionals, behind `own`'s own ones and
    # with its return; nil where those are not all required.
    def past_leading(list, leading, own)
      callee = RBS::Parser.parse_method_type("#{list} -> untyped")
      params = callee.type.required_positionals if callee.type.is_a?(RBS::Types::Function)
      return unless params && params.size >= leading

      positionals = own.required_positionals + params.drop(leading)
      callee.update(type: callee.type.update(required_positionals: positionals, return_type: own.return_type))
    end

    def placeholder(method_type)
      untyped = RBS::Types::Bases::Any.new(location: nil)
      method_type.update(type: method_type.type.update(required_positionals: [], return_type: untyped))
    end

    # `[kind, class]` of each method the call reaches. A call the checker
    # rejected names its receiver's type instead, and reaches what a call on
    # that receiver reaches by the rule every nilable call follows: `User?`
    # reaches `User` where nil does not have the method. A union of classes
    # that declare the method apart reaches each one's.
    def callee_classes(target)
      return [[target[:kind], target[:class_name]]] unless target[:receiver_type]

      receiver = @method_type_resolver.optimistic_receiver(target[:receiver_type], target[:method_name]) or return []
      TypeUnion.flatten_union(receiver).map do |member|
        singleton = member[/\Asingleton\((.+)\)\z/, 1]
        singleton ? [:singleton, singleton] : [:instance, member]
      end
    end

    def method_key(member)
      member.kind == :class_method ? "self.#{member.name}" : member.name
    end
  end
end
