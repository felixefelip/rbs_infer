class RbsInfer::Signatures::SteepBridge
  class ForwardingAnalyzer
    def initialize(steep_bridge:)
      @steep_bridge = steep_bridge
    end

    # Methods whose parameter list ends in `...`, after required positionals
    # only, mapped to the one method they hand it to, with the number of
    # positionals the call writes ahead of `...` (`leading`):
    #
    #   { "email" => { kind: :instance, class_name: "User", method_name: "email", leading: 0 } }
    #
    # for
    #
    #   def email(...)
    #     _ = user
    #     _.email(...)
    #   end
    #
    # which is what `delegate :email, to: :user` writes. `...` accepts whatever
    # the call it forwards to accepts, so that call's DECLARATION is the
    # method's parameter list — and which method the call resolves to is the
    # checker's to say.
    #
    # Only where every forwarding call in the body resolves to the same one
    # method: two different callees accept two different lists, and nothing
    # here picks between them. Keys are `name`, or `self.name` for singletons.
    #
    # Where the checker rejected the call — a receiver that may be nil — the
    # entry carries the receiver's type instead, `{ receiver_type: "User?",
    # method_name: "email" }`, and which method that reaches is the one rule
    # every nilable call follows (`MethodTypeResolver#optimistic_receiver`).
    # Nothing here decides it.
    def forwarded_call_targets(source_code, file:)
      typing = @steep_bridge.type_check(source_code, file:)
      return {} unless typing

      targets = {}
      each_forwarding_def(typing.source.node) do |def_node, method_key|
        callees = forwarding_calls(def_node).map { |send_node| target(typing, send_node) }
        next if callees.empty? || callees.any?(&:nil?) || callees.uniq.size != 1

        targets[method_key] = callees.first
      end
      targets
    end

    private

    def each_forwarding_def(node, &block)
      return unless node.is_a?(Parser::AST::Node)

      if %i[def defs].include?(node.type) && forwards?(node)
        name = node.type == :defs ? node.children[1] : node.children[0]
        yield node, node.type == :defs ? "self.#{name}" : name.to_s
      end

      node.children.each { |child| each_forwarding_def(child, &block) }
    end

    # `(...)`, after required positionals only.
    def forwards?(def_node)
      args = def_node.type == :defs ? def_node.children[2] : def_node.children[1]
      return false unless args.is_a?(Parser::AST::Node) && args.children.last&.type == :forward_arg

      args.children[..-2].all? { |arg| arg.type == :arg }
    end

    def target(typing, send_node)
      count = leading(send_node) or return nil
      callee(typing, send_node)&.merge(leading: count)
    end

    # How many plain positionals the call writes ahead of `...`; nil for
    # anything else there, whose share of the callee's list is not a count.
    def leading(send_node)
      written = send_node.children.drop(2)[..-2]
      plain = written.none? { |argument| %i[splat kwargs hash block_pass forwarded_args].include?(argument.type) }
      written.size if plain
    end

    # The calls in the body that pass `...` on, stopping at a body of its own.
    def forwarding_calls(def_node)
      body = def_node.type == :defs ? def_node.children[3] : def_node.children[2]
      calls = []
      walk(body) do |node|
        next unless %i[send csend].include?(node.type)

        calls << node if node.children.drop(2).any? { |argument| argument.is_a?(Parser::AST::Node) && argument.type == :forwarded_args }
      end
      calls
    end

    def walk(node, &block)
      return unless node.is_a?(Parser::AST::Node)
      return if %i[def defs class module sclass].include?(node.type)

      yield node
      node.children.each { |child| walk(child, &block) }
    end

    # The one method a call resolved to, or nil when it resolved to several
    # (a union receiver whose halves declare it apart). A call the checker
    # resolved to none answers with its receiver's type.
    def callee(typing, send_node)
      call = typing.call_of(node: send_node)
      decls = call.respond_to?(:method_decls) ? call.method_decls.to_a : []
      return unresolved(typing, send_node) if decls.empty?

      names = decls.map(&:method_name).uniq
      return nil unless names.size == 1

      name = names.first
      kind = name.is_a?(Steep::SingletonMethodName) ? :singleton : :instance
      { kind: kind, class_name: name.type_name.to_s.delete_prefix("::"), method_name: name.method_name.to_s }
    rescue Steep::Typing::UnknownNodeError
      nil
    end

    def unresolved(typing, send_node)
      receiver = send_node.children[0] or return nil
      type = RbsInfer::Signatures::SteepBridge::TypeFormatter.format_type(typing.type_of(node: receiver))
      return nil if type.nil? || type == "untyped"

      { receiver_type: type, method_name: send_node.children[1].to_s }
    rescue Steep::Typing::UnknownNodeError
      nil
    end
  end
end
