class RbsInfer::Signatures::SteepBridge
  # What Steep says each method's body evaluates to, keyed by name and by
  # receiver kind.
  #
  # This is ONE source of return type, not the decision: combining it with
  # chain resolution, attr types and previously-generated RBS is the job of
  # `RbsInfer::Inference::ReturnTypeResolver`, which consumes this class.
  class ReturnTypeAnalyzer
    # A body of its own: a `return` inside one leaves THAT method, not this one.
    SCOPES = %i[def defs class module sclass].freeze

    BLOCK_GENERIC_METHODS = %w[map collect].freeze

    UNREACHABLE = [Steep::Diagnostic::Ruby::UnreachableBranch, Steep::Diagnostic::Ruby::UnreachableValueBranch].freeze

    # What Steep gave each method's body, for one receiver kind, keyed by the
    # module that owns the `def` as well as by its name.
    #
    # By name alone, two classes in one file defining `name` wrote one entry,
    # and each read the other's: `Account#name` (`user.name`, `"Ana"`) came
    # out `"Ana"?` from `Order#name` (`_&.name`) written below it, and the
    # wrong type then stood as `Account#name`'s own declaration on the next
    # run.
    class ReturnTable
      def initialize
        @types = {} # : Hash[[String, String], String]
        @owners = Hash.new { |hash, name| hash[name] = [] } # : Hash[String, Array[String]]
      end

      # Every `def` is recorded as defining its name, typed or not: an owner
      # whose body Steep could not type still makes the name ambiguous.
      def define(owner, name, type)
        @owners[name] |= [owner]
        @types[[owner, name]] = type if type
      end

      def empty?
        @types.empty?
      end

      # The type of `owner#name`'s body. Read by name alone only where one
      # owner in the file defines that name, which is every case the name-keyed
      # table read correctly: a `def` this walk attributes to another module
      # than the caller does (one inside a `Struct.new do … end`) is still
      # found, and an ambiguous name is not answered with another owner's
      # type.
      def lookup(owner, name)
        own = @types[[owner, name]]
        return own if own

        owners = @owners.fetch(name, [])
        @types[[owners.first, name]] if owners.size == 1
      end

      def ==(other)
        other.is_a?(ReturnTable) && types == other.types && owners == other.owners
      end

      def inspect = "#<ReturnTable #{@types.inspect}>"

      # `{ name => type }` for the names one owner defines.
      def to_h
        @owners.each_with_object({}) do |(name, owners), hash|
          next unless owners.size == 1

          type = @types[[owners.first, name]]
          hash[name] = type if type
        end
      end

      protected

      attr_reader :types, :owners
    end

    # The tables `method_return_types_by_kind` answers, from the rows
    # `SteepRust::Session#method_returns` gives.
    def self.from_rows(rows)
      tables = { instance: ReturnTable.new, singleton: ReturnTable.new }
      rows.each do |singleton, owner, name, answer, mismatch, block_body|
        table = tables[singleton ? :singleton : :instance]
        next table.define(owner, name, "nil") if answer.nil?

        type_str = TypeFormatter.format_answer(answer)
        mismatch_type = mismatch && TypeFormatter.format_answer(mismatch)
        resolved = block_generic(type_str, mismatch_type) { block_body && TypeFormatter.format_answer(block_body) }
        type_str = resolved if resolved
        table.define(owner, name, type_str == "untyped" ? nil : type_str)
      end
      tables
    end

    # For `.map`/`.collect` the return is always `Array[block body type]`: the
    # actual type of a `BlockBodyTypeMismatch` when there is one, or the type of
    # the block's last expression (yielded) when it is more precise.
    def self.block_generic(type_str, mismatch_type)
      return "Array[#{mismatch_type}]" if usable?(mismatch_type)

      block_body_type = yield
      return nil unless usable?(block_body_type)

      resolved = "Array[#{block_body_type}]"
      resolved unless resolved == type_str
    end

    def self.usable?(type) = type && !%w[untyped bot].include?(type)

    def initialize(steep_bridge:)
      @steep_bridge = steep_bridge
    end

    # Return types split by receiver kind: `{ instance: {name=>type},
    # singleton: {name=>type} }`. `def x` (Prism `:def`) and `def self.x`
    # (`:defs`) used to write the same name-keyed entry, so a homonymous
    # pair leaked one type onto the other (felixefelip/rbs_infer#33).
    #
    # A class method has a THIRD spelling, and the node type does not tell it
    # apart: inside `class << self` it is a plain `:def`. Filed as an instance
    # method it was then unreachable, because the reader asks by the member's
    # kind — which is `:class_method` — and every such method stayed `untyped`
    # while Steep had its type all along (felixefelip/rbs_infer#162).
    def method_return_types_by_kind(source_code, file:) # rubocop:todo Metrics/MethodLength
      typing = @steep_bridge.type_check(source_code, file:)
      return { instance: ReturnTable.new, singleton: ReturnTable.new } unless typing

      # Index BlockBodyTypeMismatch errors by block node identity
      block_mismatches = {}
      typing.errors.each do |err|
        next unless err.is_a?(Steep::Diagnostic::Ruby::BlockBodyTypeMismatch)

        block_mismatches[err.node.__id__] = err
      end

      instance = ReturnTable.new
      singleton = ReturnTable.new
      singleton_class_defs = singleton_class_def_ids(typing.source.node)
      owners = def_owners(typing.source.node)

      unreachable = Set.new.compare_by_identity
      typing.errors.each { |error| unreachable << error.node if UNREACHABLE.include?(error.class) }
      definition_keys = {}.compare_by_identity
      Steep::Specializations::Collector.definitions(typing.source).each { |key, def_node| definition_keys[def_node] ||= key }

      typing.each_typing do |node, _type|
        next unless %i[def defs].include?(node.type)

        plain_def = node.type == :def
        singleton_def = !plain_def || singleton_class_defs.include?(node.__id__)
        method_name = plain_def ? node.children[0].to_s : node.children[1].to_s
        body = plain_def ? node.children[2] : node.children[3]
        table = singleton_def ? singleton : instance
        owner = owners.fetch(node.__id__, "")

        # `def x; end` has no body node to type, and evaluates to nil.
        unless body
          table.define(owner, method_name, "nil")
          next
        end

        answered = (key = definition_keys[node]) && @steep_bridge.declaration_type(key)
        body_type = answered ? typing.type_of(node: body) : returned_type(typing, body, unreachable)
        type_str = TypeFormatter.format_type(body_type)

        # When Steep can't resolve generic type params in block calls,
        # resolve from the block body type or from BlockBodyTypeMismatch errors.
        resolved = resolve_block_generic_type(typing, body, type_str, block_mismatches)
        type_str = resolved if resolved

        table.define(owner, method_name, type_str == "untyped" ? nil : type_str)
      end

      { instance: instance, singleton: singleton }
    end

    private

    # What the method answers, which is the value the body ENDS on together with
    # the value of every `return` written before it.
    #
    # The body node's own type is only the tail. A method reading
    #
    #     return false if published?
    #     true
    #
    # has a body node typed `true`, and taking that for the return type declares
    # something the body contradicts — `steep check` reports `bool` for the same
    # method in the same run. It went unnoticed while every literal a `return`
    # could carry widened anyway: the tail keeps its literal only when a
    # declaration hints it, and the one declaration that hints a boolean is
    # `bool`, whose literals the refinement gate used to refuse.
    #
    # A bare `return` is left out on purpose: `nil` is added once, over the
    # finished signature, by `ReturnTypeResolver#apply_early_return_nilability`.
    # So is one in a branch the checker reports unreachable.
    def returned_type(typing, body, unreachable)
      types = [typing.type_of(node: body)]

      each_return(body, unreachable) do |value|
        types << typing.type_of(node: value) if value && typing.has_type?(value)
      end

      types.size == 1 ? types.first : Steep::AST::Types::Union.build(types: types)
    end

    # Every `return` that leaves THIS method: through a block, which returns
    # from the method around it, but not into a body of its own.
    def each_return(node, unreachable, &block)
      return unless node.is_a?(::Parser::AST::Node)
      return if SCOPES.include?(node.type) || unreachable.include?(node)

      if node.type == :return
        yield node.children[0]
        return
      end

      node.children.each { |child| each_return(child, unreachable, &block) }
    end

    # `{ def node id => owning module path }`, from the `class`/`module` bodies
    # the `def` is written in: `module Blog; class Entry` and
    # `class Blog::Entry` are both `Blog::Entry`, and `class ::Entry` resets to
    # the top level. A `class << self` keeps its class: its `def`s are that
    # class's singleton methods. "" at the top level.
    def def_owners(node, nesting = [], result = {})
      return result unless node.is_a?(Parser::AST::Node)

      case node.type
      when :class, :module
        name = constant_path(node.children[0])
        inner = if name.nil? then nesting
                elsif name.start_with?("::") then [name.delete_prefix("::")]
                else nesting + [name]
                end
        node.children.drop(1).each { |child| def_owners(child, inner, result) }
        return result
      when :def, :defs
        result[node.__id__] = nesting.join("::")
      end

      node.children.each { |child| def_owners(child, nesting, result) }
      result
    end

    def constant_path(node)
      return nil unless node.is_a?(Parser::AST::Node) && node.type == :const

      parent, name = node.children
      return name.to_s if parent.nil?
      return "::#{name}" if parent.type == :cbase

      prefix = constant_path(parent) or return nil
      "#{prefix}::#{name}"
    end

    # Node ids of the `def`s written inside `class << self`.
    #
    # `class << obj` is a different thing and is deliberately excluded: those
    # are singleton methods of THAT object, not of the class. The ivar walker
    # already treats `:sclass` and `:defs` as one scope for the same reason —
    # in both, `self` is the class.
    def singleton_class_def_ids(node, inside: false, result: Set.new)
      return result unless node.is_a?(Parser::AST::Node)

      case node.type
      when :sclass then inside = node.children[0]&.type == :self
      when :class, :module then inside = false
      when :def then result << node.__id__ if inside
      end

      node.children.each { |child| singleton_class_def_ids(child, inside: inside, result: result) }
      result
    end

    # When Steep can't resolve generic type params bottom-up in block calls
    # (e.g., `.map { |x| expr }` → Array[untyped]), extract the block body type
    # that Steep already typed correctly and substitute it.
    # Also corrects cases where bidirectional checking from a wrong RBS declaration
    # produces BlockBodyTypeMismatch — uses the actual block body type.
    def resolve_block_generic_type(typing, body, type_str, block_mismatches)
      last_expr = body
      last_expr = body.children.last if body.type == :begin

      return nil unless last_expr&.type == :block

      send_node = last_expr.children[0]
      return nil unless send_node&.type == :send

      called_method = send_node.children[1].to_s
      return nil unless BLOCK_GENERIC_METHODS.include?(called_method)

      mismatch = block_mismatches[last_expr.__id__]
      mismatch_type = mismatch && TypeFormatter.format_type(mismatch.actual)
      self.class.block_generic(type_str, mismatch_type) do
        block_body = last_expr.children[2]
        block_body = block_body.children.last if block_body&.type == :begin
        block_body && TypeFormatter.format_type(typing.type_of(node: block_body))
      end
    end
  end
end
