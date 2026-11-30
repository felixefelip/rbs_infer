require "rbs"

module RbsInfer::Signatures
  # Utilitário para extrair informações de classes/módulos usando RBS::Parser.
  # Substitui os parsers ad-hoc baseados em regex por parsing oficial da AST RBS.
  module RbsParserUtil
    module_function

    # Remove palavras-chave não suportadas pelo RBS (e.g. `protected`, anotações Steep)
    def sanitize_rbs_content(content)
      content
        .gsub(/^\s*protected\s*$/, "")
        .gsub(/<%.*?%>/, "untyped")
    end

    # Parseia conteúdo RBS e retorna as declarations.
    # Separado de class_info_from_rbs para permitir cache das declarations por arquivo.
    def parse_declarations(content)
      _, _, declarations = RBS::Parser.parse_signature(sanitize_rbs_content(content))
      declarations
    rescue RBS::ParsingError
      []
    end

    # Constrói um índice fqn → declarations a partir de uma lista de declarations.
    # Permite lookup O(1) por nome de classe em vez de busca recursiva O(n).
    #
    # A LIST per name, because one .rbs commonly declares the same class more than
    # once — everything rbs_infer emits does, one block per class plus one per nested
    # class. Keyed `index[fqn] = decl` the last block won, so asking this index about
    # `Example21` got the block that holds `class Registry` and the answer was "that
    # class has no methods" — while `#resolve`, which goes through the RBS
    # environment, answered `Example21::Ticket?` for the very first method in the
    # file. `find_declaration`, the recursive path, has always yielded every match;
    # this is the same union, kept O(1) (felixefelip/rbs_infer#168).
    def build_declaration_index(declarations, current_prefix = "", index = {})
      declarations.each do |decl|
        next unless decl.is_a?(RBS::AST::Declarations::Class) || decl.is_a?(RBS::AST::Declarations::Module)

        decl_name = decl.name.to_s.sub(/\A::/, "")
        fqn = if decl.name.namespace.absolute? || current_prefix.empty?
                decl_name
              else
                "#{current_prefix}::#{decl_name}"
              end

        (index[fqn] ||= []) << decl

        nested = decl.members.select do |m|
          m.is_a?(RBS::AST::Declarations::Class) || m.is_a?(RBS::AST::Declarations::Module)
        end
        build_declaration_index(nested, fqn, index) if nested.any?
      end
      index
    end

    # Extrai RbsClassInfo a partir de um índice fqn → declarations (O(1)),
    # unindo todas as declarações da classe no arquivo — a mesma união que
    # `class_info_from_declarations` faz pelo caminho recursivo.
    def class_info_from_index(index, class_name)
      normalized = class_name.sub(/\A::/, "")
      decls = index[normalized]
      if decls.nil? || decls.empty?
        return RbsClassInfo.new(superclass: nil, types: {}, includes: [],
                                class_method_types: {})
      end

      superclass = nil
      types = {}
      includes = []
      class_method_types = {}
      ivar_types = {}
      decls.each do |decl|
        superclass ||= extract_superclass(decl)
        extract_members(decl.members, types, includes, class_method_types, normalized, ivar_types)
      end

      RbsClassInfo.new(superclass:, types:, includes:, class_method_types:, ivar_types:)
    end

    # Extrai superclass, tipos de método, includes e class methods de declarations já parseadas.
    def class_info_from_declarations(declarations, class_name)
      normalized = class_name.sub(/\A::/, "")

      superclass = nil
      types = {}
      includes = []
      class_method_types = {}
      ivar_types = {}

      find_declaration(declarations, normalized) do |decl|
        superclass = extract_superclass(decl)
        extract_members(decl.members, types, includes, class_method_types, normalized, ivar_types)
      end

      RbsClassInfo.new(superclass:, types:, includes:, class_method_types:, ivar_types:)
    end

    # Extrai superclass, tipos de método, includes e class methods de uma classe/módulo.
    # Equivalente ao antigo parse_rbs_class_block, mas usando RBS::Parser.
    def class_info_from_rbs(content, class_name)
      class_info_from_declarations(parse_declarations(content), class_name)
    end

    # Verifica se um módulo contém sub-módulo ClassMethods (declarado, não incluído).
    def has_class_methods_submodule?(content, module_name)
      declarations = parse_declarations(content)
      normalized = module_name.sub(/\A::/, "")

      found = false
      find_declaration(declarations, normalized) do |decl|
        decl.members.each do |member|
          if member.is_a?(RBS::AST::Declarations::Module) && member.name.to_s == "ClassMethods"
            found = true
            break
          end
        end
      end
      found
    end

    # Encontra uma declaração pelo FQN, navegando recursivamente pela AST.
    # Chama o bloco quando encontra a declaração alvo.
    def find_declaration(declarations, target_fqn, current_prefix = "", &block)
      declarations.each do |decl|
        next unless decl.is_a?(RBS::AST::Declarations::Class) || decl.is_a?(RBS::AST::Declarations::Module)

        decl_name = decl.name.to_s.sub(/\A::/, "")
        fqn = if decl.name.namespace.absolute? || current_prefix.empty?
                decl_name
              else
                "#{current_prefix}::#{decl_name}"
              end

        if fqn == target_fqn
          block.call(decl)
        end

        # Recursar em membros que são declarações aninhadas
        nested = decl.members.select do |m|
          m.is_a?(RBS::AST::Declarations::Class) || m.is_a?(RBS::AST::Declarations::Module)
        end
        find_declaration(nested, target_fqn, fqn, &block) if nested.any?
      end
    end

    def extract_superclass(decl)
      return nil unless decl.is_a?(RBS::AST::Declarations::Class)

      decl.super_class&.name&.to_s&.sub(/\A::/, "")
    end

    # rubocop:todo-next Metrics/MethodLength
    def extract_members(members, types, includes, class_method_types, parent_fqn, ivar_types = {})
      members.each do |member|
        case member
        when RBS::AST::Members::MethodDefinition
          ret = extract_return_type(member)
          next unless ret

          name = member.name.to_s
          if member.kind == :singleton
            class_method_types[name] ||= ret
          else
            types[name] ||= ret
          end
        when RBS::AST::Members::Include
          mod_name = member.name.to_s.sub(/\A::/, "")
          # Qualificar nomes não-qualificados com o namespace pai
          if !mod_name.include?("::") && parent_fqn.include?("::")
            parent_ns = parent_fqn.split("::")[0..-2].join("::")
            mod_name = "#{parent_ns}::#{mod_name}"
          end
          includes << mod_name
        when RBS::AST::Members::AttrReader, RBS::AST::Members::AttrAccessor, RBS::AST::Members::AttrWriter
          type_str = member.type.to_s
          types[member.name.to_s] ||= type_str unless type_str == "untyped"
        when RBS::AST::Members::InstanceVariable
          # `@post: Post`. Keyed WITH the `@`, matching how a Prism
          # InstanceVariableReadNode names it. Class-instance variables
          # (`self.@x`, ClassInstanceVariable) are a different slot and are not
          # collected here.
          type_str = member.type.to_s
          ivar_types[member.name.to_s] ||= type_str unless type_str == "untyped"
        end
      end
    end

    def extract_return_type(method_def)
      overload = method_def.overloads.first
      return nil unless overload

      return_type = overload.method_type.type.return_type
      # Returns referencing type variables (e.g. `(Model & ValidatedModel)?`
      # inside `module Methods[Model, ...]`) are only meaningful after
      # substitution — which this regex-level path can't do. Skip them;
      # the RBS DefinitionBuilder path resolves generics properly, and
      # leaking raw variable names produces invalid RBS that poisons the
      # whole environment (felixefelip/rbs_infer#19).
      return nil if return_type.free_variables.any?

      return_type.to_s
    end

    # In method-type position a bare `|` is an overload separator and a
    # bare `&` confuses the member parser (`-> A & B?` is a syntax
    # error) — `def x: () -> Integer | Float` is invalid RBS. Wraps
    # top-level unions/intersections in parens before they're
    # substituted into signatures.
    def parenthesize_compound(type_str)
      wrap_top_level(type_str, /[|&]/, [RBS::Types::Union, RBS::Types::Intersection])
    end

    # What may not carry a bare `?`. The two above plus the PROC: `?` binds
    # tighter than a proc's `->`, so `^() -> Symbol?` is a proc whose RETURN is
    # optional and the proc itself still mandatory — the opposite of what the
    # caller asked for. It cost a `MethodBodyTypeMismatch` on a method whose
    # inference was right and only whose spelling was wrong
    # (felixefelip/rbs_infer#237).
    #
    # Kept apart from `parenthesize_compound` because the two answer different
    # questions. That one is about what the member parser can READ: a bare `|`
    # in method-type position is an overload separator, so it has to go. This
    # one is about what the `?` BINDS to. A bare proc return type reads fine,
    # so wrapping it there would be noise for no one.
    # The class a literal TYPE belongs to, or nil for anything else. A resolver
    # handed `"abc"` has nothing to look `upcase` up on; the call is a `String`
    # call, and the literal is a `String`.
    LITERAL_TYPE_CLASSES = { String => "String", Symbol => "Symbol", Integer => "Integer" }.freeze
    LITERAL_TYPE_START = /\A(?:"|:|-?\d|true\z|false\z)/

    def widen_literal_type(type_str)
      return nil unless type_str&.match?(LITERAL_TYPE_START)

      parsed = RBS::Parser.parse_type(type_str)
      return nil unless parsed.is_a?(RBS::Types::Literal)

      value = parsed.literal
      return "bool" if [true, false].include?(value)

      LITERAL_TYPE_CLASSES[LITERAL_TYPE_CLASSES.keys.find { |k| value.is_a?(k) }]
    rescue RBS::ParsingError, RBS::BaseError
      nil
    end

    def parenthesize_before_optional(type_str)
      return "(#{type_str})" if bare_symbol_literal?(type_str)

      wrap_top_level(type_str, /[|&^]/, [RBS::Types::Union, RBS::Types::Intersection, RBS::Types::Proc])
    end

    # `?` is a legal character in a symbol, so appending the nilable marker to
    # `:edit` yields `:edit?` — which RBS reads as the symbol `:edit?`, not as
    # `:edit` or nil. Parens keep the two apart. Only the bare symbol is
    # affected: `"edit"?`, `1?`, `true?` and `:edit!?` all parse as intended.
    def bare_symbol_literal?(type_str)
      return false unless type_str&.start_with?(":")

      parsed = RBS::Parser.parse_type(type_str)
      parsed.is_a?(RBS::Types::Literal) && parsed.literal.is_a?(Symbol)
    rescue RBS::ParsingError, RBS::BaseError
      false
    end

    # Wraps `type_str` in parens when it parses to one of `kinds`. `trigger` is
    # the cheap pre-check — no character that could start one of those shapes,
    # no parse.
    def wrap_top_level(type_str, trigger, kinds)
      return type_str unless type_str&.match?(trigger)
      # Already wrapped (parens are transparent to the RBS parser, so the
      # parse below can't distinguish `(A | B)` from `A | B`).
      return type_str if outer_parenthesized?(type_str)

      parsed = RBS::Parser.parse_type(type_str)
      kinds.any? { |kind| parsed.is_a?(kind) } ? "(#{type_str})" : type_str
    rescue RBS::ParsingError, RBS::BaseError
      type_str
    end

    # Backward-compatible alias (pre-intersection name).
    def parenthesize_union(type_str)
      parenthesize_compound(type_str)
    end

    # Emission-boundary guard: given a whole method signature string
    # (`name: (params) -> ret`), parenthesizes the return type when it is a
    # bare top-level union/intersection. A bare `|` in return position is
    # parsed as an overload separator (`def x: () -> A | (Int) -> B`), so
    # `def x: () -> bool | false` is a SYNTAX ERROR — RBS rejects it, Steep
    # can't read the file back, and the stabilization loop never converges
    # because the broken RBS re-derives every pass (felixefelip/rbs_infer#9).
    #
    # Every inference path is supposed to wrap via `parenthesize_compound`
    # already, but this is the single chokepoint where `def`/`def self.`
    # lines become text, so enforcing the invariant here covers any path
    # that forgets (e.g. delegate methods) — current and future.
    #
    # Depth-aware: the return arrow is the LAST top-level `->` (depth 0
    # over `()[]{}`), so proc-typed params (`(^() -> void) -> X`) and block
    # types (`{ () -> void } -> X`) aren't mistaken for it. Type args that
    # merely contain `|` (`Array[A | B]`), already-parenthesized unions, and
    # nilable unions (`(A | B)?`) are left untouched by `parenthesize_compound`.
    def parenthesize_return_type(method_sig)
      arrow = return_arrow_index(method_sig)
      return method_sig unless arrow

      ret = method_sig[(arrow + 2)..].strip
      wrapped = parenthesize_compound(ret)
      return method_sig if wrapped == ret

      "#{method_sig[0...arrow].rstrip} -> #{wrapped}"
    end

    # The method's OWN return type: the text past the first top-level `->`,
    # or nil when the signature has no return arrow.
    #
    # A block clause carries an arrow of its own (`?{ () -> Symbol } -> T`),
    # and a leftmost-matching `/->\s*(.+)$/` reads THAT one — handing back
    # `Symbol } -> T`, a string nothing downstream can compare or substitute.
    # Every guard reading it then fails open, so the passes that correct a
    # declaration contradicting its body silently skipped any method that takes
    # a block: `bazingado`'s return kept a proc type without the `[self:]`
    # binding its body actually returns, and the corrector written for exactly
    # that (felixefelip/rbs_infer#191) never got a parseable type to test
    # (felixefelip/rbs_infer#252).
    def return_type_of(method_sig)
      arrow = return_arrow_index(method_sig)
      return nil unless arrow

      method_sig[(arrow + 2)..]&.strip
    end

    # The signature with its own return type, the one `return_type_of` reads,
    # replaced by `type`.
    def with_return_type(method_sig, type)
      arrow = return_arrow_index(method_sig)
      return method_sig unless arrow

      "#{method_sig[0...arrow].rstrip} -> #{type}"
    end

    # Index of the method's return arrow: the first `->` at bracket depth 0, or
    # nil. The parameters and the block clause are bracketed, and every arrow
    # past it belongs to the return type (`-> ^(*untyped) -> :age`).
    def return_arrow_index(str)
      return nil unless str

      openers = { "(" => ")", "[" => "]", "{" => "}" }
      closers = openers.values.to_set
      depth = 0
      str.each_char.with_index do |char, i|
        if openers.key?(char)
          depth += 1
        elsif closers.include?(char)
          depth -= 1 if depth > 0
        elsif depth.zero? && char == "-" && str[i + 1] == ">"
          return i
        end
      end
      nil
    end

    # Fills in a block's parameter types on a whole method signature
    # (`name: (params) { (untyped, untyped) -> untyped } -> ret`), which is how
    # the collector emits them: the arity comes from the body's use sites, the
    # types from the checker, and only the Analyzer has the checker (#148).
    #
    # Deliberately narrow. It only rewrites a list that is still entirely
    # `untyped` and whose length matches — anything else (an `*untyped` block of
    # unknown arity, a signature already refined, a hand-written `#:`
    # annotation) is left exactly as it is rather than guessed at.
    BLOCK_PARAM_LIST = /(?<open>\??\{ \()(?<params>untyped(?:, untyped)*)(?<close>\) -> )/

    def replace_block_param_types(method_sig, types)
      return method_sig if method_sig.nil? || types.nil? || types.none? { |type| usable_type?(type) }

      method_sig.sub(BLOCK_PARAM_LIST) do
        match = Regexp.last_match
        next match[0] unless match[:params].split(", ").size == types.size

        # A block's parameter list is unambiguous — `(String | Integer, Integer)`
        # is two parameters, not one — so a union needs none of the wrapping a
        # RETURN type does (there a bare `|` is an overload separator). Types
        # arrive pre-wrapped from `TypeUnion.of`, and keeping that
        # would emit `((String | Integer))`.
        filled = types.map { |type| usable_type?(type) ? unparenthesized(type) : "untyped" }
        "#{match[:open]}#{filled.join(", ")}#{match[:close]}"
      end
    end

    def usable_type?(type)
      !type.nil? && type != "untyped"
    end

    # Fills in what the block RETURNS, which is the one part of a block type
    # that the method's own body cannot answer: it is what the method receives
    # FROM the block, not what it hands to it. The evidence is the blocks the
    # call sites actually pass (felixefelip/rbs_infer#155).
    #
    # Only an `untyped` return is rewritten — a block type refined by anything
    # else was settled by better evidence, and an explicit annotation must not
    # be overridden.
    #
    # A union is PARENTHESIZED here, unlike in the parameter list: `{ () -> A | B }`
    # is a syntax error, while `{ (A | B) -> untyped }` is fine. Measured, not
    # assumed — the two positions really do differ.
    #
    # The `[self: T]` is optional because `bind_block_self` runs FIRST and puts it
    # exactly here, between the parameter list and the arrow. Requiring the arrow
    # to follow the list directly made this a silent no-op for every block that
    # got a binding — and since the binding itself only lands on the passes where
    # the checker can resolve the replay, the two answers alternated instead of
    # accumulating: a stored block never reached a fixed point at all
    # (felixefelip/rbs_infer#209).
    BLOCK_PARAMS = /(?<params>\((?:[^()]|\g<params>)*\))/.source
    BLOCK_RETURN = /(?<open>\??\{ #{BLOCK_PARAMS} (?:\[self: .+?\] )?-> )untyped(?<close> \})/

    def replace_block_return_type(method_sig, type)
      return method_sig unless method_sig && usable_type?(type)

      method_sig.sub(BLOCK_RETURN) do
        "#{Regexp.last_match[:open]}#{parenthesize_compound(type)}#{Regexp.last_match[:close]}"
      end
    end

    # Binds `self` inside a method's block clause: `?{ (*untyped) -> untyped }`
    # becomes `?{ (*untyped) [self: Module] -> untyped }`.
    #
    # Only the binding is added — not the `?`, and not the parameter list. A
    # block the method merely STORED is one it may never call, so nothing here
    # can make it required, and its arity stays whatever the body said
    # (felixefelip/rbs_infer#208).
    #
    # A clause that already binds `self` is left alone: that binding came from a
    # hand-written annotation, and an annotation is the authority. Scoped to the
    # BLOCK clause, because a method that stores its block also tends to RETURN
    # it, and a returned proc carries the very binding this asks about
    # (`-> (^(*untyped) [self: singleton(Bar)] -> Symbol)?`). Read off the whole
    # signature, that return made the guard trip on a block clause that had no
    # binding at all — and since the return only carries one on the passes where
    # the ivar holding the proc had already picked it up, the binding appeared
    # and vanished on alternating passes, which is a file that never converges
    # (felixefelip/rbs_infer#209).
    BLOCK_SELF_BINDING = /(?<open>\??\{ #{BLOCK_PARAMS} )(?=->)/
    BOUND_BLOCK = /\??\{ #{BLOCK_PARAMS} \[self: /

    def bind_block_self(method_sig, self_type)
      return method_sig unless method_sig && usable_type?(self_type)
      return method_sig if method_sig.match?(BOUND_BLOCK)

      method_sig.sub(BLOCK_SELF_BINDING) { "#{Regexp.last_match[:open]}[self: #{self_type}] " }
    end

    # Turns the "I only forward it" block into the callee's own — required, and
    # shaped like whatever the callee declares (#149).
    #
    # `?{ (*untyped) -> untyped }` is exactly what the collector emits when the
    # body forwards a block and says nothing else about it, which is why that
    # shape alone is rewritten: any other spelling was settled by better
    # evidence (the body itself, or a hand-written annotation).
    OPEN_FORWARD_BLOCK = "?{ (*untyped) -> untyped }"

    def require_block(method_sig, params)
      return method_sig unless method_sig&.include?(OPEN_FORWARD_BLOCK)

      method_sig.sub(OPEN_FORWARD_BLOCK, "{ (#{params&.join(", ") || "*untyped"}) -> untyped }")
    end

    # The open block's parameters, from the method it is handed to; whether it
    # is required stays as the body said.
    def shape_open_block(method_sig, params)
      method_sig&.sub("{ (*untyped) -> untyped }", "{ (#{params.join(", ")}) -> untyped }")
    end

    def drop_open_block(method_sig)
      method_sig&.sub(" #{OPEN_FORWARD_BLOCK}", "")
    end

    # What the collector writes for a parameter list that is `...` alone.
    FORWARDED_PARAMETERS = "(*untyped, **untyped) ?{ (*untyped) -> untyped }"

    # `name: (*untyped, **untyped) ?{ … } -> ret` with the forwarded method's
    # parameter lists in place of the placeholder, one overload each, the
    # return kept. Only that exact spelling is rewritten: anything else was
    # settled by better evidence.
    def forward_parameters(method_sig, lists)
      return method_sig if method_sig.nil? || lists.empty?

      name, rest = method_sig.split(": ", 2)
      return method_sig unless rest&.start_with?(FORWARDED_PARAMETERS)

      returned = return_type_of(method_sig) or return method_sig
      "#{name}: #{lists.map { |list| "#{list} -> #{returned}" }.join(" | ")}"
    end

    # Drops one redundant outer pair. `(A & B)?` and `Array[A | B]` are not
    # outer-parenthesized, so they pass through untouched.
    def unparenthesized(type)
      outer_parenthesized?(type) ? type[1..-2] : type
    end

    # Appends `?` to a type, parenthesizing first whatever the `?` would
    # otherwise bind to a part of — a bare `A & B?` makes only the LAST
    # component optional (and is a syntax error in return position), and a bare
    # `^() -> T?` makes the proc's RETURN optional instead of the proc. No-op
    # when the type is already optional.
    def nilablize(type_str)
      return type_str if type_str.nil? || type_str.end_with?("?")

      "#{parenthesize_before_optional(type_str)}?"
    end

    # Whether `filled` is `holed` with some of its `untyped` replaced: the same
    # shape everywhere else.
    def fills_untyped_holes?(holed, filled)
      untyped_holes_filled?(RBS::Parser.parse_type(holed), RBS::Parser.parse_type(filled))
    rescue RBS::ParsingError
      false
    end

    def untyped_holes_filled?(holed, filled)
      return true if holed.is_a?(RBS::Types::Bases::Any)
      return record_holes_filled?(holed, filled) if holed.is_a?(RBS::Types::Record)
      return untyped_hash?(holed) if filled.is_a?(RBS::Types::Record)
      return untyped_array?(holed) if filled.is_a?(RBS::Types::Tuple)
      return holed == filled unless holed.respond_to?(:map_type) && filled.respond_to?(:map_type)
      return false unless untyped_shape(holed) == untyped_shape(filled)

      holed.each_type.zip(filled.each_type).all? { |hole, value| untyped_holes_filled?(hole, value) }
    end

    def record_holes_filled?(holed, filled)
      return false unless filled.is_a?(RBS::Types::Record)

      %i[fields optional_fields].all? do |kind|
        holes = holed.public_send(kind)
        values = filled.public_send(kind)
        holes.keys.sort == values.keys.sort && holes.all? { |key, hole| untyped_holes_filled?(hole, values[key]) }
      end
    end

    # `Hash[Symbol, untyped]` is the record with its keys and values unknown.
    def untyped_hash?(holed)
      return false unless holed.is_a?(RBS::Types::ClassInstance) && holed.name.name == :Hash && holed.args.size == 2

      key, value = holed.args
      symbol_key = key.is_a?(RBS::Types::Bases::Any) || key.to_s.delete_prefix("::") == "Symbol"
      symbol_key && value.is_a?(RBS::Types::Bases::Any)
    end

    # `Array[untyped]` is the tuple with its elements unknown.
    def untyped_array?(type) = type.is_a?(RBS::Types::ClassInstance) && type.to_s.sub(/\A::/, "") == "Array[untyped]"

    def untyped_shape(type)
      type.map_type { RBS::Types::Bases::Any.new(location: nil) }.to_s
    end

    # True when the first `(` closes only at the last character —
    # i.e. the whole string is wrapped by one outer pair. `(A) | (B)`
    # is NOT outer-parenthesized.
    def outer_parenthesized?(str)
      return false unless str.start_with?("(") && str.end_with?(")")

      depth = 0
      str.each_char.with_index do |char, i|
        depth += 1 if char == "("
        depth -= 1 if char == ")"
        return i == str.length - 1 if depth.zero?
      end
      false
    end
  end
end
