require "forwardable"
require "steep"
require_relative "../inference/ivar_type_set"
require_relative "../project/base_dir"
require_relative "steep_bridge/type_relations"
require_relative "steep_bridge/checked_path"
require_relative "steep_bridge/rust_checker"
require_relative "steep_bridge/rust_typing"
require_relative "steep_bridge/expression_types"
require_relative "steep_bridge/sidecar_stores"
require_relative "steep_bridge/typed_nodes"
require_relative "steep_bridge/sidecar_reads"

module RbsInfer::Signatures
  # Bridge to Steep's TypeConstruction for resolving expression types.
  #
  # Steep is a full Ruby type checker. We use it as an oracle to resolve
  # expression types (local variables, return types, method chains, ternaries,
  # conditionals, etc.) that would otherwise require manual implementation
  # for each Ruby expression pattern.
  #
  # The rbs_infer pipeline continues to handle:
  # - Caller-side parameter type inference
  # - Cross-file call analysis
  # - Attr inference via initialize
  # - RBS generation
  class SteepBridge
    include TypeRelations
    include RustTyping
    include ExpressionTypes
    include SidecarStores
    include TypedNodes
    include SidecarReads
    extend Forwardable

    def_delegators :@ivar_write_analyzer, :ivar_write_types, :ivar_write_types_per_method, :with_stored_keys

    def initialize(literal_method_registry:, constructor_bindings:, source_files:)
      # The corpus registry is a project-wide snapshot. Each bridge augments it
      # with its expanded in-memory source, so it needs a private copy: a parse
      # failure or generated reopen in one target must not taint every target
      # analysed after it.
      @literal_method_registry = literal_method_registry.dup
      @constructor_bindings = constructor_bindings
      @source_files = source_files
      @ivar_write_analyzer = IvarWriteAnalyzer.new(steep_bridge: self, constructor_bindings: constructor_bindings,
                                                   literal_methods: @literal_method_registry)
    end

    def forwarded_block_requirements(source_code, file:, open_signatures:)
      block_analyzer.forwarded_block_requirements(source_code, file:, open_signatures:)
    end

    def forwarded_call_targets(source_code, file:)
      ForwardingAnalyzer.new(steep_bridge: self).forwarded_call_targets(source_code, file:)
    end

    def handed_block_params(source_code, file:) = block_analyzer.handed_block_params(source_code, file:)

    def stored_block_self_types(source_code, file:) = block_analyzer.stored_block_self_types(source_code, file:)

    def block_analyzer = BlockAnalyzer.new(steep_bridge: self)

    def method_return_types(source_code, file:) = method_return_types_by_kind(source_code, file:)[:instance].to_h

    def method_return_types_by_kind(source_code, file:)
      answered(:method_return_types_by_kind, file, source_code, file:)
    end

    # Cross-file complement to `constant_types`: resolves a constant reference
    # against the loaded environment (stdlib, gems, generated `sig/`). Class
    # references are absent (a class is a class_decl, not a `Foo = ...` casgn),
    # so they return nil. Type string is `::`-stripped to match `constant_types`.
    def constant_type_from_env(name, namespace:)
      builder = SteepEnvironment.definition_builder
      return nil unless builder && name

      env = builder.env
      constant_name_candidates(name, namespace).each do |fqn|
        type_name = parse_type_name(fqn) or next
        entry = env.constant_decls[type_name]
        next unless entry

        return entry.decl.type.to_s.gsub(/(^|[\[(, |])::/) { ::Regexp.last_match(1) }
      end
      nil
    end

    # True when `name` (resolved from `namespace`) is a class or module in the
    # env — i.e. its bare name is a valid type (`foo(User) -> User`).
    def class_or_module?(name, namespace:) = !class_or_module_name(name, namespace: namespace).nil?

    # The same question, answering WHICH class/module — fully qualified, as the env
    # holds it. The caller emits a type from this, and a type has to survive being
    # written somewhere else: `include Slots` inside `class IncludedHook` resolves to
    # `::IncludedHook::Slots`, and emitting the written `Slots` produces a signature
    # that means `::Slots` — a name that need not exist — wherever it lands.
    def class_or_module_name(name, namespace:)
      builder = SteepEnvironment.definition_builder
      return nil unless builder && name

      env = builder.env
      constant_name_candidates(name, namespace).find do |fqn|
        type_name = parse_type_name(fqn)
        type_name && env.class_decls.key?(type_name)
      end
    end

    # True when the ancestor graph puts `name` behind EVERY object, so a
    # receiverless call to one of its instance methods can appear in any file:
    # `include Foo` in a class body is `Module#include` on the class object, and
    # `puts x` in any method body is `Kernel#puts` on self.
    #
    # Asked of the graph rather than answered with a list of names, because the
    # graph is what decides it — and it names the same five either way
    # (`Class`, `Module`, `Object`, `Kernel`, `BasicObject`), with no constant here
    # to drift from RBS.
    #
    # Only the INSTANCE ancestors count. A reopen of `class Module` declares
    # instance methods of `Module`, which is what a class body's `self` reaches;
    # `singleton(::Object)` appearing in that list means `Object.foo`, which is
    # one receiver, not every file.
    def universal_ancestor?(name)
      builder = SteepEnvironment.definition_builder
      return false unless builder && name

      universal_ancestor_names(builder).include?(name.to_s.sub(/\A::/, ""))
    end

    def universal_ancestor_names(builder)
      object = parse_type_name("::Object") or return Set.new
      ancestors = builder.ancestor_builder

      (ancestors.singleton_ancestors(object).ancestors + ancestors.instance_ancestors(object).ancestors)
        .grep(RBS::Definition::Ancestor::Instance)
        .filter_map { |ancestor| ancestor.name&.to_s&.delete_prefix("::") }
        .to_set
    end

    # The one thing in those two lookups that can raise on the input they are
    # given: `RBS::TypeName.parse` answers a bare `RuntimeError` — not even an
    # `RBS::BaseError` — for a string that is no constant path at all (`""`,
    # `"::"`), which `extract_constant_path` can hand over. Such a candidate is
    # skipped; that is the entire handling either lookup needs.
    #
    # Both used to wrap their whole body in `rescue RBS::BaseError, StandardError`
    # instead, which is how a `NoMethodError` from a moved class method read as
    # "the environment has no answer" and typed every constant in value position
    # `untyped`. A bug in here has to reach the surface, so nothing broader is
    # caught (felixefelip/rbs_infer#46 wrote the rescue defensively; no failure
    # ever justified its width).
    def parse_type_name(fqn)
      RBS::TypeName.parse(fqn)
    rescue RuntimeError, RBS::BaseError
      nil
    end

    # Fully-qualified candidates for a constant reference, walking the
    # enclosing namespace outward (Ruby's lexical constant lookup), then
    # top-level. An already-absolute `::X` reference only tries `::X`.
    def constant_name_candidates(name, namespace)
      bare = name.sub(/\A::/, "")
      candidates = []
      if namespace && !name.start_with?("::")
        parts = namespace.sub(/\A::/, "").split("::")
        until parts.empty?
          candidates << "::#{parts.join("::")}::#{bare}"
          parts.pop
        end
      end
      candidates << "::#{bare}"
      candidates.uniq
    end

    # Runs Steep's `Postconditions::Inferrer` against the source and
    # returns the resulting `InferredEntry` array. These describe what
    # ivars each method narrows (unconditional for setters, when_true
    # for predicates) and which marker class names the inferrer would
    # reference in the sidecar — exactly the info rbs_infer needs to
    # generate the matching marker class declarations in RBS.
    #
    # Using Steep's inferrer (instead of re-implementing detection on
    # the rbs_infer side) keeps the two emitters semantically aligned
    # for free: whenever Steep learns a new predicate shape, rbs_infer
    # picks it up without code change.
    def postcondition_inferred_entries(source_code, file:)
      typing = type_check(source_code, file:)
      return [] unless typing

      subtyping = steep_subtyping
      return [] unless subtyping

      Steep::Postconditions::Inferrer.infer(typing.source, typing, subtyping)
    rescue StandardError => e
      Steep.logger.warn { "[rbs_infer] postcondition inferrer failed: #{e.message}" } if defined?(Steep.logger)
      []
    end

    # The key an expression is filed under in `all_expression_types`: its full
    # RANGE, both ends.
    #
    # A position was not enough, because a position does not name an expression.
    # A receiver starts exactly where its call does, so in
    #
    #     Registry.holder = ticket.holder
    #
    # `ticket` and `ticket.holder` began at the same column and shared one key.
    # It stayed hidden while the call had a type of its own — either answer was
    # at least ABOUT the right expression — and surfaced when the call was
    # `untyped`: dropped from the map, the receiver was left answering for the
    # whole expression, and `holder=` took a `Ticket?` (the object that HAS a
    # holder) instead of a `Holder` (felixefelip/rbs_infer#168).
    #
    # Preferring the widest or the narrowest expression at a position does not
    # decide it either: `Current.with` wants the inner answer and this wants the
    # outer one. Only the range tells the two apart — so both sides of the map
    # build their key through here, or they drift apart in silence.
    def self.expression_key(first_line, first_column, last_line, last_column)
      "#{first_line}:#{first_column}-#{last_line}:#{last_column}"
    end

    # The same key for a Prism node — the LOOKUP side of the map. Character
    # columns, because Parser counts characters where Prism also offers bytes,
    # and a source with multibyte text has to line up (felixefelip/rbs_infer#142).
    def self.prism_expression_key(location)
      expression_key(location.start_line, location.start_character_column,
                     location.end_line, location.end_character_column)
    end

    # Type-checks a source string and returns Steep's `typing` (or nil). This
    # is the single most expensive operation in the pipeline (a full Steep
    # synthesize), and the ~7 oracle methods above each call it — so one
    # analysis type-checks the same target source ~5x and each caller source
    # ~2x.
    #
    # The result depends on (source, env, sidecar stores). None of those is the
    # target class, so the cache has no business being per-analysis: a caller
    # file is type-checked once per target that sees it as a caller, and on
    # Fizzy `Card`/`User`/`Account` are referenced by 63/54/53 files each. It
    # was per-instance because the bridge is (felixefelip/rbs_infer#47); the
    # answer is to key on what it actually depends on instead.
    #
    # `SteepEnvironment.steep_context` is that key, and it needs no new
    # invalidation hook: the context is itself keyed by `definition_builder`
    # identity, so `SteepEnvironment.reset!` — which the CLI already calls
    # between dependency levels and stabilization passes — makes the next
    # `steep_context` a different object, and everything hung off the old one
    # is dropped with it. The returned `typing` is only ever read by callers,
    # never mutated.
    def type_check(source_code, file:)
      context = SteepEnvironment.steep_context or return nil

      # Standalone bridge users may not have supplied a project corpus. Scan
      # the current source as a safe minimum; Analyzer supplies the complete
      # corpus registry, which catches overrides living in another file too.
      @literal_method_registry.ingest_source(source_code, path_name: CheckedPath::UNFILED.to_s)
      rust_ingest(context, source_code)
      registry_key = @literal_method_registry.to_set.freeze

      path = CheckedPath.of(source_code, file)
      cache = self.class.shared(context)[:type_checks]
      key = [source_code, path, registry_key]
      cache.fetch(key) { cache[key] = type_check_uncached(source_code, path) }
    end

    class << self
      # Everything shared across bridges, hung off one Steep context: the
      # type-check results and the read-only sidecar stores. One bucket, one
      # key, so a single `SteepEnvironment.reset!` invalidates all of it — no
      # second `reset!` to define here and none to wire into the CLI.
      def shared(context)
        unless @shared_context.equal?(context)
          @shared_context = context
          @shared = { type_checks: {}, sidecars: {} }
        end
        @shared
      end
    end

    # What every call of `method_key` returned together, which the checker
    # answers that method's whole body with (`CallSiteUnions.body_answer`).
    def declaration_type(key) = specializations_store.declaration_type(key, factory: steep_subtyping.factory)

    private

    # Steep's subtyping/constant-resolver context, shared at the class level so
    # the interface builder's per-type shape cache is reused across instances
    # (felixefelip/rbs_infer#47). nil when the env couldn't be built.
    def steep_subtyping
      SteepEnvironment.steep_context&.fetch(:subtyping)
    end

    def steep_constant_resolver
      SteepEnvironment.steep_context&.fetch(:constant_resolver)
    end

    # A character offset into `source` as a byte offset. Identical for an
    # ASCII-only file, which is the common case and worth not scanning for.
    def byte_offset(source, char_offset)
      return char_offset if source.ascii_only?

      source[0, char_offset].to_s.bytesize
    end

    def ruby_method_return_types_by_kind(source_code, file:)
      return_type_analyzer.method_return_types_by_kind(source_code, file:)
    end

    def rust_method_return_types_by_kind(source_code, file:)
      session, typing = rust_checked(source_code, file)
      return ReturnTypeAnalyzer.from_rows([]) unless typing

      ReturnTypeAnalyzer.from_rows(session.method_returns(typing))
    end

    def return_type_analyzer
      @return_type_analyzer ||= ReturnTypeAnalyzer.new(steep_bridge: self)
    end

    def type_check_uncached(source_code, path)
      subtyping = steep_subtyping or return nil
      rust_shadow_check(source_code, path)

      source = Steep::Source.parse(source_code, path: path, factory: subtyping.factory)
      Steep::Services::TypeCheckService.type_check(
        source: source,
        subtyping: subtyping,
        constant_resolver: steep_constant_resolver,
        cursor: nil,
        contracts: contracts_store,
        postconditions: postconditions_store,
        callbacks: callbacks_store,
        specializations: specializations_store,
        literal_method_registry: @literal_method_registry,
        delegation_registry: delegation_registry_store,
        constructor_bindings: @constructor_bindings,
        return_forwarding: return_forwarding_store,
        return_alias: return_alias_store
      )
    rescue Parser::SyntaxError, Steep::AnnotationParser::SyntaxError
      nil
    end

    # rbs_infer runs Steep's inferrers in isolation per-source, with
    # no surrounding project context — there's no delegation graph
    # to feed in. An empty registry satisfies the required kwarg
    # (felixefelip/steep#38) without enabling chain inlining that
    # we wouldn't be able to populate here anyway.
    def delegation_registry_store
      @delegation_registry_store ||= Steep::Project::DelegationRegistry.new
    end

    def return_forwarding_store
      @return_forwarding_store ||= Steep::Project::ReturnForwardingRegistry.new
    end

    def return_alias_store
      @return_alias_store ||= Steep::Project::ReturnAliasRegistry.new
    end

    def contracts_base_dir
      RbsInfer::Project::BaseDir.current
    end
  end
end
