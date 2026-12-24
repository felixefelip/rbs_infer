# frozen_string_literal: true

module RbsInfer
  module Signatures
    # The checker's rules rbs_infer asks outside a check, each asked of the
    # side `RBS_INFER_BRIDGE` names.
    module SteepCalls
      module_function

      def marker_name_for(class_name, method_name)
        answered(:marker_name_for, class_name.to_s, method_name.to_s)
      end

      def pascal_case(method_name) = answered(:pascal_case, method_name.to_s)

      def valid_method_name?(method_name) = answered(:valid_method_name?, method_name.to_s)

      # `{ [method name, def line] => Set[local name] }`: the locals of each
      # method `Contracts::AliasResolver.local_aliases` reads as a reader of
      # `self`, for the methods that have any.
      def local_aliases(source, path:) = answered(:local_aliases, source, path.to_s)

      # `source` with `annotations` written into each declaration of the scope
      # `anchor` names, or appended where it has none.
      def inject_annotations(source, annotations:, anchor:)
        answered(:inject_annotations, source, Array(annotations), anchor.to_s)
      end

      # `source` with `# @type self:` on the signature line of each method of
      # the scope `anchor` names that `defs` gives a self type.
      def inject_defs(source, defs:, anchor:) = answered(:inject_defs, source, defs, anchor.to_s)

      def answered(query, *arguments)
        rust = lambda do
          SteepBridge::RustChecker.load!
          send(:"rust_#{query}", *arguments)
        end
        return rust.call if SteepBridge::RustChecker.mode == "rust"

        ruby = send(:"ruby_#{query}", *arguments)
        SteepBridge::RustChecker.compare(query, nil, ruby, &rust)
        ruby
      end

      def ruby_marker_name_for(class_name, method_name)
        Steep::Postconditions::MarkerNaming.marker_name_for(class_name, method_name)
      end

      def rust_marker_name_for(class_name, method_name) = SteepRust.marker_name_for(class_name, method_name)

      def ruby_pascal_case(method_name) = Steep::Postconditions::MarkerNaming.pascal_case(method_name)

      def rust_pascal_case(method_name) = SteepRust.pascal_case(method_name)

      def ruby_valid_method_name?(method_name) = Steep::Postconditions::MarkerNaming.valid_method_name?(method_name)

      def rust_valid_method_name?(method_name) = SteepRust.valid_method_name?(method_name)

      def ruby_inject_annotations(source, annotations, anchor)
        Steep::Source::ModuleSelfTypes.inject(source, annotations:, anchor:)
      end

      def rust_inject_annotations(source, annotations, anchor)
        SteepRust.inject_annotations(source, annotations, anchor)
      end

      def ruby_inject_defs(source, defs, anchor) = Steep::Source::ModuleSelfTypes.inject_defs(source, defs:, anchor:)

      def rust_inject_defs(source, defs, anchor)
        return source unless defs.is_a?(Hash)

        SteepRust.inject_defs(source, defs.map { |name, type| [name.to_s, (type if type.is_a?(String))] }, anchor)
      end

      def ruby_local_aliases(source, path)
        root = Steep::Source.new_parser.parse(::Parser::Source::Buffer.new(path, 1, source: source))
        defs = [] # : Array[Parser::AST::Node]
        each_def(root) { |node| defs << node }
        defs.each_with_object({}) do |node, result|
          locals = def_local_aliases(node)
          result[[def_name(node), node.loc.line]] = locals.to_set unless locals.empty?
        end
      end

      def def_name(node) = (node.type == :defs ? node.children[1] : node.children[0]).to_s

      def def_local_aliases(node)
        body = node.type == :defs ? node.children[3] : node.children[2]
        body ? Steep::Contracts::AliasResolver.local_aliases(body).keys.map(&:to_s) : []
      end

      def rust_local_aliases(source, path)
        SteepRust.local_aliases(source, path).each_with_object({}) do |(name, line, locals), result|
          result[[name, line]] = locals.to_set unless locals.empty?
        end
      end

      def each_def(node, &)
        return unless node.is_a?(::Parser::AST::Node)

        yield node if %i[def defs].include?(node.type)
        node.children.each { |child| each_def(child, &) }
      end
    end
  end
end
