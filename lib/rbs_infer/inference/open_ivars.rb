# frozen_string_literal: true

module RbsInfer
  module Inference
    # The ivars of a class whose every value its own file does not spell out, so
    # a literal written there is one value among others the class does not name:
    # one a class it shares instances with writes too (`class Kid < Base` and
    # `Base` have one `@kind`), and one assigned through a form that does not say
    # the value (`@count += 1`, `rescue => @error`, `@a, @b = pair`).
    class OpenIvars
      def initialize(source_index:, parse_cache:, mixin_index:, rbs_definition_resolver:)
        @source_index = source_index
        @parse_cache = parse_cache
        @mixin_index = mixin_index
        @resolver = rbs_definition_resolver
        @names = {}
      end

      # `type`, the type of `@ivar` as `class_name`'s code in `file` writes it,
      # with the symbols and integers widened to their class when `@ivar` is open.
      def widen(type, ivar, class_name:, file:)
        return type if type.nil? || !type.match?(/[:\d]/)
        return type unless names(class_name, file).include?(ivar)

        members = TypeUnion.flatten_union(type)
        widened = members.map { |member| widen_member(member) }
        widened == members ? type : IvarTypeSet.new.tap { |set| set.add(widened.join(" | ")) }.emit
      end

      private

      WIDENED = %w[Symbol Integer].freeze
      private_constant :WIDENED

      def widen_member(member)
        widened = RbsInfer::Signatures::RbsParserUtil.widen_literal_type(member)
        WIDENED.include?(widened) ? widened : member
      end

      def names(class_name, file)
        @names[[class_name, file]] ||=
          writes_in(class_name).each_with_object(Set.new) do |(path, writes), names|
            names.merge(path == file ? writes.unspelled : writes.all)
          end | shared_with(class_name)
      end

      def shared_with(class_name)
        hosts = @mixin_index.hosts_of(class_name) | @mixin_index.extenders_of(class_name)
        @resolver.types_sharing_instances([class_name, *hosts])
                 .reject { |name| name == class_name }
                 .flat_map { |name| writes_in(name).map { |_, writes| writes.all } }
                 .reduce(Set.new, :|)
      end

      # `[file, writes]` for each file that writes the body of `class_name`.
      def writes_in(class_name)
        @source_index.files_referencing(class_name).filter_map do |file|
          entry = @parse_cache.get(file) or next
          writes = Writes.by_class(entry.result)[class_name]
          [file, writes] if writes
        end
      end

      # What a class body in one file assigns: every ivar, and those assigned
      # through a form that does not spell the value.
      Writes = Struct.new(:all, :unspelled) do
        def self.by_class(result)
          @by_class ||= ObjectSpace::WeakKeyMap.new
          @by_class[result] ||= Visitor.new.tap { |visitor| result.value.accept(visitor) }.by_class
        end
      end

      class Visitor < Prism::Visitor
        attr_reader :by_class

        def initialize
          @by_class = {}
          @nesting = []
          super
        end

        def visit_class_node(node) = within(node) { super }
        def visit_module_node(node) = within(node) { super }

        def visit_instance_variable_write_node(node) = record(node, spelled: true) { super }
        def visit_instance_variable_or_write_node(node) = record(node, spelled: true) { super }
        def visit_instance_variable_and_write_node(node) = record(node, spelled: true) { super }
        def visit_instance_variable_operator_write_node(node) = record(node, spelled: false) { super }

        def visit_multi_write_node(node)
          spelled_targets.merge(RbsInfer::AST::MultiWriteDecomposer.ivar_pairs(node).map(&:first))
          super
        end

        def visit_instance_variable_target_node(node)
          record(node, spelled: spelled_targets.include?(node)) { super }
        end

        private

        def spelled_targets = @spelled_targets ||= Set.new.compare_by_identity

        def within(node)
          name = RbsInfer::Analyzer.extract_constant_path(node.constant_path).to_s
          @nesting.push(name)
          yield
        ensure
          @nesting.pop
        end

        def record(node, spelled:)
          writes = (@by_class[@nesting.join("::").delete_prefix("::")] ||= Writes.new(Set.new, Set.new))
          name = node.name.to_s.delete_prefix("@")
          writes.all << name
          writes.unspelled << name unless spelled
          yield
        end
      end
      private_constant :Writes, :Visitor
    end
  end
end
