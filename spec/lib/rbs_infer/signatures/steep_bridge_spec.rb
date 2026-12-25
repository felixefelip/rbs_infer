require "spec_helper"
require "rbs_infer"

RSpec.describe RbsInfer::Signatures::SteepBridge, :dummy_app do
  subject(:bridge) { new_bridge }

  def new_bridge(literal_method_registry = Steep::Project::LiteralMethodRegistry.new)
    described_class.new(literal_method_registry: literal_method_registry,
                        constructor_bindings: Steep::Project::ConstructorBindingRegistry.new, source_files: [])
  end

  describe "#initialize" do
    it "does not taint a supplied project registry with another bridge's source" do
      registry = Steep::Project::LiteralMethodRegistry.new
      isolated_bridge = new_bridge(registry)

      isolated_bridge.method_return_types("class Broken\n  def", file: nil)

      expect(registry).to be_empty
    end
  end

  describe "#local_var_read_types" do
    # felixefelip/rbs_infer#142. The per-method map holds one type per variable
    # and so cannot express narrowing; the per-read map is where Steep's
    # narrowing actually lives.
    it "gives the narrowed type at a read the per-method map reports as nilable" do
      code = <<~RUBY
        class Foo
          def bar
            if user = User.where(active: true).first
              puts user
            end
          end
        end
      RUBY

      expect(bridge.local_var_types_per_method(code, file: nil)["bar"]["user"])
        .to eq("(User & User::Validated)?")

      reads = bridge.local_var_read_types(code, file: nil)
      expect(reads.values).to include("(User & User::Validated)")
      expect(reads.values).not_to include("(User & User::Validated)?")
    end

    it "keys by line and character column" do
      code = <<~RUBY
        class Foo
          def bar
            user = User.where(active: true).first
            puts user
          end
        end
      RUBY

      reads = bridge.local_var_read_types(code, file: nil)
      # `puts user` on line 4, `user` starting at column 9 (0-based).
      expect(reads[[4, 9]]).to eq("(User & User::Validated)?")
    end
  end

  describe "#local_var_types_per_method" do
    it "resolves constant receiver method calls" do
      code = <<~RUBY
        class Foo
          def bar
            comment = Comment.find(1)
          end
        end
      RUBY

      result = bridge.local_var_types_per_method(code, file: nil)
      expect(result["bar"]["comment"]).to eq("(Comment & Comment::Validated)")
    end

    it "resolves chained method calls" do
      code = <<~RUBY
        class Foo
          def bar
            user = User.where(active: true).first
          end
        end
      RUBY

      result = bridge.local_var_types_per_method(code, file: nil)
      expect(result["bar"]["user"]).to eq("(User & User::Validated)?")
    end

    it "resolves comparison operators to bool" do
      code = <<~RUBY
        class Foo
          def bar
            result = Comment.count > 10
          end
        end
      RUBY

      result = bridge.local_var_types_per_method(code, file: nil)
      expect(result["bar"]["result"]).to eq("bool")
    end

    it "separates variables by method" do
      code = <<~RUBY
        class Foo
          def bar
            x = Comment.find(1)
          end

          def baz
            y = 42
          end
        end
      RUBY

      result = bridge.local_var_types_per_method(code, file: nil)
      expect(result["bar"]["x"]).to eq("(Comment & Comment::Validated)")
      expect(result["baz"]["y"]).to eq("Integer")
      expect(result["bar"]).not_to have_key("y")
    end

    it "skips untyped and nil assignments" do
      code = <<~RUBY
        class Foo
          def bar
            x = nil
          end
        end
      RUBY

      result = bridge.local_var_types_per_method(code, file: nil)
      expect(result["bar"]).not_to have_key("x")
    end

    it "returns empty hash for unparseable code" do
      result = bridge.local_var_types_per_method("!!!invalid ruby", file: nil)
      expect(result).to eq({})
    end

    it "captures single block parameter (procarg0)" do
      code = <<~RUBY
        class Foo
          def bar
            [1, 2, 3].map do |num|
              num
            end
          end
        end
      RUBY

      result = bridge.local_var_types_per_method(code, file: nil)
      expect(result["bar"]["num"]).to eq("Integer")
    end

    it "captures multiple block parameters (arg)" do
      code = <<~RUBY
        class Foo
          def bar
            [1, 2, 3].each_with_index do |num, idx|
              num + idx
            end
          end
        end
      RUBY

      result = bridge.local_var_types_per_method(code, file: nil)
      expect(result["bar"]["num"]).to eq("Integer")
      expect(result["bar"]["idx"]).to eq("Integer")
    end

    it "names the variables of a destructured block parameter, not the parameter" do
      code = <<~RUBY
        class Foo
          def bar
            [[1, "a"]].each do |(num, str)|
              num
            end
          end
        end
      RUBY

      result = bridge.local_var_types_per_method(code, file: nil)
      expect(result["bar"].keys).to contain_exactly("num", "str")
    end

    it "captures hash each block parameters" do
      code = <<~RUBY
        class Foo
          def bar
            { a: 1, b: 2 }.each do |key, val|
              puts key
            end
          end
        end
      RUBY

      result = bridge.local_var_types_per_method(code, file: nil)
      expect(result["bar"]["key"]).to eq("Symbol")
      expect(result["bar"]["val"]).to eq("Integer")
    end

    it "does not capture def params as typed (they are untyped without RBS)" do
      code = <<~RUBY
        class Foo
          def bar(x, y)
            z = 42
          end
        end
      RUBY

      result = bridge.local_var_types_per_method(code, file: nil)
      expect(result["bar"]).not_to have_key("x")
      expect(result["bar"]).not_to have_key("y")
      expect(result["bar"]["z"]).to eq("Integer")
    end

    it "captures block params alongside local var assignments" do
      code = <<~RUBY
        class Foo
          def bar
            total = 0
            [1, 2, 3].each do |num|
              total += num
            end
            total
          end
        end
      RUBY

      result = bridge.local_var_types_per_method(code, file: nil)
      expect(result["bar"]["num"]).to eq("Integer")
      expect(result["bar"]["total"]).to eq("Integer")
    end
  end

  describe "#method_return_types" do
    # The body node's type is only the TAIL. A method that leaves early answers
    # both, and reading the tail alone declares something the same `steep check`
    # run contradicts.
    it "unions what an early return answers with the value the body ends on" do
      code = <<~RUBY
        class EarlyExit
          def flagged(flag)
            return 1 if flag
            "late"
          end

          def only_a_tail
            "late"
          end

          def from_inside_a_block(items)
            items.each { return 1 }
            "late"
          end

          def from_another_body(flag)
            Class.new do
              def self.call
                return 1
              end
            end
            "late"
          end
        end
      RUBY

      types = bridge.method_return_types(code, file: nil)

      expect(types["flagged"]).to eq("(String | Integer)")
      expect(types["only_a_tail"]).to eq("String")
      # A `return` inside a block leaves the method around it.
      expect(types["from_inside_a_block"]).to eq("(String | Integer)")
      # One inside a body of its own does not.
      expect(types["from_another_body"]).to eq("String")
    end

    it "answers nil for a def with no body" do
      code = <<~RUBY
        class Hollow
          def empty; end

          def self.empty_singleton
          end
        end
      RUBY

      types = bridge.method_return_types_by_kind(code, file: nil)

      expect(types[:instance].to_h["empty"]).to eq("nil")
      expect(types[:singleton].to_h["empty_singleton"]).to eq("nil")
    end
  end

  describe "#contracts_store" do
    # Regression: the bridge used to call Steep with `Steep::Contracts::Store.empty`,
    # so `Steep::TypeConstruction#contract_narrowed_type` never fired even when
    # the project had a `sig/generated/.steep_contracts.yml` describing
    # preconditions for the methods being analyzed. The bridge now loads the
    # sidecar on first access; `method_return_types` consumes it transparently.
    context "with the dummy app's sidecar present" do
      it "loads precondition contracts from sig/generated/.steep_contracts.yml" do
        store = bridge.send(:contracts_store)

        expect(store).to be_a(Steep::Contracts::Store)
        expect(store.empty?).to be false
      end

      it "exposes individual entries via lookup_instance" do
        store = bridge.send(:contracts_store)
        contract = store.lookup_instance("Comment", :author_name)

        expect(contract).not_to be_nil
        expect(contract.requires).not_to be_empty
      end

      it "memoizes the loaded store across calls" do
        first = bridge.send(:contracts_store)
        second = bridge.send(:contracts_store)

        expect(first).to equal(second)
      end
    end

    context "without a sidecar" do
      around do |example|
        Dir.mktmpdir do |tmp|
          Dir.chdir(tmp) { example.run }
        end
      end

      it "returns an empty store without raising" do
        fresh = new_bridge
        store = fresh.send(:contracts_store)

        expect(store).to be_a(Steep::Contracts::Store)
        expect(store.empty?).to be true
      end
    end

    context "with a malformed sidecar" do
      around do |example|
        Dir.mktmpdir do |tmp|
          dir = File.join(tmp, "sig", "generated")
          FileUtils.mkdir_p(dir)
          File.write(File.join(dir, ".steep_contracts.yml"), "not: valid: yaml:\n  - [unbalanced")
          Dir.chdir(tmp) { example.run }
        end
      end

      it "warns and falls back to an empty store" do
        fresh = new_bridge
        # The Steep loader catches Psych::SyntaxError internally and returns
        # Store.empty, so our rescue isn't exercised — but the path is still
        # safe and produces an empty store rather than blowing up.
        store = fresh.send(:contracts_store)

        expect(store).to be_a(Steep::Contracts::Store)
        expect(store.empty?).to be true
      end
    end
  end

  describe "#callback_self_types" do
    # Reads the `applies_self` callback sidecar (.steep_callbacks.yml,
    # felixefelip/steep#27) so call-site inference can resolve `self`
    # inside an after-validation callback to the validated record type.
    # The dummy's sidecar declares `Comment#notify_post_author` →
    # `Comment & Comment::Validated`.
    it "maps callback handler methods to their refined self type" do
      result = bridge.callback_self_types("Comment")
      expect(result["notify_post_author"]).to eq("Comment & Comment::Validated")
    end

    it "normalizes a leading :: in the class name" do
      expect(bridge.callback_self_types("::Comment")).to eq(bridge.callback_self_types("Comment"))
    end

    it "returns an empty hash for a class with no callback entries" do
      expect(bridge.callback_self_types("Foo")).to eq({})
    end

    it "returns an empty hash for nil" do
      expect(bridge.callback_self_types(nil)).to eq({})
    end
  end

  describe "#postcondition_established_ivars" do
    # Reads the postconditions sidecar so call-site inference can use a FLOW
    # fact the analyzer cannot derive: a controller's declared `@post` is
    # nilable (assigned in `set_post`, not in `initialize`), but past the
    # `set_post` call it is narrowed. The dummy's sidecar declares
    # `PostsController#set_post` → `@post: (::Post & ::Post::Validated)`.
    it "maps a method to the ivars it proves populated" do
      result = bridge.postcondition_established_ivars("PostsController")

      expect(result["set_post"]).to eq("@post" => "(::Post & ::Post::Validated)")
    end

    it "keys ivars with the `@`, matching how Prism names an ivar read" do
      result = bridge.postcondition_established_ivars("PostsController")

      expect(result["set_post"].keys).to all(start_with("@"))
    end

    it "normalizes a leading :: in the class name" do
      expect(bridge.postcondition_established_ivars("::PostsController"))
        .to eq(bridge.postcondition_established_ivars("PostsController"))
    end

    it "omits methods whose postcondition establishes no ivar" do
      # An entry can carry only a `self:` refinement or a returns-establishment;
      # those say nothing about an ivar and must not appear as an empty map.
      result = bridge.postcondition_established_ivars("PostsController")

      expect(result.values).to all(satisfy { |ivars| !ivars.empty? })
    end

    it "returns an empty hash for a class with no entries" do
      expect(bridge.postcondition_established_ivars("Foo")).to eq({})
    end

    it "returns an empty hash for nil" do
      expect(bridge.postcondition_established_ivars(nil)).to eq({})
    end
  end

  describe "#argument_entry_partitions" do
    # Argument-sensitive partitions (felixefelip/steep#89, #91, #95): per (method,
    # parameter, literal), what the callers passing that literal had established. The
    # dummy's controller-runtime `render` override dispatches `case target when :edit`.
    it "maps a method to its per-literal partitions" do
      result = bridge.argument_entry_partitions("PostsController")

      edit = result["render"].find { |p| p[:pattern] == ":edit" }
      expect(edit).not_to be_nil
      expect(edit[:param]).to eq("target")
      expect(edit[:ivars]["@post"]).to eq("::Post & ::Post::Validated")
    end

    it "keeps each literal's partition separate" do
      result = bridge.argument_entry_partitions("PostsController")

      new_partition = result["render"].find { |p| p[:pattern] == ":new" }
      expect(new_partition[:ivars]["@post"]).to eq("::Post")
    end

    it "normalizes a leading :: in the class name" do
      expect(bridge.argument_entry_partitions("::PostsController"))
        .to eq(bridge.argument_entry_partitions("PostsController"))
    end

    it "returns an empty result for a class with no partitions" do
      expect(bridge.argument_entry_partitions("Foo")).to be_empty
    end

    it "returns an empty result for nil" do
      expect(bridge.argument_entry_partitions(nil)).to eq({})
    end
  end

  describe "#constant_types" do
    it "tipa constantes literais pelo RHS" do
      code = <<~RUBY
        class Foo
          MAX = 8
          DEFAULT_NAME = "Blue"
        end
      RUBY

      result = bridge.constant_types(code, file: nil)
      expect(result["MAX"]).to eq("Integer")
      expect(result["DEFAULT_NAME"]).to eq("String")
    end

    it "infere o tipo de elemento de literais de array" do
      code = <<~RUBY
        class Foo
          WEIGHTS = [1, 2, 3]
        end
      RUBY

      expect(bridge.constant_types(code, file: nil)["WEIGHTS"]).to eq("Array[Integer]")
    end

    it "chaveia constantes de path pelo nome puro (casgn)" do
      code = <<~RUBY
        class Foo
        end
        Foo::LIMIT = 100
      RUBY

      expect(bridge.constant_types(code, file: nil)["LIMIT"]).to eq("Integer")
    end

    it "omite constantes cujo RHS é untyped" do
      code = <<~RUBY
        class Foo
          UNKNOWN = some_runtime_call
        end
      RUBY

      expect(bridge.constant_types(code, file: nil)).not_to have_key("UNKNOWN")
    end

    it "retorna hash vazio para código inválido" do
      expect(bridge.constant_types("!!!invalid ruby", file: nil)).to eq({})
    end
  end

  # The two env-backed constant lookups, pinned directly rather than through the
  # snapshots they feed. Both answer "no" by returning nil/false, so anything that
  # breaks the environment access — the class method moving, say — reads as "this
  # constant is not a class" and every `?Klass` default quietly becomes `?untyped`,
  # eight snapshots away from the cause.
  describe "env-backed constant lookups" do
    it "recognizes a class of the project as a class" do
      expect(bridge.class_or_module?("Palette", namespace: nil)).to be(true)
      expect(bridge.class_or_module?("Post", namespace: nil)).to be(true)
    end

    it "says no for a name that is not a class" do
      expect(bridge.class_or_module?("NoSuchConstantAnywhere", namespace: nil)).to be(false)
    end

    it "reads a constant's declared type out of the environment" do
      # `sig/` of the dummy declares it; a class reference has no `casgn` and so
      # is absent here by design — that is `class_or_module?`'s question.
      expect(bridge.constant_type_from_env("Post", namespace: nil)).to be_nil
    end

    # `RBS::TypeName.parse` raises a bare RuntimeError on a string that is no
    # constant path at all, and a caller can hand one over. Skipping that
    # candidate is the only failure either lookup absorbs — everything else
    # raised in there is a bug and must surface.
    it "skips a candidate that is not a constant path" do
      expect(bridge.class_or_module?("", namespace: nil)).to be(false)
      expect(bridge.constant_type_from_env("", namespace: nil)).to be_nil
      expect(bridge.class_or_module?("Post", namespace: "")).to be(true)
    end

    # The type is emitted into a signature that can live in any namespace, so the answer
    # has to be the name the ENV matched, not the one the call site wrote.
    it "answers which class/module, fully qualified" do
      expect(bridge.class_or_module_name("Post", namespace: nil)).to eq("::Post")
      expect(bridge.class_or_module_name("Notifiable", namespace: "Post")).to eq("::Post::Notifiable")
      expect(bridge.class_or_module_name("NoSuchConstantAnywhere", namespace: nil)).to be_nil
    end
  end

  # Whether a receiverless call to the target's instance methods can appear in ANY file:
  # `include Foo` in a class body is `Module#include` on the class object. Read off the
  # ancestor graph rather than a list of names, so it cannot drift from RBS.
  describe "#universal_ancestor?" do
    it "says yes for what sits behind every class object and every object" do
      %w[Module Class Object Kernel BasicObject ::Module].each do |name|
        expect(bridge.universal_ancestor?(name)).to be(true), "expected #{name} to be universal"
      end
    end

    it "says no for an ordinary class or module, however widely included" do
      %w[Post Comparable Enumerable Post::Notifiable NoSuchConstantAnywhere].each do |name|
        expect(bridge.universal_ancestor?(name)).to be(false), "expected #{name} NOT to be universal"
      end
    end
  end

  describe "#all_expression_types" do
    it "maps every typed expression to its type" do
      code = <<~RUBY
        class Foo
          def bar
            x = Comment.find(1)
          end
        end
      RUBY

      result = bridge.all_expression_types(code, file: nil)
      expect(result).not_to be_empty
      # The lvasgn for x is on line 3
      typed_values = result.values
      expect(typed_values).to include("(Comment & Comment::Validated)")
    end

    # felixefelip/rbs_infer#168. A receiver starts exactly where its call does,
    # so three expressions here begin at 3:4 and only the range tells them
    # apart. Keyed by the start alone they collapsed into one entry, and the
    # answer the caller-side inference read was whichever `each_typing` yielded
    # last — the receiver, whenever the call itself was `untyped`.
    it "keys an expression by its whole range, so a receiver cannot answer for its call" do
      code = <<~RUBY
        class Foo
          def bar
            Comment.find(1).body
          end
        end
      RUBY

      result = bridge.all_expression_types(code, file: nil)

      expect(result["3:4-3:11"]).to eq("singleton(Comment)")
      expect(result["3:4-3:19"]).to eq("(Comment & Comment::Validated)")
      expect(result["3:4-3:24"]).to eq("String")
    end

    it "types a self handed to a call as the self that call runs on" do
      code = <<~RUBY
        class Comment
          p(self)

          class << self
            def a = p(self)
          end

          def self.b = p(self)

          def c = p(self)
        end
      RUBY

      result = bridge.all_expression_types(code, file: nil)

      expect(result.values_at("2:4-2:8", "5:14-5:18", "8:17-8:21", "10:12-10:16"))
        .to eq(["singleton(Comment)", "singleton(Comment)", "singleton(Comment)", "Comment"])
    end

    it "returns empty hash for unparseable code" do
      result = bridge.all_expression_types("!!!invalid ruby", file: nil)
      expect(result).to eq({})
    end

    it "returns empty hash for a comment steep check reports as an annotation syntax error" do
      code = <<~RUBY
        class Foo
          # Inject `@type self:` for concerns
          def bar = 1
        end
      RUBY

      expect(bridge.all_expression_types(code, file: nil)).to eq({})
    end
  end

  describe "#type_check" do
    it "checks a file's own text under the file's path" do
      Dir.mktmpdir do |dir|
        file = File.join(dir, "path_probe.rb")
        File.write(file, "class PathProbe\nend\n")

        expect(new_bridge.type_check(File.read(file), file: file).source.path).to eq(Pathname(file))
      end
    end

    it "checks any other text under no path, since its sites are not the file's" do
      Dir.mktmpdir do |dir|
        file = File.join(dir, "path_probe.rb")
        File.write(file, "class PathProbe\nend\n")

        expect(new_bridge.type_check("# @type self: untyped\n#{File.read(file)}", file: file).source.path)
          .to eq(described_class::CheckedPath::UNFILED)
      end
    end
  end

  # Type-check results and the sidecar stores depend on (source, env, stores) —
  # never on the target class — so they are shared across bridges rather than
  # rebuilt per analysis. What makes that safe is the key: the Steep context,
  # which `SteepEnvironment.reset!` replaces.
  describe "sharing across bridges" do
    it "hands two bridges the same sidecar store" do
      expect(new_bridge.send(:contracts_store))
        .to equal(new_bridge.send(:contracts_store))
    end

    it "hands two bridges the same type-check result" do
      source = "class SharedProbe\n  def go = 1\nend\n"

      expect(new_bridge.type_check(source, file: nil))
        .to equal(new_bridge.type_check(source, file: nil))
    end

    it "buckets everything under one context, so one key invalidates all of it" do
      context = RbsInfer::Signatures::SteepEnvironment.steep_context
      bucket = described_class.shared(context)

      rust_keys = %i[rust_sessions rust_type_checks]

      expect(described_class.shared(context)).to equal(bucket)
      expect(bucket.keys - rust_keys).to contain_exactly(:type_checks, :sidecars)
    end

    # The reason there is no second `reset!` to call: the bucket is keyed on the
    # context object, so dropping the environment drops what was computed
    # against it. A result must never outlive the RBS it was derived from.
    it "drops the shared bucket when the environment is reset" do
      before_reset = described_class.shared(RbsInfer::Signatures::SteepEnvironment.steep_context)

      RbsInfer::Signatures::SteepEnvironment.reset!
      after_reset = described_class.shared(RbsInfer::Signatures::SteepEnvironment.steep_context)

      expect(after_reset).not_to equal(before_reset)
      expect(after_reset[:type_checks]).to be_empty
      expect(after_reset[:sidecars]).to be_empty
    end
  end

  # felixefelip/rbs_infer#191. The relation `Ruby::MethodBodyTypeMismatch`
  # reports on, asked of Steep's own check so a generated signature can be
  # corrected exactly when the checker would reject it.
  describe "#accepts?" do
    it "answers true for a body type the declaration covers" do
      expect(bridge.accepts?("String", "String")).to be(true)
      expect(bridge.accepts?("(String | Array[String])", "String")).to be(true)
      expect(bridge.accepts?("String?", "String")).to be(true)
    end

    it "answers false for a body type the declaration does not cover" do
      expect(bridge.accepts?("String", "(String | Array[String])")).to be(false)
      expect(bridge.accepts?("String", "Integer")).to be(false)
    end

    # Signatures write relative names; the definitions are filed under absolute
    # ones. Without absolutizing, every project type would be undecidable.
    it "resolves a relative name to the project's definition" do
      expect(bridge.accepts?("ApplicationRecord", "User")).to be(true)
      expect(bridge.accepts?("User", "ApplicationRecord")).to be(false)
    end

    # `nil` is "cannot decide", which a caller must not read as "does not
    # accept" — `self` names the enclosing definition, and there is none here.
    it "answers nil for a type it cannot compare" do
      expect(bridge.accepts?("self", "User")).to be_nil
      expect(bridge.accepts?("Array[self]", "Array[User]")).to be_nil
      expect(bridge.accepts?("String", "not a type[")).to be_nil
    end
  end

  # felixefelip/rbs_infer#345. Same type up to literals, body strictly more
  # precise.
  describe "#literal_refinement?" do
    it "answers true where the body fixes the value the declaration leaves open" do
      expect(bridge.literal_refinement?("String", '"name_delete"')).to be(true)
      expect(bridge.literal_refinement?("String", '("name_delete" | "delete")')).to be(true)
      expect(bridge.literal_refinement?("Integer", "42")).to be(true)
      expect(bridge.literal_refinement?("Array[String]", 'Array["a"]')).to be(true)
      expect(bridge.literal_refinement?("{ body: String }", '{ body: "a" }')).to be(true)
    end

    it "answers true where the body fixes one value out of a declared union" do
      expect(bridge.literal_refinement?('("name_delete" | "delete")', '"name_delete"')).to be(true)
      expect(bridge.literal_refinement?('("a" | "b")?', '"a"?')).to be(true)
    end

    it "answers true where the body fixes how many elements there are" do
      expect(bridge.literal_refinement?("Array[String]", '[ "a", "b" ]')).to be(true)
      expect(bridge.literal_refinement?('Array[("a" | "b" | "c")]', '[ "a", "b", "c" ]')).to be(true)
      expect(bridge.literal_refinement?("Array[untyped]", '[ "a", "b" ]')).to be(true)
      expect(bridge.literal_refinement?("[ String, Integer ]", '[ "a", 1 ]')).to be(true)
    end

    it "answers false where a tuple is not the array made exact" do
      # Fewer elements than the declaration says, which is not more precise.
      expect(bridge.literal_refinement?('[ "a", "b" ]', '[ "a" ]')).to be(false)
      expect(bridge.literal_refinement?("Array[Integer]", '[ "a" ]')).to be(false)
      # Nothing fixed: a tuple of classes says how many, not which values.
      expect(bridge.literal_refinement?("Array[String]", "[ String, String ]")).to be(false)
    end

    it "answers false where the two types differ only in spelling" do
      expect(bridge.literal_refinement?('("a" | "b")?', '("a" | "b" | nil)')).to be(false)
      expect(bridge.literal_refinement?('"a"', '"a"')).to be(false)
    end

    # `bool` IS `(true | false)`, so a boolean literal is that declaration said
    # exactly — it only used to fail because a literal widens to its CLASS, and
    # the class of `false` is one arm of the union rather than the union.
    it "answers true where the body fixes which boolean it is" do
      expect(bridge.literal_refinement?("bool", "true")).to be(true)
      expect(bridge.literal_refinement?("bool", "false")).to be(true)
      expect(bridge.literal_refinement?("(User | bool)", "(User | true)")).to be(true)
    end

    it "answers false for a boolean that fixes nothing" do
      expect(bridge.literal_refinement?("bool", "(true | false)")).to be(false)
      expect(bridge.literal_refinement?("true", "true")).to be(false)
    end

    it "answers false for a refinement that is not about literals" do
      expect(bridge.literal_refinement?("Numeric", "Integer")).to be(false)
      expect(bridge.literal_refinement?("String?", "String")).to be(false)
      expect(bridge.literal_refinement?("String?", '"a"')).to be(false)
      expect(bridge.literal_refinement?("Integer", '"a"')).to be(false)
    end

    it "answers nil for a type it cannot compare" do
      expect(bridge.literal_refinement?("self", '"a"')).to be_nil
      expect(bridge.literal_refinement?("not a type[", '"a"')).to be_nil
      expect(bridge.literal_refinement?("String", "not a type[")).to be_nil
    end
  end

  describe "#refinement?" do
    it "answers true where the body returns a subclass of the declared class" do
      expect(bridge.refinement?("Numeric", "Integer")).to be(true)
      expect(bridge.refinement?("ApplicationRecord", "User")).to be(true)
      expect(bridge.refinement?("ApplicationRecord?", "User?")).to be(true)
    end

    it "answers true where the body returns some of the alternatives the union lists" do
      expect(bridge.refinement?("(String | Integer | Symbol)", "String")).to be(true)
      expect(bridge.refinement?("(String | Integer | Symbol)", "(String | Symbol)")).to be(true)
      expect(bridge.refinement?("(String | Integer)?", "String?")).to be(true)
      expect(bridge.refinement?("(Numeric | String)", "Integer")).to be(true)
    end

    it "answers true where the body fixes the value the declaration leaves open" do
      expect(bridge.refinement?("String", '"name_delete"')).to be(true)
      expect(bridge.refinement?("bool", "true")).to be(true)
      expect(bridge.refinement?("Array[String]", '[ "a", "b" ]')).to be(true)
    end

    it "answers false where the body differs from the declaration by nil" do
      expect(bridge.refinement?("(String | Integer)?", "String")).to be(false)
      expect(bridge.refinement?("(String | Integer)", "String?")).to be(false)
      expect(bridge.refinement?("ApplicationRecord?", "User")).to be(false)
    end

    it "answers false for the same type, a wider one or an unrelated one" do
      expect(bridge.refinement?("String", "String")).to be(false)
      expect(bridge.refinement?('("a" | "b")?', '("a" | "b" | nil)')).to be(false)
      expect(bridge.refinement?("User", "ApplicationRecord")).to be(false)
      expect(bridge.refinement?("String", "Integer")).to be(false)
    end

    it "answers false where untyped makes the two types accept each other" do
      expect(bridge.refinement?("Array[untyped]", "Array[String]")).to be(false)
      expect(bridge.refinement?("Array[String]", "Array[untyped]")).to be(false)
    end

    it "answers nil for a type it cannot compare" do
      expect(bridge.refinement?("(self | String)", "String")).to be_nil
    end
  end

  # felixefelip/rbs_infer#286. Steep decides reachability while typing the `if`;
  # this reads that verdict back so the return-type widening can follow the
  # checker instead of the parser.
  describe "#unreachable_branch_ranges" do
    it "covers the `return` of a guard the checker has already refuted" do
      code = <<~RUBY
        class Foo
          def bar
            name = "farm"
            return if name.nil?

            name
          end
        end
      RUBY

      ranges = bridge.unreachable_branch_ranges(code, file: nil)

      expect(ranges.size).to eq(1)
      expect(code.byteslice(ranges[0].begin, ranges[0].size)).to eq("return")
    end

    it "is empty for a guard that can genuinely run" do
      code = <<~RUBY
        class Foo
          def bar
            name = User.where(active: true).first
            return if name.nil?

            name
          end
        end
      RUBY

      expect(bridge.unreachable_branch_ranges(code, file: nil)).to be_empty
    end

    # The consumer reads Prism nodes, which carry BYTE offsets; Steep's parser
    # indexes its buffer by CHARACTER. On an ASCII file the two agree, which is
    # why every snapshot fixture would miss this — one multibyte character before
    # the guard is enough to slide the range onto the wrong node.
    it "answers in byte offsets, not character offsets" do
      code = <<~RUBY
        class Foo
          # ação, coração, não — multibyte antes da guarda
          def bar
            name = "fazenda"
            return if name.nil?

            name
          end
        end
      RUBY

      range = bridge.unreachable_branch_ranges(code, file: nil).fetch(0)

      expect(code.byteslice(range.begin, range.size)).to eq("return")
      # What a character-indexed range would have pointed at, spelled out so a
      # regression reads as "it went back to characters" rather than an offset
      # nobody can place.
      expect(code[range.begin, range.size]).not_to eq("return")
    end
  end
end
