# frozen_string_literal: true

require "prism"
require_relative "string_eval_sidecar"

module RbsInfer::Project
  # Rewrites a class body's macro calls into the methods they define, from the
  # source the checker folded at each call site.
  #
  #   class Article < ApplicationRecord
  #     has_rich_text :content
  #   end
  #
  # becomes, for a `has_rich_text` that `class_eval`s an interpolated string:
  #
  #   class Article < ApplicationRecord
  #     has_rich_text :content
  #   end
  #
  #   class Article
  #     def content
  #       rich_text_content || build_rich_text_content
  #     end
  #   end
  #
  # APPENDED rather than substituted, unlike `ClassEvalExpander`: the call is
  # not the thing being desugared away. It stays a real call, because it is one
  # — it is evidence about the macro's own parameters, and the RBS the macro
  # gets should keep reading it.
  #
  # Nothing here reads the macro. Which text a call site interpolates, which
  # branch of the macro it takes and what an omitted keyword defaults to are
  # value questions the type machinery already answers — see
  # `StringEvalSidecar` — so this places what it is handed and decides only
  # WHERE, which is the one thing the sidecar cannot say: the class whose body
  # holds the call.
  #
  # Core rather than an extension, and by the litmus in
  # docs/engineering/keep-core-framework-agnostic.md: `class_eval` with an
  # interpolated string is plain Ruby, and nothing here names a gem. `attr_*`
  # written by hand, a `define_*` macro in an app's own concern, and Rails'
  # `has_rich_text` are one shape; the ActionText generator's only job is to put
  # the gem's source where the checker can read it.
  module StringEvalMacroExpander
    module_function

    # The reopens this file's macro calls define, or nil when it has none.
    #
    # `source` is the file AS THE CHECKER READ IT — the source on disk, not an
    # expander's rewrite of it. The sidecar points at a line and a column, and
    # an expansion that ran first may have moved both.
    def reopens(source, path:, sidecar:)
      return nil unless sidecar.any?

      parsed = Prism.parse(source)
      return nil unless parsed.success?

      reopens = []
      walk(parsed.value, [], path, sidecar, reopens)
      return nil if reopens.empty?

      reopens.join("\n")
    end

    # The class/module bodies, with their lexical nesting, so a call written in
    # `class Entry` inside `module Blog` reopens `Blog::Entry` — the class that
    # made the call, rather than a new top-level one.
    def walk(node, namespace, file, sidecar, reopens)
      return unless node.is_a?(Prism::Node)

      unless node.is_a?(Prism::ClassNode) || node.is_a?(Prism::ModuleNode)
        node.compact_child_nodes.each { |child| walk(child, namespace, file, sidecar, reopens) }
        return
      end

      path = RbsInfer::Analyzer.extract_constant_path(node.constant_path)
      # A constant path this cannot name (`class self::Thing`) stops the walk:
      # anything below it would be attributed to the wrong owner.
      return unless path

      # `class ::Article` inside `module Outer` declares the TOP-LEVEL Article
      # and says so; folding it into the lexical namespace would reopen an
      # `Outer::Article` the program does not have.
      absolute = path.start_with?("::")
      name = path.delete_prefix("::")
      qualified = absolute ? name : (namespace + [name]).join("::")

      expansions_for(node, file, sidecar, qualified).each do |(target, kind), all_bodies|
        declared, bodies = all_bodies.partition { |body| declaration(target, body) }
        reopens.concat(declared.map { |body| declaration(target, body) })
        next if bodies.empty?

        # A chunk that names its own class is reopened with the keyword the
        # sidecar gives it: the target is a class the eval named, not the one
        # being walked. Only the lexical case can follow the node, and it does.
        reopens << if target == qualified
                     reopen(qualified, bodies.join("\n"), node)
                   else
                     reopen(target, bodies.join("\n"), nil, kind: kind)
                   end
      end

      walk(node.body, absolute ? [name] : namespace + [name], file, sidecar, reopens)
    end

    # `{ [class name, kind] => [body, …] }` for the macro calls in this body, in
    # the order they are written.
    #
    # A chunk with no target lands on the class whose body holds the call, which
    # is the only answer version 1 of the sidecar could give and the right one
    # for an eval on the caller's own self. A chunk that NAMES its class lands
    # there instead — `Target.class_eval "…"` knows something the lexical rule
    # cannot (felixefelip/steep#175).
    def expansions_for(node, file, sidecar, qualified)
      grouped = {} # : Hash[String, Array[String]]

      (inherited_call(node) + macro_calls(node.body)).each do |call, in_block|
        chunks = sidecar.sources_for(
          path: file,
          line: call.location.start_line,
          column: call.location.start_column
        )
        next unless chunks
        # In a block the lexical rule says nothing — but the checker may have:
        # `included do … end` runs on the includer, and the sidecar names it.
        next if in_block && chunks.any? { |chunk| chunk.target.nil? }

        chunks.each do |chunk|
          target = chunk.target || qualified
          (grouped[[target, target == qualified ? nil : chunk.kind]] ||= []) << dedent(chunk.source)
        end
      end

      grouped
    end

    # `class Comment < Base` calls `Base.inherited(Comment)`, which the checker
    # records at the superclass. Its `self` is the superclass, so only a chunk
    # that names its class is placed, as for a block.
    def inherited_call(node)
      node.is_a?(Prism::ClassNode) && node.superclass ? [[node.superclass, true]] : []
    end

    # Where `self` stops being this class. A `def` body runs later, on whatever
    # `self` is then; a nested class or module has its own body, which the walk
    # reaches under its own name.
    BOUNDARIES = [
      Prism::DefNode, Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
    ].freeze

    # A block runs on whoever calls it, which the lexical rule cannot say. Its
    # calls are still read, and kept only where the CHECKER named the class a
    # chunk lands on: `included do delegate … end` in a concern runs on the
    # host, and the sidecar records which (felixefelip/rbs_infer#355).
    CLOSURES = [Prism::BlockNode, Prism::LambdaNode].freeze

    # The receiverless calls the class body makes, through whatever control flow
    # they are written inside. A macro call under `if Rails.env.production?` runs
    # on the same `self` as one written bare, and the sidecar has already said
    # what it defines there — stopping at the first `if` would drop it silently.
    #
    # Deliberately wider than "a statement": a call in argument position is a
    # call too, and reading one costs nothing, since only a site the sidecar
    # recorded is ever placed.
    # `[call, in_block]` pairs.
    def macro_calls(node, found = [], in_block = false)
      return found unless node.is_a?(Prism::Node)
      return found if BOUNDARIES.any? { |klass| node.is_a?(klass) }

      in_block ||= CLOSURES.any? { |klass| node.is_a?(klass) }
      found << [node, in_block] if node.is_a?(Prism::CallNode) && node.receiver.nil? && node.block.nil?
      node.compact_child_nodes.each { |child| macro_calls(child, found, in_block) }

      found
    end

    # The heredoc a macro is written with carries the gem's own indentation and
    # the reopen supplies its own. Stripped by the SMALLEST indentation any line
    # has, so a body's internal shape — an `if` inside a writer — survives.
    def dedent(source)
      lines = source.lines
      margin = lines.reject { |line| line.strip.empty? }
                    .map { |line| line[/\A */].length }.min || 0

      # A blank line keeps the heredoc's indentation as trailing whitespace,
      # which the margin does not describe — it is emitted bare.
      lines.map { |line| line.strip.empty? ? "\n" : line[margin..] }.join
    end

    # `const_set(:Name, Class.new(Parent))` names a class without running the
    # body of the class it is set on, so the class is written under its full
    # name rather than inside a reopen, which would be a body of its own. A
    # superclass written relative to the target would resolve elsewhere, so
    # only an absolute one is moved.
    def declaration(target, body)
      statements = Prism.parse(body).value.statements.body
      definition = statements.first
      return unless statements.size == 1 && (definition.is_a?(Prism::ClassNode) || definition.is_a?(Prism::ModuleNode))
      return unless definition.constant_path.is_a?(Prism::ConstantReadNode)
      return if definition.is_a?(Prism::ClassNode) && definition.superclass && !absolute?(definition.superclass)

      keyword = definition.is_a?(Prism::ClassNode) ? "class" : "module"
      name = definition.constant_path.name
      "#{body.sub(/\A#{keyword} #{name}\b/, "#{keyword} #{target.delete_prefix("::")}::#{name}")}\n"
    end

    def absolute?(path)
      path = path.parent while path.is_a?(Prism::ConstantPathNode) && path.parent
      path.is_a?(Prism::ConstantPathNode)
    end

    # `class` for a class and `module` for a module, so the reopen matches what
    # it reopens — a mismatch is a TypeError at load in Ruby, and a wrong owner
    # here.
    def reopen(name, body, node, kind: nil)
      keyword = node.is_a?(Prism::ModuleNode) || kind == "module" ? "module" : "class"
      indented = body.rstrip.lines.map { |line| line.strip.empty? ? line : "  #{line}" }.join

      "#{keyword} #{name}\n#{indented}\nend\n"
    end
  end
end
