# frozen_string_literal: true

require "prism/translation/parser"
require "prism/translation/parser34"

module RbsInfer
  module Signatures
    class SteepBridge
      # What the analyzers that walk a source read off its check: the tree the
      # checker parsed and, per node of it, the type the check gave it and the
      # methods the call there resolved to.
      class CheckedTree
        Decl = Data.define(:singleton, :class_name, :method_name, :method_type)

        # The parser the checker reads a source with.
        module SourceParser
          class Builder < Prism::Translation::Parser::Builder
            def string_value(token) = value(token)

            self.emit_lambda = true
            self.emit_procarg0 = true
            self.emit_kwargs = true
            self.emit_forward_arg = true
          end

          def self.parse(code)
            parser = Prism::Translation::Parser34.new(Builder.new)
            parser.diagnostics.all_errors_are_fatal = true
            parser.diagnostics.ignore_warnings = true
            parser.parse(::Parser::Source::Buffer.new("(checked)", 1, source: code))
          end
        end

        def initialize(session, typing, registry:)
          @session = session
          @typing = typing
          @registry = registry
          @node = SourceParser.parse(session.code(typing))
          @nodes = Hash.new { |nodes, key| nodes[key] = [] }
          index(@node)
          read_types(session.typed_nodes(typing))
          @calls = read_calls(session.calls(typing))
          @dead = session.unreachable_branches(typing)
        end

        attr_reader :node

        # `{ method name => ivar name }`: the methods of `target_class` whose
        # one body memoizes or answers an ivar.
        def hash_holders(target_class, singleton)
          @session.hash_holders(@typing, target_class, singleton).to_h { |name, ivar| [name.to_sym, ivar] }
        end

        # `[confined, stores]`: whether every use of `names` only reads the hash
        # or stores into it (Steep's `HashMutation.confined?`), and how many
        # store.
        def hash_uses(names, singleton) = @session.hash_uses(@registry, names.map(&:to_s), singleton)

        def type_text(node) = @types[key(node)]

        def intrinsic_type_text(node) = INTRINSIC_TYPES.fetch(node.type.name) { type_text(node) }

        # `intrinsic_type_text`, with the value of a symbol or an integer. A
        # string may be changed in place, so the one written is not its value.
        def written_value_type_text(node)
          LITERAL_VALUES.include?(node.type) ? node.children[0].inspect : intrinsic_type_text(node)
        end

        # nil where the check recorded no call at `node`.
        def decls(node) = written_decls(@calls.dig(key(node), 0))

        # The decls of the `super(...)` a bare `super` was checked as.
        def super_decls(node) = written_decls(@calls.dig(key(node), 1))

        def each_typed_node(&)
          @typed_keys.each { |key| @nodes.fetch(key, []).each(&) }
        end

        def dead_branches = DeadBranches.new(@dead)

        INTRINSIC_TYPES = {
          "nil" => "nil", "str" => "String", "dstr" => "String", "int" => "Integer", "float" => "Float",
          "sym" => "Symbol", "dsym" => "Symbol", "true" => "true", "false" => "false", "regexp" => "Regexp"
        }.freeze
        LITERAL_VALUES = %i[int sym].freeze
        private_constant :INTRINSIC_TYPES, :LITERAL_VALUES

        private

        def read_calls(rows) = rows.to_h { |row| [[row[0].to_sym, *row[1, 4]], row[5, 2]] }

        def read_types(rows)
          typed = rows.map { |kind, *range, answer, _, _| [[kind.to_sym, *range], answer] }
          @typed_keys = typed.map(&:first)
          @types = typed.reverse.to_h.transform_values { |answer| TypeFormatter.format_answer(answer) }
        end

        def index(node)
          return unless node.is_a?(::Parser::AST::Node)

          @nodes[key(node)] << node if node.loc&.expression
          node.children.each { |child| index(child) }
        end

        def key(node)
          range = node.loc&.expression or return nil

          [node.type, range.line, range.column, range.last_line, range.last_column]
        end

        # Each `Type#name` or `Type.name`, with the method type written where
        # its location says.
        def written_decls(decls)
          decls&.map do |name, location|
            type_name, separator, method_name = name.match(/\A([^#.]+)([#.])(.+)\z/).captures
            singleton = separator == "."
            defs = method_defs(type_name, singleton, method_name)
            Decl.new(singleton:, class_name: type_name, method_name:,
                     method_type: defs.find { |defn| written_at?(defn.type.location, location) }&.type)
          end
        end

        def method_defs(type_name, singleton, method_name)
          builder = SteepEnvironment.definition_builder or return []
          name = RBS::TypeName.parse(type_name)
          definition = singleton ? builder.build_singleton(name) : builder.build_instance(name)
          definition.methods[method_name.to_sym]&.defs || []
        rescue RBS::BaseError
          []
        end

        def written_at?(at, location)
          buffer, line, column = location
          !at.nil? && at.buffer.name.to_s == buffer && at.start_line == line && at.start_column == column
        end
      end
    end
  end
end
