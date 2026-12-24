# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # What the analyzers that walk a source read off its check: the tree the
      # checker parsed and, per node of it, the type the check gave it and the
      # methods the call there resolved to. `Steep` reads them off a Ruby
      # typing, `Rust` off one `SteepRust::Session` answers.
      module CheckedTree
        Decl = Data.define(:singleton, :class_name, :method_name, :method_type)

        class Steep
          def initialize(typing)
            @typing = typing
          end

          def node = @typing.source.node

          def type_text(node)
            TypeFormatter.format_type(@typing.type_of(node:))
          rescue ::Steep::Typing::UnknownNodeError
            nil
          end

          def intrinsic_type_text(node)
            type = TypeFormatter.intrinsic_type_of(node, @typing)
            TypeFormatter.format_type(type) if type
          end

          # nil where the check recorded no call at `node`.
          def decls(node)
            call = @typing.call_of(node:)
            return [] unless call.respond_to?(:method_decls)

            call.method_decls.map do |decl|
              name = decl.method_name
              Decl.new(singleton: name.is_a?(::Steep::SingletonMethodName), class_name: name.type_name.to_s,
                       method_name: name.method_name.to_s, method_type: decl.method_type)
            end
          rescue ::Steep::Typing::UnknownNodeError
            nil
          end

          # The decls of the `super(...)` a bare `super` was checked as.
          def super_decls(node)
            explicit = @typing.explicit_super_of(node:) or return nil
            decls(explicit)
          end

          def each_typed_node
            @typing.each_typing { |typed, _| yield typed }
          end

          def dead_branches
            DeadBranches.new(@typing.errors.filter_map do |error|
              next unless error.is_a?(::Steep::Diagnostic::Ruby::UnreachableBranch)

              range = error.node&.loc&.expression
              range && [range.begin_pos, range.end_pos]
            end)
          end
        end

        class Rust
          def initialize(session, typing)
            @node = SourceParser.parse(session.code(typing))
            @nodes = Hash.new { |nodes, key| nodes[key] = [] }
            index(@node)
            read_types(session.typed_nodes(typing))
            @calls = session.calls(typing).to_h { |row| [[row[0].to_sym, *row[1, 4]], row[5, 2]] }
            @dead = session.unreachable_branches(typing)
          end

          attr_reader :node

          def type_text(node) = @types[key(node)]

          def intrinsic_type_text(node) = INTRINSIC_TYPES.fetch(node.type.name) { type_text(node) }

          def decls(node) = written_decls(@calls.dig(key(node), 0))

          def super_decls(node) = written_decls(@calls.dig(key(node), 1))

          def each_typed_node(&)
            @typed_keys.each { |key| @nodes.fetch(key, []).each(&) }
          end

          def dead_branches = DeadBranches.new(@dead)

          INTRINSIC_TYPES = {
            "nil" => "nil", "str" => "String", "dstr" => "String", "int" => "Integer", "float" => "Float",
            "sym" => "Symbol", "dsym" => "Symbol", "true" => "true", "false" => "false", "regexp" => "Regexp"
          }.freeze
          private_constant :INTRINSIC_TYPES

          private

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
      end
    end
  end
end
