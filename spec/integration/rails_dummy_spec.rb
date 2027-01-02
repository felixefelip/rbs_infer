# frozen_string_literal: true

require "spec_helper"
require "rbs_infer/extensions/rails/current_attributes_runtime_generator"
# Registers the ERB path -> class convention (`Project::SourceOwners`). The CLI requires
# it for real runs; the in-process specs have to do the same, or templates are read as
# sources but belong to no class and are never selected as callers.
require "rbs_infer/extensions/rails/views/erb_source_owner"

RSpec.describe "Rails dummy app integration", :dummy_app do
  # `.erb` belongs here for the same reason `.rb` does: a template's calls are call sites,
  # and since the ERB-as-source-format work they are read like any other source. Helper
  # parameters are typed from exactly those call sites.
  # Mirrors how the CLI is invoked (`rbs_infer app/ sig/`): `.erb` because a template's
  # calls are call sites like any other, and `sig/` because the runtime pseudo-code lives
  # there — it is what gives a template's class its ivars and its `include`s.
  let(:source_files) { Dir["app/**/*.rb"] + Dir["app/**/*.erb"] + Dir["sig/**/*.rb"] }
  let(:expectations_dir) { Pathname.new(File.expand_path("../expectations", __dir__)) }

  # Generate sig/rbs_rails/ types once before running snapshot tests
  before(:all) do
    Dir.chdir(DUMMY_APP_ROOT) do
      Bundler.with_unbundled_env do
        system("bundle", "install", "--quiet", exception: true)
        system("bundle", "exec", "rake", "db:create", "db:migrate", "RAILS_ENV=development", exception: true,
                                                                                             out: File::NULL, err: File::NULL)
        system("bundle", "exec", "rake", "rbs_rails:all", exception: true, out: File::NULL, err: File::NULL)
        system("bundle", "exec", "rbs", "collection", "install", exception: true, out: File::NULL, err: File::NULL)
      end
    end
  end

  def generate_rbs(target_class:, target_file:, **kwargs)
    RbsInfer::Analyzer.new(
      target_class: target_class,
      target_file: target_file,
      source_files: source_files,
      **kwargs
    ).generate_rbs
  end

  def expected_rbs(name)
    expectations_dir.join("#{name}.rbs").read
  end

  # To regenerate expectations after intentional changes:
  #   UPDATE_EXPECTATIONS=1 bundle exec rspec spec/integration/
  def assert_snapshot(name, target_file:, target_class: nil, **kwargs)
    rbs = RbsInfer::Analyzer.new(
      target_class: target_class,
      target_file: target_file,
      source_files: source_files,
      **kwargs
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      # A snapshot named for a nested target (`models/example55/baz`) is the
      # first file in its directory; without this the write raises ENOENT and
      # the refresh silently covers less than it was asked to.
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  it "User model matches expected RBS" do
    assert_snapshot("models/user", target_class: "User", target_file: "app/models/user.rb")
  end

  it "Post model matches expected RBS" do
    assert_snapshot("models/post", target_class: "Post", target_file: "app/models/post.rb")
  end

  # Everything Devise contributes to this model is invisible to the parser — `devise`
  # mixes its modules in at class-definition time. What the snapshot pins is that the
  # analyzer emits the model's OWN members and nothing speculative for the macro.
  it "Account model matches expected RBS" do
    assert_snapshot("models/account", target_class: "Account", target_file: "app/models/account.rb")
  end

  it "Comment model matches expected RBS" do
    assert_snapshot("models/comment", target_class: "Comment", target_file: "app/models/comment.rb")
  end

  it "Tag model matches expected RBS" do
    assert_snapshot("models/tag", target_class: "Tag", target_file: "app/models/tag.rb")
  end

  it "Notification model matches expected RBS" do
    assert_snapshot("models/notification", target_class: "Notification", target_file: "app/models/notification.rb")
  end

  it "PostTag model matches expected RBS" do
    assert_snapshot("models/post_tag", target_class: "PostTag", target_file: "app/models/post_tag.rb")
  end

  # The payoff of the ActionText generator, and the proof that the work is the
  # CORE's: `has_rich_text :content` writes nothing here, and `content` still
  # lands on the model — the checker folded the macro's `class_eval` string at
  # this call site and `StringEvalMacroExpander` placed it. The types come from
  # the bodies (`rich_text_content || build_rich_text_content`, `.present?`),
  # never from the generator, and `summary` comes through the
  # `store_if_blank: false` writer — the branch narrowing picked, against the
  # `content` above it, which takes the default the call leaves out.
  it "Article model matches expected RBS" do
    assert_snapshot("models/article", target_class: "Article", target_file: "app/models/article.rb")
  end

  # `assigned?` is the nilable-receiver predicate: `post` is `::Post?`, and the
  # nil branch of `present?` is what the resolver used to drop.
  it "Assignment model matches expected RBS" do
    assert_snapshot("models/assignment", target_class: "Assignment", target_file: "app/models/assignment.rb")
  end

  it "Current (CurrentAttributes) matches expected RBS" do
    assert_snapshot("models/current", target_class: "Current", target_file: "app/models/current.rb")
  end

  it "Palette (class constants) matches expected RBS" do
    assert_snapshot("models/palette", target_class: "Palette", target_file: "app/models/palette.rb")
  end

  # `class_eval` / `module_eval` with a constant receiver: plain Ruby, statically
  # decidable, and read by NEITHER repo today — the snapshot records the gap. Every
  # method defined inside the blocks is absent here, and `steep check` attributes
  # them to `::Object` (four entries in `steep_baseline.txt`).
  #
  # `EvalReopen::Slots` next door is fully typed (`slot: () -> String?`), so the
  # `super` inside the `class_eval` block has a real target waiting for it: this is
  # the same shape as a store-accessor override in a concern's `included do`, which
  # Rails implements *as* a `class_eval` on the includer.
  it "EvalReopen (class_eval reopen) matches expected RBS" do
    assert_snapshot("models/eval_reopen", target_class: "EvalReopen", target_file: "app/models/eval_reopen.rb")
  end

  it "EvalReopen::Slots (the class_eval block's super target) matches expected RBS" do
    assert_snapshot("models/eval_reopen/slots", target_class: "EvalReopen::Slots",
                                                target_file: "app/models/eval_reopen/slots.rb")
  end

  # `Module#included` is a plain Ruby hook: `include X` calls `X.included(self)`, so
  # `base.class_eval do ... end` inside it defines the block's methods on the INCLUDER.
  # The snapshot records the gap — they are attributed to the module instead, which is
  # why `slot`'s `super` finds nothing and `IncludedHookCaller#read_slot` reads
  # `untyped` where the slot is `String?`.
  #
  # This is the plain-Ruby core of the `included do` problem; ActiveSupport::Concern is
  # sugar over the same shape. `ClassEvalExpander` declines it correctly for what it
  # knows: the receiver is a method parameter, so the call names no class — the hosts
  # have to come from the mixin graph.
  it "IncludedHook file matches expected RBS for every declared target" do
    assert_snapshot("models/included_hook", target_file: "app/models/included_hook.rb")
  end

  it "IncludedHook::Slots (the hook block's super target) matches expected RBS" do
    assert_snapshot("models/included_hook/slots", target_class: "IncludedHook::Slots",
                                                  target_file: "app/models/included_hook/slots.rb")
  end

  # One module written both ways in one file: `class Example49; module Baz` nests it
  # and `module Example49::Baz` reopens it at top level. Ruby merges the two, and so
  # must the RBS — emitted from both mechanisms, the file declared `Baz` twice with
  # `color` in each copy, which RBS rejects outright
  # (`DuplicatedMethodDefinitionError`, raised by `build_instance` and so poisoning
  # the whole environment rather than this file).
  #
  # The whole FILE, with no `target_class`: the bug lives in the multi-target path,
  # which is what decides how many blocks a file emits and is skipped entirely when a
  # single target is named. Its symptom is a second declaration, so a snapshot is
  # what states it directly — the Steep baseline would catch the regression only as
  # an environment-wide failure that names no file.
  it "Example49 (a module reopened at top level) is declared once, not once per spelling" do
    assert_snapshot("models/example49", target_file: "app/models/example49.rb")
  end

  it "example14 (a halt check whose establisher always runs) matches expected RBS" do
    assert_snapshot("models/example14", target_file: "app/models/example14.rb")
  end

  it "example15 (the same, established through a class-level registry) matches expected RBS" do
    assert_snapshot("models/example15", target_file: "app/models/example15.rb")
  end

  it "example16 (the authentication chain in the shape an app writes it) matches expected RBS" do
    assert_snapshot("models/example16", target_file: "app/models/example16.rb")
  end

  it "example27 (nil defaults on a DSL method whose parameters arrive by two routes) matches expected RBS" do
    assert_snapshot("models/example27", target_file: "app/models/example27.rb")
  end

  it "example31 (a replayed block whose `super` resolves against the includer's chain) matches expected RBS" do
    assert_snapshot("models/example31", target_file: "app/models/example31.rb")
  end

  it "example33 (two DSL pairs in one file, each block belonging to its own source) matches expected RBS" do
    assert_snapshot("models/example33", target_file: "app/models/example33.rb")
  end

  it "example34 (`Module#include` reopened by the DSL, replaying `included do`) matches expected RBS" do
    assert_snapshot("models/example34", target_file: "app/models/example34.rb")
  end

  it "example35 (a `def self.` DSL reached by inheritance) matches expected RBS" do
    assert_snapshot("models/example35", target_file: "app/models/example35.rb")
  end

  it "example36 (the same, with an applier taking `*modules`) matches expected RBS" do
    assert_snapshot("models/example36", target_file: "app/models/example36.rb")
  end

  it "example37 (a `*modules` applier reached by `extend`) matches expected RBS" do
    assert_snapshot("models/example37", target_file: "app/models/example37.rb")
  end

  it "example38 (an applier reaching a private storage through `send`) matches expected RBS" do
    assert_snapshot("models/example38", target_file: "app/models/example38.rb")
  end

  it "example39 (an applier written as a core reopening in another file) matches expected RBS" do
    assert_snapshot("models/example39", target_file: "app/models/example39.rb")
  end

  it "example40 (a DSL that delegates to a holder object it memoizes) matches expected RBS" do
    assert_snapshot("models/example40", target_file: "app/models/example40.rb")
  end

  it "example41 (a hand-rolled `included do`, hook and storage in one method) matches expected RBS" do
    assert_snapshot("models/example41", target_file: "app/models/example41.rb")
  end

  it "example42 (one source applied by two classes) matches expected RBS" do
    assert_snapshot("models/example42", target_file: "app/models/example42.rb")
  end

  it "example43 (three appliers over two sources, one applying both) matches expected RBS" do
    assert_snapshot("models/example43", target_file: "app/models/example43.rb")
  end

  it "example44 (`included do` with the deref in each includer) matches expected RBS" do
    assert_snapshot("models/example44", target_file: "app/models/example44.rb")
  end

  it "example45 (a replay onto the target's singleton, landing class methods) matches expected RBS" do
    assert_snapshot("models/example45", target_file: "app/models/example45.rb")
  end

  it "example46 (a constant filled with a fresh module, written and `const_set`) matches expected RBS" do
    assert_snapshot("models/example46", target_file: "app/models/example46.rb")
  end

  it "example47 (`const_get(:X).module_eval(&block)`, returning what the block returns) matches expected RBS" do
    assert_snapshot("models/example47", target_file: "app/models/example47.rb")
  end

  it "example48 (`base.extend(const_get(:X))` in a hook, landing the extend on the host) matches expected RBS" do
    assert_snapshot("models/example48", target_file: "app/models/example48.rb")
  end

  it "example50 (a replay whose receiver is a local bound to a constant) matches expected RBS" do
    assert_snapshot("models/example50", target_file: "app/models/example50.rb")
  end

  it "example51 (a replay onto a module `const_set` creates in the method) matches expected RBS" do
    assert_snapshot("models/example51", target_file: "app/models/example51.rb")
  end

  it "example52 (`ActiveSupport::Concern#class_methods` letter for letter) matches expected RBS" do
    assert_snapshot("models/example52", target_file: "app/models/example52.rb")
  end

  it "example53 (a created module whose body reaches the host's singleton) matches expected RBS" do
    assert_snapshot("models/example53", target_file: "app/models/example53.rb")
  end

  it "example54 (the host, one file away from the concern that builds the module) matches expected RBS" do
    assert_snapshot("models/example54", target_file: "app/models/example54.rb")
  end

  it "example54/baz (the concern and its DSL together) matches expected RBS" do
    assert_snapshot("models/example54/baz", target_file: "app/models/example54/baz.rb")
  end

  it "example55 (the host, two files away from the DSL) matches expected RBS" do
    assert_snapshot("models/example55", target_file: "app/models/example55.rb")
  end

  it "example55/baz (the concern, one file away from its DSL) matches expected RBS" do
    assert_snapshot("models/example55/baz", target_file: "app/models/example55/baz.rb")
  end

  it "example56 (a guard the checker has already refuted) matches expected RBS" do
    assert_snapshot("models/example56", target_file: "app/models/example56.rb")
  end

  # `include Fields` inside `class Example57` is the nested concern every Rails app
  # writes, and the name it is written with is not the constant it reaches. The
  # replay pass asked the project for `Fields` as spelled, found no file, and left
  # the concern's `included do` where it was (felixefelip/rbs_infer#289).
  it "example57 (a concern included by its relative name) matches expected RBS" do
    assert_snapshot("models/example57", target_file: "app/models/example57.rb")
  end

  # `self.class.normalize(:indexed_by)` is a call site like any other, and the only
  # reason it was not read as one is that RBS declares `Kernel#class` as `() -> Class`
  # — a receiver naming no class. `normalize`'s parameter was typed by the caller
  # alone (felixefelip/rbs_infer#296).
  it "example61 (a class method reached through self.class) matches expected RBS" do
    assert_snapshot("models/example61", target_file: "app/models/example61.rb")
  end

  it "example61_caller (the other call site) matches expected RBS" do
    assert_snapshot("models/example61_caller", target_file: "app/models/example61_caller.rb")
  end

  # felixefelip/rbs_infer#331, now closed. The template method: a handler each
  # subclass implements, reached only through a dispatcher the BASE defines.
  # `Example65Greeter.dispatch("ada", greeting: "hello")` is read as a call site
  # of `Example65Greeter#handle`, because `new` inside an inherited singleton
  # method is the receiver of the call.
  #
  # The two handlers taking unrelated types is the assertion that matters: each
  # takes only its own dispatch site's arguments. They used to merge into the
  # base's `*args` and leave both `handle` methods `untyped`.
  it "example65 (a dispatcher on the base class) hands its arguments to the handlers" do
    assert_snapshot("models/example65", target_file: "app/models/example65.rb")
  end

  it "example65_greeter (one handler) matches expected RBS" do
    assert_snapshot("models/example65_greeter", target_file: "app/models/example65_greeter.rb")
  end

  it "example65_adder (the other handler, unrelated types) matches expected RBS" do
    assert_snapshot("models/example65_adder", target_file: "app/models/example65_adder.rb")
  end

  it "example65_caller (the two dispatch sites) matches expected RBS" do
    assert_snapshot("models/example65_caller", target_file: "app/models/example65_caller.rb")
  end

  # The dispatch site names a SUBCLASS that adds nothing, and it is the only
  # evidence this handler has. Matching the site on "the receiver is the target"
  # discarded it; matching on "the handler this receiver reaches belongs to the
  # target" keeps it — the same question `ancestry_match_key` asks of a direct
  # call, so the two paths agree.
  it "example65_reporter is typed through a subclass that adds nothing" do
    assert_snapshot("models/example65_reporter", target_file: "app/models/example65_reporter.rb")
  end

  it "example65_csv_reporter (the empty subclass) matches expected RBS" do
    assert_snapshot("models/example65_csv_reporter", target_file: "app/models/example65_csv_reporter.rb")
  end

  # A second hierarchy spelling its dispatcher exactly like the first one. Each
  # feeds only its own handler: this is the negative that would move every
  # example65 snapshot if the receiver ever stopped deciding which class is
  # reached.
  it "example65_impostor takes its own arguments and none of the Greeter's" do
    assert_snapshot("models/example65_impostor", target_file: "app/models/example65_impostor.rb")
  end

  # felixefelip/rbs_infer#300. A DSL that DEFERS: `append_features` registers the
  # module on the target when the target is one of its own, so `Middle` is a
  # waypoint and `hallmark` lands on `Example62`. `super` is the criterion — it
  # resolves only from the host, whose ancestors carry `Example62::Slots` — so
  # the landing is visible in this snapshot rather than only in a diagnostic:
  # `hallmark` under `Example62`, and `read_hallmark` returning `String`.
  it "example62 (a DSL that defers its stored block) matches expected RBS" do
    assert_snapshot("models/example62", target_file: "app/models/example62.rb")
  end

  # The slot the block's `super` reaches, in a file of its own like
  # `included_hook/slots.rb`. `String?` here and `String` on the host is the
  # whole assertion: the `|| "shared"` that removes the nil is in the def that
  # landed on `Example62`.
  it "example62/slots (the slot the replayed `super` reaches) matches expected RBS" do
    assert_snapshot("models/example62/slots", target_file: "app/models/example62/slots.rb")
  end

  it "example55/foo (the DSL in a file of its own) matches expected RBS" do
    assert_snapshot("models/example55/foo", target_file: "app/models/example55/foo.rb")
  end

  # An OVERRIDE takes its type from a DECLARATION instead of from its body.
  # `Example66Override`'s `included do` replaces `Example66Trackable#relevant?`
  # with a body reading a nilable accessor, so `bool?` is the honest answer and
  # Steep says so; the snapshot records `bool`, which is the contract the module
  # declared. `improve_method_return_types` fills the still-`untyped` member from
  # `known_return_types` — keyed by NAME, so a declaration answers — and the
  # member stops being `untyped` before the Steep pass is ever asked.
  #
  # Once written the answer is a FIXED POINT: the next run reads it back off this
  # class's own RBS (`build_class_types` step 6), so no number of `--max-passes`
  # converges out of it. Read off fizzy's `Card#should_check_mentions?`, where
  # this emits `() -> bool` and `steep check` answers `Cannot allow method body
  # have type (bool | nil) because declared as type bool`.
  it "example66 (an override typed from the module's declaration) matches expected RBS" do
    assert_snapshot("models/example66", target_file: "app/models/example66.rb")
  end

  # The contract half: `relevant?: () -> bool` is what the override inherits, and
  # `flag: bool?` is why the override's own body cannot honour it.
  it "example66_trackable (the template method and the nilable accessor) matches expected RBS" do
    assert_snapshot("models/example66_trackable", target_file: "app/models/example66_trackable.rb")
  end

  # A predicate that proves a SIBLING METHOD non-nil, so a guard in one method
  # pays for a dereference in another:
  #
  #   def spiking?     = source.windowed? && wide_enough?
  #   def wide_enough? = source.window.size > 10
  #
  # This snapshot pins the CONSUMER end: nothing about `Example67` itself
  # changes, which is the point — the whole fix lands on `Example67Source`, and
  # what this file gets is `steep_contracts.yml` losing the `spiking?` and
  # `detect` entries entirely and `wide_enough?` losing its `enforced: false`.
  # `steep_baseline.txt` lost the four `PreconditionUnsatisfied` and the
  # `NoMethod` along with them.
  #
  # Read off fizzy: `Card::ActivitySpike::Detector#has_activity_spike?` guards
  # with `card.entropic?` and `#recent_period` writes
  # `card.entropy.auto_clean_period`.
  it "example67 (a guard proving a sibling method non-nil) matches expected RBS" do
    assert_snapshot("models/example67", target_file: "app/models/example67.rb")
  end

  # The guarded half, and where the marker lands. `window: () -> Example67Window?`
  # is the slot, `windowed?: () -> bool` is the predicate that decides it, and
  # `class AfterWindowed` is what ties them: a `def`, not an `attr_reader`, since
  # the subject is a method's answer and this class has no ivar to declare.
  it "example67_source (the nilable slot and its predicate) matches expected RBS" do
    assert_snapshot("models/example67_source", target_file: "app/models/example67_source.rb")
  end

  # A `==` against a non-nil value proves its receiver non-nil, and a `&.` chain
  # carries that to the root. Seven writings of one guard separated three gaps —
  # `refine_node_type` having no `:csend` branch to put a literal comparison's
  # answer in; the `:csend` env join dropping the receiver's own pure-call
  # registration; and neither of those firing at all on the shape fizzy writes,
  # where an interpolated right-hand side and an `untyped` link leave the
  # comparison with no logic type to dispatch on. The baseline records none of
  # them.
  #
  # What the snapshot pins is the pair of markers, which is the same reading aimed
  # the other way: a truthy `labelled_and_stamped?` or `matched_and_stamped?` tells
  # this method's CALLERS that `latest` is there. Both are present, and that they
  # agree is the check that matters: they are the same fact reached through a `&&`
  # and through a `==`.
  #
  # Read off fizzy: `Card::ActivitySpike::Detector#card_was_just?`.
  it "example68 (an equality that should prove its csend chain) matches expected RBS" do
    assert_snapshot("models/example68", target_file: "app/models/example68.rb")
  end

  # The literal-type target, and the reason it is plain Ruby with no macro in it:
  # `has_rich_text` is the APPLICATION of this, not the mechanism. Every expected
  # answer is written beside the method it belongs to, and the snapshot below is
  # today's — every `String` in it is a place a literal is known and dropped.
  #
  # Five distinct failure modes, one file: `call_name_action` catches an
  # implementation that specializes nothing, `call_dynamic` one that specializes a
  # single hop, `name_action_dynamic` one that over-specializes the DECLARATION
  # from one call site, `call_unknown` one that picks a branch it cannot decide,
  # and `call_both` one that loses the literal on the way into a collection.
  #
  # `name_action_dynamic` and `call_unknown` have the same body and differ only in
  # having callers — which is the whole question, and which the parameter types
  # already state (`bool` against `untyped`) without any of the new machinery.
  it "example69 (literals that should survive a call site) matches expected RBS" do
    assert_snapshot("models/example69", target_file: "app/models/example69.rb")
  end

  # Array operations over literal elements (S1 of felixefelip/steep#171). The fold
  # takes a scalar `AST::Types::Literal` as its receiver, so `join`/`first`/`include?`
  # over an array of literals answers the nominal type — every line of the fixture
  # says the literal a reader of the file computes.
  it "example70 (core calls over an array of literals) matches expected RBS" do
    assert_snapshot("models/example70", target_file: "app/models/example70.rb")
  end

  # Where a `class_eval` of a string lands (felixefelip/steep#175). What it writes
  # is not in question — the checker reads the argument and never the receiver —
  # so the two methods missing below are missing for want of a place to put them,
  # not for want of a source. `from_inherited` landing on `Child` rather than on
  # the `Base` that defines the macro is the other half: the case a target read
  # off the receiver's TYPE would get wrong.
  it "example71 (which receiver a string eval may be written on) matches expected RBS" do
    assert_snapshot("models/example71", target_file: "app/models/example71.rb")
  end

  # Arrays built by `<<`, with no eval anywhere: giving `[]` + `<<` a tuple type
  # is a property of ARRAYS, and reading a macro's source is one consumer of it.
  # Two of the cases ask for more than precision — `aliased` and
  # `through_a_call` mutate under another name, so an implementation that tracks
  # the local without seeing the mutation answers WRONG rather than vaguely.
  it "example72 (arrays built by `<<`) matches expected RBS" do
    assert_snapshot("models/example72", target_file: "app/models/example72.rb")
  end

  # The same arrays as the RETURN type rather than as something read: a tuple
  # says how many elements there are and which is which, where `Array[union]`
  # says neither. The snapshot is what keeps the two routes to a tuple honest —
  # one built by `<<` and one simply written out — and it records the half that
  # is still open, `through_a_call` and `fill`, where the pushes happen in a
  # body this one cannot see.
  it "example73 (an array as what a method hands back) matches expected RBS" do
    assert_snapshot("models/example73", target_file: "app/models/example73.rb")
  end

  # A constant read for the value it was written with. The four that answer
  # `bool` are the point: a constant is written once by convention and not by
  # enforcement, so a name the file changes behind the reader's back has to
  # come out vague rather than confidently wrong.
  it "example74 (a constant read for the value it was written with) matches expected RBS" do
    assert_snapshot("models/example74", target_file: "app/models/example74.rb")
  end

  # A delegation macro written out in plain Ruby. `banana_delegate` is not a
  # name the tooling knows — the methods it writes land because every step of
  # its body is an ordinary question about values, and the snapshot is what
  # keeps that true.
  it "example75 (a macro whose methods land with their own types) matches expected RBS" do
    assert_snapshot("models/example75", target_file: "app/models/example75.rb")
  end

  # The same macro asking for the parameter list of the method it forwards to.
  # The list comes out of the target's own declaration, through a reflection the
  # checker answers rather than a name the tooling knows — and `short_name` is
  # absent from the snapshot on purpose: a subclass widens it, so which list the
  # reflection would have read depends on which class it ran on.
  it "example76 (a macro reading the parameters of what it forwards to) matches expected RBS" do
    assert_snapshot("models/example76", target_file: "app/models/example76.rb")
  end

  # The same macro reflecting on the object it was HANDED, which is how
  # `ActiveSupport::Delegation.generate` is written. The handed `self` is read in
  # the caller's frame, and that frame is the class whose body made the call —
  # so a subclass calling an inherited macro gets the method the subclass
  # reflects on.
  it "example77 (a macro reflecting on the owner it was handed) matches expected RBS" do
    assert_snapshot("models/example77", target_file: "app/models/example77.rb")
  end

  # The reflection from example76 handed back as a return value instead of being
  # spliced into an eval: `parameters[0][1]` on a method no subclass overrides.
  it "example78 (a method returning the name of another's parameter) matches expected RBS" do
    assert_snapshot("models/example78", target_file: "app/models/example78.rb")
  end

  # `Module#delegate`'s other half: the names arrive as a rest parameter and are
  # handed on as an array to the writer that loops over them. The array the
  # writer receives is the one the call site wrote, so each name gets its
  # method.
  it "example80 (a macro handing its names on as an array) matches expected RBS" do
    assert_snapshot("models/example80", target_file: "app/models/example80.rb")
  end

  # `delegate` itself, read from ActiveSupport's own source rather than by a
  # reader in the core (felixefelip/rbs_infer#355): a reader not named after
  # its class, an ivar and a module — the three the reader could not read.
  it "example81 (delegate to a reader, an ivar and a module) matches expected RBS" do
    assert_snapshot("models/example81", target_file: "app/models/example81.rb")
  end

  # `delegate … allow_nil: true`, on a reader that may be nil and on one that
  # cannot be (felixefelip/rbs_infer#393, item 3).
  it "example82 (delegate with allow_nil) matches expected RBS" do
    assert_snapshot("models/example82", target_file: "app/models/example82.rb")
  end

  # A literal stored in an object and read back in another method
  # (felixefelip/steep#205, stage 1). `@name` is fixed by `initialize`, so the
  # object is typed by what it holds and the stored macro's methods are defined
  # like the direct one's.
  it "example83 (a literal stored in an object, read in another method) matches expected RBS" do
    assert_snapshot("models/example83", target_file: "app/models/example83.rb")
  end

  # The stored literal changed after `new`, per call site (felixefelip/steep#205,
  # stage 2). `rename`'s marker carries one fact for both callers.
  it "example84 (a stored literal changed after new) matches expected RBS" do
    assert_snapshot("models/example84", target_file: "app/models/example84.rb")
  end

  # Rules accumulated in an object at load time and applied in another method,
  # the inflector's shape (felixefelip/steep#205, stage 3; felixefelip/steep#209).
  it "example85 (rules accumulated in an object at load time) matches expected RBS" do
    assert_snapshot("models/example85", target_file: "app/models/example85.rb")
  end

  # An ivar an `attr_accessor` rewrites, read back past the call that rewrote it
  # (felixefelip/steep#219). The accessor's write is not in `may_write`, so the
  # ivar counts as fixed and the macro's string folds to the value `new` was
  # given — `def draft` in steep_string_evals, while the method is `published`.
  it "example86 (an ivar an attr_accessor rewrites) matches expected RBS" do
    assert_snapshot("models/example86", target_file: "app/models/example86.rb")
  end

  # A literal stored by an ancestor's `initialize` — inherited, then reached
  # through a bare `super` — and read back in another method
  # (felixefelip/steep#230). The object state is composed along the
  # `initialize` chain, so `posts`/`comments` are defined.
  it "example87 (a literal stored by an ancestor's initialize) matches expected RBS" do
    assert_snapshot("models/example87", target_file: "app/models/example87.rb")
  end

  # Rules a module's body writes, read by a macro another class's body calls —
  # the `has_many` shape (felixefelip/steep#246). The state the module's body
  # leaves is known to the bodies that run after it, so `comment_ids` and
  # `category_ids` are defined on `Post`.
  it "example88 (a class's state read from a later body) matches expected RBS" do
    assert_snapshot("models/example88", target_file: "app/models/example88.rb")
  end

  # A string `class_eval` on a module the class builds with
  # `const_set(:GeneratedMethods, Module.new)` and includes — the shape Active
  # Record defines association readers with (felixefelip/steep#208). The module,
  # the include and `size`/`weight` are placed per call site, beside the
  # control's `color`/`shape`.
  it "example89 (a string eval on a generated, included module) matches expected RBS" do
    assert_snapshot("models/example89", target_file: "app/models/example89.rb")
  end

  # example89 with the memo in a module the class extends, where Active Record
  # writes `generated_association_methods` (felixefelip/steep#254).
  it "example90 (a string eval on a module an extended memo builds) matches expected RBS" do
    assert_snapshot("models/example90", target_file: "app/models/example90.rb")
  end

  # example90 with the class handed on through three frames before the string
  # is evaluated, as Active Record's `has_many` hands it to
  # `Builder::HasMany` (felixefelip/steep#255).
  it "example91 (a string eval on a module a class handed on builds) matches expected RBS" do
    assert_snapshot("models/example91", target_file: "app/models/example91.rb")
  end

  it "example92 (an inflector module whose memo fills its rules through tap) matches expected RBS" do
    assert_snapshot("models/example92", target_file: "app/models/example92.rb")
  end

  it "example93 (an inflector module whose rules a block writes through yield) matches expected RBS" do
    assert_snapshot("models/example93", target_file: "app/models/example93.rb")
  end

  it "example94 (a class-level registry filled in class bodies, read back by literal key) matches expected RBS" do
    assert_snapshot("models/example94", target_file: "app/models/example94.rb")
  end

  it "example95 (a class picked by a key of a hash literal argument) matches expected RBS" do
    assert_snapshot("models/example95", target_file: "app/models/example95.rb")
  end

  it "example96 (an options hash stored in a reflection, taken as keywords, normalized) matches expected RBS" do
    assert_snapshot("models/example96", target_file: "app/models/example96.rb")
  end

  it "example97 (a hash an object keeps, written through its reader by another object) matches expected RBS" do
    assert_snapshot("models/example97", target_file: "app/models/example97.rb")
  end

  it "example98 (a local hash of hashes handed to methods that read and write it) matches expected RBS" do
    assert_snapshot("models/example98", target_file: "app/models/example98.rb")
  end

  it "example99 (a hash of hashes an object keeps, reached through its reader) matches expected RBS" do
    assert_snapshot("models/example99", target_file: "app/models/example99.rb")
  end

  it "example100 (a reflection written and read back under a class-level registry) matches expected RBS" do
    assert_snapshot("models/example100", target_file: "app/models/example100.rb")
  end

  it "example101 (a concern's class method called bare in the body of its host) matches expected RBS" do
    assert_snapshot("models/example101", target_file: "app/models/example101.rb")
    assert_snapshot("models/example101/post", target_file: "app/models/example101/post.rb")
  end

  it "example102 (an inflector whose rules are read through a fallback walk over a hash's keyed memo) matches expected RBS" do
    assert_snapshot("models/example102", target_file: "app/models/example102.rb")
  end

  it "example103 (a superclass picked by the Ruby engine running it) matches expected RBS" do
    assert_snapshot("models/example103", target_file: "app/models/example103.rb")
  end

  it "example104 (rules memoized per locale in a Concurrent::Map) matches expected RBS" do
    assert_snapshot("models/example104", target_file: "app/models/example104.rb")
  end

  it "example105 (a base class calling on self a method only its subclasses define) matches expected RBS" do
    assert_snapshot("models/example105", target_file: "app/models/example105.rb")
  end

  it "example105_dog receives the argument the base class passes on self" do
    assert_snapshot("models/example105_dog", target_file: "app/models/example105_dog.rb")
  end

  it "example105_cat receives the same argument through the same inherited body" do
    assert_snapshot("models/example105_cat", target_file: "app/models/example105_cat.rb")
  end

  it "example105_caller (the two receivers) matches expected RBS" do
    assert_snapshot("models/example105_caller", target_file: "app/models/example105_caller.rb")
  end

  it "example106 (a visitor called back by the node it was handed) matches expected RBS" do
    assert_snapshot("models/example106", target_file: "app/models/example106.rb")
  end

  it "example106_counter receives the node when it is handed to accept directly" do
    assert_snapshot("models/example106_counter", target_file: "app/models/example106_counter.rb")
  end

  it "example106_printer receives the node when it is handed through the inherited visit" do
    assert_snapshot("models/example106_printer", target_file: "app/models/example106_printer.rb")
  end

  it "example106_caller (one visitor per path) matches expected RBS" do
    assert_snapshot("models/example106_caller", target_file: "app/models/example106_caller.rb")
  end

  it "example107 (overrides reached through a receiver typed as the base class) matches expected RBS" do
    assert_snapshot("models/example107", target_file: "app/models/example107.rb")
  end

  it "example107_caller matches expected RBS" do
    assert_snapshot("models/example107_caller", target_file: "app/models/example107_caller.rb")
  end

  it "example108 (a class attribute store defined with define_method through two frames) matches expected RBS" do
    assert_snapshot("models/example108", target_file: "app/models/example108.rb")
  end

  it "example109 (Active Record's has_many path, copied from the gem) matches expected RBS" do
    assert_snapshot("models/example109", target_file: "app/models/example109.rb")
    assert_snapshot("models/example109/core", target_file: "app/models/example109/core.rb")
  end

  it "example110 (Active Support's class_attribute, read from the installed gem) matches expected RBS" do
    assert_snapshot("models/example110", target_file: "app/models/example110.rb")
  end

  it "example111 (a reopen of a class declared with a generic superclass) matches expected RBS" do
    assert_snapshot("models/example111", target_file: "app/models/example111.rb")
  end

  it "example112 (a generic class built with new and no arguments) matches expected RBS" do
    assert_snapshot("models/example112", target_file: "app/models/example112.rb")
  end

  it "example113 (a class variable memo behind a fiber-local, the shape of I18n.fallbacks) matches expected RBS" do
    assert_snapshot("models/example113", target_file: "app/models/example113.rb")
  end

  it "example114 (a block handed on as an ordinary argument, the shape of concurrent-ruby's map backends) matches expected RBS" do
    assert_snapshot("models/example114", target_file: "app/models/example114.rb")
  end

  it "example115 (a read by a key a hash built with a default block never stored) matches expected RBS" do
    assert_snapshot("models/example115", target_file: "app/models/example115.rb")
  end

  it "example116 (a cache an inherited hook sets on each subclass, read at load time) matches expected RBS" do
    assert_snapshot("models/example116", target_file: "app/models/example116.rb")
  end

  it "example117 (a class cache only the method reading it writes, read when the app runs) matches expected RBS" do
    assert_snapshot("models/example117", target_file: "app/models/example117.rb")
  end

  it "example118 (example117 with a second writer the app runs before the read) matches expected RBS" do
    assert_snapshot("models/example118", target_file: "app/models/example118.rb")
  end

  it "example119 (example117 with the cache on an instance) matches expected RBS" do
    assert_snapshot("models/example119", target_file: "app/models/example119.rb")
  end

  it "example120 (example119 with a second writer the app runs before the read) matches expected RBS" do
    assert_snapshot("models/example120", target_file: "app/models/example120.rb")
  end

  it "example121 (example118 with the read before the second writer) matches expected RBS" do
    assert_snapshot("models/example121", target_file: "app/models/example121.rb")
  end

  it "example122 (example120 with the read before the second writer) matches expected RBS" do
    assert_snapshot("models/example122", target_file: "app/models/example122.rb")
  end

  it "example123 (a class cache read, cleared by a second writer, and read again) matches expected RBS" do
    assert_snapshot("models/example123", target_file: "app/models/example123.rb")
  end

  it "example124 (example123 with the cache on an instance) matches expected RBS" do
    assert_snapshot("models/example124", target_file: "app/models/example124.rb")
  end

  it "example125 (example120 with the admin kept in an array) matches expected RBS" do
    assert_snapshot("models/example125", target_file: "app/models/example125.rb")
  end

  it "example126 (a class cache reached through an object holding the class) matches expected RBS" do
    assert_snapshot("models/example126", target_file: "app/models/example126.rb")
  end

  it "example127 (the records a relation keeps, by its model) matches expected RBS" do
    assert_snapshot("models/example127", target_file: "app/models/example127.rb")
  end

  it "example128 (a proxy handed its owner keeps what it stores) matches expected RBS" do
    assert_snapshot("models/example128", target_file: "app/models/example128.rb")
  end

  it "example129 (an owner hands itself on with what it holds) matches expected RBS" do
    assert_snapshot("models/example129", target_file: "app/models/example129.rb")
  end

  it "example130 (a cache filled by an extended module's inherited hook) matches expected RBS" do
    assert_snapshot("models/example130", target_file: "app/models/example130.rb")
  end

  it "example131 (a class lookup shared by classes whose constructors differ) matches expected RBS" do
    assert_snapshot("models/example131", target_file: "app/models/example131.rb")
  end

  it "example132 (records loaded into an ivar on first use) matches expected RBS" do
    assert_snapshot("models/example132", target_file: "app/models/example132.rb")
  end

  # `send` with a literal symbol reaching a PRIVATE method — how MRI itself invokes the
  # mixin hooks (`rb_funcall` ignores visibility, and `included`/`append_features` are
  # private on `Module`), which is why the `Module#include` pseudo-code spells them that
  # way. Nothing here is undecidable: the receiver's type is known and the name is a
  # literal. The snapshot records both gaps — `stamp`'s parameter reads `untyped` because
  # rbs_infer indexes the file under `send` and never looks at the call site, and every
  # `#stamped`/`#called` reads `untyped` because Steep types `send` as `untyped` and so
  # checks nothing inside it. `#dynamic` is the limit case and must stay `untyped`.
  it "SendDispatch (send reaching a private method) matches expected RBS" do
    assert_snapshot("models/send_dispatch", target_class: "SendDispatch",
                                            target_file: "app/models/send_dispatch.rb")
  end

  # The call-site half, where the checker's answer shows: every one of these is the type
  # of a `send`, so every one reads `untyped` while `send` returns `untyped`. `#dynamic`
  # is the one that has to keep reading it.
  it "SendDispatchCaller (the send call sites) matches expected RBS" do
    assert_snapshot("models/send_dispatch_caller", target_class: "SendDispatchCaller",
                                                   target_file: "app/models/send_dispatch.rb")
  end

  # A namespaced service object called by its BARE name from the model that
  # encloses it (felixefelip/rbs_infer#129). The interesting half is `Post#archive` /
  # `#archive_via_singleton` in the Post snapshot above: `Archiver` there is
  # `Post::Archiver`, resolved from the enclosing namespace outward.
  it "Post::Archiver (namespaced service) matches expected RBS" do
    assert_snapshot("models/post/archiver", target_class: "Post::Archiver", target_file: "app/models/post/archiver.rb")
  end

  # The same shape one namespace over, and the half `Archiver` cannot show: the
  # caller is a CONCERN, so `self` is not the enclosing constant but whoever
  # includes it. The lexical answer `Post::Taggable` has `tag_names` and not
  # `published_at`; the annotators' `Post & Post::Taggable` has both, and this
  # snapshot is where the difference shows (felixefelip/rbs_infer#161).
  it "Post::TagDigest (self handed out by a concern) matches expected RBS" do
    assert_snapshot("models/post/tag_digest", target_class: "Post::TagDigest",
                                              target_file: "app/models/post/tag_digest.rb")
  end

  it "Coupon::Code (constant argument) matches expected RBS" do
    assert_snapshot("models/coupon/code", target_class: "Coupon::Code", target_file: "app/models/coupon/code.rb")
  end

  it "CborLike (value constant in value position) matches expected RBS" do
    assert_snapshot("models/cbor_like", target_class: "CborLike", target_file: "app/models/cbor_like.rb")
  end

  it "Current runtime reopen (pseudo-code) matches expected source" do
    # Snapshot of the desugar itself, separate from the RBS snapshot: a new bug
    # points straight to the right layer — reopen changes → generator bug;
    # identical reopen with a changed RBS → inference pipeline bug. The
    # `CurrentAttributesRuntimeGenerator` reopen is now BOTH the RBS-inference
    # source and the Steep-checked pseudo-code (felixefelip/steep#68 item 5).
    files = RbsInfer::Extensions::Rails::CurrentAttributesRuntimeGenerator.new(app_dir: ".", app_paths: RbsInfer::Extensions::Rails::AppPaths.conventional(".")).build
    reopen = files.find { |f| f[:filename] == "current.rb" }

    expect(reopen).not_to be_nil
    expect(Prism.parse(reopen[:source]).success?).to be(true)

    expectation_path = expectations_dir.join("steep_current_runtime/current.rb")
    if ENV["UPDATE_EXPECTATIONS"]
      expectation_path.dirname.mkpath
      expectation_path.write(reopen[:source])
    end

    expect(reopen[:source]).to eq(expectation_path.read)
  end

  # Multi-class fixture exercising the class-scoping fixes end to end
  # (felixefelip/rbs_infer#69, #70): three classes in one file. Without
  # scoping, `Board#initialize`'s `@user_name` leaked into a bogus
  # `Column::AfterInitialize`, `Column`'s `@column_name` leaked onto
  # `Board`/`Example`, and a local `board` in `Example.run` typed
  # `Column#board` as a non-nil `Board`. No target_class → the analyzer
  # discovers and emits all three classes.
  it "multi-class example file matches expected RBS (class scoping)" do
    name = "models/example"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # Nested classes reached through an INSTANCE, the counterpart to the
  # singleton delegation in example3. What this pins down:
  #
  # - `Example2::User`/`Example2::Foo` are emitted as separate targets, not
  #   flattened into `Example2` — which used to claim their `initialize`,
  #   both `name` attrs (colliding), and their `@name`/`@user` ivars.
  # - `foo.user = user` in `Example2.run` types `def user=`'s param as `User`,
  #   resolved relative to the enclosing namespace.
  # - `self.name = value.name` then rides that param to `name: String`, and
  #   `foo.name.upcase` makes `run` return `String` — the fixture's `# =>
  #   "JOHN DOE"` comment, checked.
  # - The setter synthesizes an `AfterUser` marker narrowing `user` to a
  #   non-nil `Example2::User`, which is what keeps the bare `attr_reader
  #   user: untyped` from being the last word.
  it "nested-class file via instance receiver matches expected RBS" do
    name = "models/example2"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example2.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # Nested classes as their own targets, plus the singleton→instance
  # delegation `Current` uses. Two things this pins down:
  #
  # - `Example3::User`/`Example3::Foo` are emitted as separate targets, not
  #   flattened into `Example3` (which used to claim their `initialize`,
  #   attrs, and `@name`).
  # - `Foo.user = user` types `def self.user=`'s param. `attr_accessor :user`
  #   exposes a SYNTHETIC writer whose param is named after the attr, but the
  #   explicit `def user=(value)` overriding it names the param `value`; when
  #   the synthetic name won, the call-site type was filed under `user` while
  #   the signature said `value`, so the substitution missed and both setters
  #   stayed `untyped`.
  # - `@foo_instance ||= Foo.new` in `def self.foo_instance` is a class-instance
  #   variable → `self.@foo_instance: Foo?`. It shares its name with the instance
  #   `attr_writer :foo_instance`, but that's an INSTANCE attr; only a singleton
  #   attr would suppress the `self.@foo_instance` slot (felixefelip/rbs_infer#86).
  it "nested-class file matches expected RBS (targets + setter param names)" do
    name = "models/example3"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example3.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  it "example4" do
    name = "models/example4"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example4.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # Second-hop transitive gap: `run` establishes `Foo.name` then calls
  # `Bar#foo_name` (1st hop — narrows, like example4), which calls
  # `Bar#deep_foo_name` (2nd hop — should narrow but doesn't, since the
  # method-entry fact isn't seeded into `foo_name`'s body to reach its callee).
  # The `deep_foo_name` read is a baselined error until a call-graph fixpoint
  # lands (the piece that also unlocks view -> partial rendering).
  it "example5" do
    name = "models/example5"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example5.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # Branch-sensitive flow-extraction gap ("peça (a)"): `run` establishes
  # `Foo.name`, then calls `Bar#greet` from the `else` branch of an `if/else`.
  # The fork's flow extractor walks only the `then` clause, so the else-branch
  # call is never visited and `greet` never gets the entry fact — its read is a
  # baselined error until the extractor descends into every branch. Same shape
  # as `render :new` in the `else` of `if @post.save` (rbs_infer#104).
  it "example6" do
    name = "models/example6"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example6.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # Argument-sensitive-facts gap ("peça (3)"): a shared `Dispatcher#show(which)`
  # is called with `:name` where `Foo.name` is established and with `:age` where
  # `Age.value` is established. `show`'s entry facts are the meet over both
  # sites, so both facts drop and both `case` branches error. Closing it needs
  # entry facts partitioned by the literal argument — what a single shared
  # `render`/dispatcher needs to stay precise instead of the whole-app meet.
  it "example7" do
    name = "models/example7"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example7.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # IVAR-ARGUMENT RESOLUTION (unblocks felixefelip/rbs_infer#109).
  # `Example11::Partial#initialize` infers `(post: Example11::Post)` from a call
  # site that passes `@post`, whose type `Example11::View`'s generated RBS
  # declares one class above.
  #
  # Guards two things that were both wrong: an ivar assigned from a PARAMETER is
  # now resolvable at a call site (the syntactic collector only recorded
  # `@x = Foo.new`), and it resolves against the LEXICALLY ENCLOSING class — here
  # `Example11::View`, not the file's top-level `Example11`, which declares no
  # `@post`.
  #
  # Not baselined in steep: `untyped` absorbs every call, so this never errored
  # there. The generated RBS is the only place it shows.
  it "example11" do
    name = "models/example11"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example11.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # IVAR partitions by literal argument (felixefelip/steep#91). `run_name` and
  # `run_age` each establish a DIFFERENT ivar before dispatching, so the
  # whole-method meet proves neither and only the per-literal partition keeps each
  # branch readable. The return type is the give-away: it resolves rather than
  # collapsing to `untyped`, which is what the branch reads failing would produce.
  it "example8" do
    name = "models/example8"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example8.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # `if`/`elsif` consumption of the same partitions (felixefelip/steep#90).
  # Byte-for-byte example7's dispatcher with `case/when` swapped for
  # `if <param> == <literal>`, which isolates the consumer to that one variable.
  it "example9" do
    name = "models/example9"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example9.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # CONST-WRITE RHS (felixefelip/steep#131). `Const.attr = <rhs>` classifies as a
  # write and the RHS is walked for calls first, so a callee reached only from
  # there — `Bar.new.greet` — still receives the facts established above it. What
  # the snapshot pins is the whole chain that follows: `greet` types as `String`
  # rather than erroring, so the write carries a `String` and `run` returns one.
  it "example10" do
    name = "models/example10"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example10.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # SECOND-HOP argument facts (felixefelip/steep#95). example8 with one hop
  # inserted between the establishing write and the dispatch; the fix seeds each
  # flow with its owner's entry facts so the fact survives the hop.
  it "example12" do
    name = "models/example12"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example12.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # Halting-guard grammar (felixefelip/steep#105). What the fixture DEMONSTRATES is
  # a steep behavior, pinned by spec/expectations/steep_baseline.txt; this snapshot
  # pins the premise instead. Every gap there shows up as a nil-deref error, which
  # only happens while `Example13Registry.user` is nilable — if inference ever made
  # that reader non-nil the ten baseline entries would vanish and read as ten gaps
  # closed. Here the nilability is explicit, so the two failures can't be confused.
  it "example13" do
    name = "models/example13"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example13.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # Example18 with the one change that keeps the real Rails chain open: the halt
  # lands on an object passed as an ARGUMENT (felixefelip/steep#126). What it
  # pins here is that the block half still works across that same boundary —
  # `fetch_token` keeps its required, `String`-shaped block — so a reader can
  # see that what fails is the halt, not the block.
  it "example19" do
    name = "models/example19"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example19.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # Example19 with the one thing left between here and the real chain: the call
  # carrying the block sits two conditionals deep, and the inner alternative is
  # the halt — Fizzy's `authenticate_by_bearer_token`. The rule that turns "the
  # block established X" into a fact about the method reads the method's VALUE
  # and unwraps a single one-armed `if`, so it sees nothing here. What the
  # snapshot pins is that everything else still holds: the block keeps its
  # required, `String`-shaped signature, so a reader can tell the nesting is
  # what fails.
  # felixefelip/rbs_infer#168. A parameter typed as the RECEIVER of the
  # expression assigned to it: `Registry.holder = ticket.holder` typed `holder=`
  # as taking a `Ticket?`, because the caller-side map was keyed by `line:column`
  # and a receiver starts where its call does. Fizzy's `Current#identity=` is the
  # same shape, and from there `Current.identity` was a `Session` for the whole
  # app. Keyed by the whole range the receiver stops answering, and with
  # `resolve_all` no longer recording `untyped` over an RBS answer the structural
  # chain fills the slot: `Example21::Holder`, what the source says.
  it "example21" do
    name = "models/example21"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example21.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # A nested module beside a nested class, in a body that declares nothing else.
  # `TargetDiscovery` dropped `Example22` as a pure namespace, and with it the
  # only block `Foo` is ever written into — the file emitted `Example22::Bar`
  # alone, so `Bar.bazingado`'s `super` had no `extend`ed module to reach.
  # Neither half shows it on its own: drop `Bar` and nothing in the file is a
  # target, so the single-target path lands on `Example22` anyway.
  it "example22" do
    name = "models/example22"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example22.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # The same shape with the nested module reached by `extend` from a nested
  # MODULE as well as from a nested class, which is what `MixinIndex#extenders_of`
  # answers and what makes `bazinga`'s parameter a real type instead of `untyped`.
  # It also pins the formatting of a nested module — the blank between siblings and
  # between a module's mixins and its methods, which nothing else in the suite covers
  # because every other nested module is a single group.
  #
  # And it pins the two-homonyms-in-one-target case (felixefelip/rbs_infer#215):
  # `Foo#bazingado` and `Baz.bazingado` are two methods of one name inside one emitted
  # block, the call site reaches the singleton, and only the singleton's line moves.
  it "example23" do
    name = "models/example23"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example23.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # The same shape in a second namespace, with the same method names. The
  # invoker-self narrowing gathers call sites by NAME across the corpus, so each of these
  # two files shows up in the other's observations; read as unplaceable callers, they
  # blanked each other's narrowing (felixefelip/rbs_infer#227). Both snapshots are pinned
  # so the poisoning cannot come back from either side.
  it "example24" do
    name = "models/example24"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example24.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  it "example25" do
    name = "models/example25"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example25.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # The two paths crossed: `bazinga` pairs a different `module_included` with a different
  # `self` at each of its two call sites, and its receiver's branches reach two different
  # methods. Read one parameter at a time the pairing is lost and `BazOther.bazingado`
  # gets a `base_foo` its own body cannot call (felixefelip/rbs_infer#231).
  it "example26" do
    name = "models/example26"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example26.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # `bazingado` stores its block and `bazinga` later replays it through
  # `class_eval`. The stored proc may be nil, but a bare `^() -> Symbol?` makes
  # the PROC'S RETURN optional instead of the proc itself. This snapshot pins
  # the parens required for `(^() -> Symbol)?` (felixefelip/rbs_infer#237), as
  # well as the replay target: `greet` belongs to Bar rather than Baz (#238).
  it "example28" do
    name = "models/example28"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example28.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # The same replay TWICE in one file: `Baz` stores a block replayed onto `Bar`,
  # `BazOther` stores another replayed onto `BarOther`. One `bazingado` name, two
  # blocks, two targets — which is what the `blocks` sidecar could not express
  # until its entries carried the opener's line (felixefelip/steep#145). Before
  # that, the file had to be declined whole and each block was checked against
  # its lexical module, where `age`/`name` do not exist.
  #
  # Each block's body reaches its OWN target's methods (`age` on Bar, `name` on
  # BarOther), so this pins that the two replays never cross.
  it "example29" do
    name = "models/example29"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example29.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # `self.class.class_eval` inside an instance method: `self` is an instance of
  # the enclosing class, so the receiver IS that class, statically. The methods
  # it defines belong to `Foo` and the snapshot says so — before
  # felixefelip/rbs_infer#244 they belonged to nothing and `call_age` was
  # `untyped`.
  #
  # What the snapshot does NOT say is WHEN they exist. `call_age` reads `age`
  # before calling `build_age`, which is a real NoMethodError, and declaring
  # `age` on `Foo` is what makes the checker stop reporting it — see #245.
  it "example30" do
    name = "models/example30"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example30.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # `ActiveSupport::Concern`'s own direction, which example29 is the mirror of:
  # `bazingado(base = nil, &block)` keeps the block when handed no base and
  # replays it with `base.class_eval(&@_bazingado_block)` when handed one, so
  # `self` is the module that STORED the block and the target arrives as a
  # parameter. `Bar` reaches it through a forward, `bazinga(Baz)` →
  # `Baz.bazingado(self)`, because in this direction the target cannot be the
  # receiver (felixefelip/rbs_infer#247).
  #
  # Two things the snapshot pins:
  #
  # - `age` lands on `Bar`, not on `Baz` where it is lexically written. No
  #   `attr_reader` anywhere in the fixture — the ivar is the whole join, which
  #   is what the expander had to learn.
  # - the stored proc keeps `[self: singleton(Example32::Bar)]` on both the
  #   block clause and the returned type. Those two used to alternate, and a
  #   file whose types alternate never converges (#246).
  it "example32" do
    name = "models/example32"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example32.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  it "example20" do
    name = "models/example20"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example20.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # Blocks, whose signature is decided by the body rather than the parameter
  # list: required or not (#147), the parameter types read off the sites that
  # use it (#148), and — for a body that only forwards — the callee's own
  # requirement (#149). The three readings sit side by side in one class
  # precisely because a fix for any of them can break the others.
  # The authentication chain with the establishment inside a BLOCK — the gap
  # felixefelip/rbs_infer#144 is about, and the fixture stage 3 will be built
  # against. What it pins here is the premise: the framework pair carries a
  # required, `String`-shaped block, and `Registry.user` is nilable, so the
  # deref in `show` is a type error for ONE reason. The facts themselves live in
  # `.steep_postconditions.yml`, and the error in the steep baseline.
  it "example18" do
    name = "models/example18"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example18.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  it "example17" do
    name = "models/example17"
    rbs = RbsInfer::Analyzer.new(
      target_file: "app/models/example17.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # The RBS the analyzer derives FROM the runtime pseudo-code, snapshotted next to
  # the pseudo-code itself. The two together localize a regression: the `.rb`
  # changed => generator bug; identical `.rb` with a different `.rbs` => inference
  # pipeline bug.
  #
  # These are the whole point of the view reformulation — the view's ivars and the
  # partial's locals are DERIVED from the render call sites rather than computed by
  # a generator, so a drift in the chain
  # `action -> view ivar -> partial local` shows up here first.
  #
  # `source_files` has to span `app/` AND `sig/`, matching how the CLI is invoked
  # (`rbs_infer app/ sig/`): the call sites that type a view live in the controller
  # runtime under `sig/`, not in `app/`. The `.erb` glob matters for the same reason —
  # a view's own `render partial:` call site lives in the TEMPLATE, so without it the
  # snapshot showed `render: (?untyped target, ...)` and was blind to the second half
  # of the very chain it exists to guard.
  describe "runtime pseudo-code RBS" do
    let(:source_files) { Dir["app/**/*.rb"] + Dir["app/**/*.erb"] + Dir["sig/**/*.rb"] }

    def assert_runtime_rbs(dir)
      pseudo_code = Dir["sig/generated/#{dir}/**/*.rb"].sort
      expect(pseudo_code).not_to be_empty, "no pseudo-code found under sig/generated/#{dir}"

      aggregate_failures do
        pseudo_code.each do |path|
          relative = path.sub("sig/generated/#{dir}/", "").sub(/\.rb\z/, "")
          rbs = RbsInfer::Analyzer.new(target_file: path, source_files: source_files).generate_rbs

          expectation = expectations_dir.join("#{dir}/#{relative}.rbs")
          if ENV["UPDATE_EXPECTATIONS"]
            expectation.dirname.mkpath
            expectation.write(rbs)
          end

          expect(rbs.chomp).to eq(expectation.read.chomp), "#{dir}/#{relative}"
        end
      end
    end

    it "controller runtime" do
      assert_runtime_rbs("steep_controller_runtime")
    end

    # The transcription's own pseudo-code, which nothing else compared with a
    # fresh generation: `assert_runtime_rbs` derives the `.rbs` FROM the
    # checked-in `.rb`, so a stale body yields a consistent, stale signature and
    # the suite stays green. The Devise generator has had this guard all along
    # (felixefelip/rbs_infer#160).
    it "emits the transcription checked into the dummy" do
      # Inside the example, not at the top: the seeds are reflected off real
      # constants, so the framework has to be loaded — and loading it from a
      # file's top level is what made `transcribe_framework:` a parameter rather
      # than a detection in the first place (felixefelip/rbs_infer#146).
      require "action_controller"
      require "rbs_infer/extensions/rails/controllers/framework_source_transcriber"

      files = RbsInfer::Extensions::Rails::Controllers::FrameworkSourceTranscriber.new.build
      expect(files).not_to be_empty

      aggregate_failures do
        files.each do |file|
          checked_in = Pathname.new("sig/generated/steep_controller_runtime").join(file[:filename])
          expect(file[:source]).to eq(checked_in.read),
                                   "#{checked_in} is stale — re-run `rake rbs_infer:controller_runtime:all`"
        end
      end
    end

    it "view runtime" do
      assert_runtime_rbs("steep_actionview_runtime")
    end

    it "ActiveRecord runtime" do
      assert_runtime_rbs("steep_ar_runtime")
    end

    # The transcription itself, which declares NO method: gem_rbs_collection
    # already writes the macro's signature, and it is that signature's `Symbol`
    # that keeps a call site's `:content` a literal — the one thing the fold of
    # the heredoc depends on. All this file contributes is the `extend`.
    it "ActionText runtime" do
      assert_runtime_rbs("steep_actiontext_runtime")
    end

    it "ActiveSupport runtime" do
      assert_runtime_rbs("steep_activesupport_runtime")
    end

    # What each `class_eval` of a string defines, as the checked Ruby
    # `Project::StringEvalSources` writes from `.steep_string_evals.yml`: the
    # methods `delegate`, `has_rich_text` and the examples' own macros define.
    # Their RBS lives here, not in the model's, because this file is where the
    # methods are written down — and where `steep check` reads their bodies.
    it "string evals" do
      assert_runtime_rbs("steep_string_evals")
    end

    # The files themselves, against a fresh render of the checked-in sidecar:
    # `assert_runtime_rbs` derives the RBS from the `.rb` on disk, so a stale
    # file would yield a consistent, stale signature.
    it "writes the string evals checked into the dummy" do
      rendered = RbsInfer::Project::StringEvalSources.render(
        base_dir: Dir.pwd, sidecar: RbsInfer::Project::StringEvalSidecar.load(Dir.pwd)
      )
      on_disk = Dir["#{RbsInfer::Project::StringEvalSources::SIDECAR_DIR}/**/*.rb"].to_h do |path|
        [path.delete_prefix("#{RbsInfer::Project::StringEvalSources::SIDECAR_DIR}/"), File.read(path)]
      end

      expect(rendered).to eq(on_disk)
    end

    # The Devise helpers' RBS is now INFERRED from their pseudo-code — this snapshot is
    # where `current_account: () -> (Account & Account::Validated)?` shows up without the
    # generator ever having written a type.
    it "Devise runtime" do
      assert_runtime_rbs("steep_devise_runtime")
    end

    # The only runtime sidecar that had no snapshot, and the one that most needed
    # it: `Current`'s attributes are typed entirely from call sites in other
    # files, so its RBS moves whenever that inference moves. Two things went
    # unseen for want of this — a `-> nil` on `self.with` that was the previous
    # generation's own output feeding itself (felixefelip/rbs_infer#156), and an
    # `author_name: String?` that no source could justify. Both would have read
    # as a diff here.
    it "Current runtime" do
      assert_runtime_rbs("steep_current_runtime")
    end
  end

  # Class-instance variables (felixefelip/rbs_infer#86). A `@x` written in a
  # singleton method (`def self.x`, `class << self`) or directly in the class
  # body is a class-instance variable — RBS declares it `self.@x`, a slot
  # distinct from the instance `@x`. What this pins down:
  #
  # - `@instance_ivar` (written in `initialize`) stays `@instance_ivar: String`.
  # - `@singleton_ivar` (`def self.build`) and `@label` (`class << self`) become
  #   `self.@...: String?` — nilable, since no class-body write initializes them.
  # - `@config` is written both in the class body (`@config = "default"`) and in
  #   `def self.configure`; the class-body write is the definite initialization a
  #   class-instance variable can have, so it's `self.@config: String` (non-nil)
  #   and does NOT also leak out as an instance `@config`.
  it "class-instance variables are emitted as self.@x, not instance ivars" do
    name = "models/singleton_ivar_probe"
    rbs = RbsInfer::Analyzer.new(
      target_class: "SingletonIvarProbe",
      target_file: "app/models/singleton_ivar_probe.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # Multi-target file (felixefelip/rbs_infer#38): no target_class is
  # passed, so the analyzer discovers and emits every type the file
  # reopens — the `on_load` blocks (expanded to `ActiveStorage::Blob` /
  # `Attachment`), the `to_prepare` module, and the four
  # `Receiver.include ActiveStorage::Authorize` controllers.
  it "multi-target rails_ext file matches expected RBS" do
    name = "lib/rails_ext/active_storage_authorization"
    rbs = RbsInfer::Analyzer.new(
      target_file: "#{name}.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
  end

  # Reopening a generic core class via `Receiver.include` must repeat its
  # exact type parameters, or RBS rejects the file with
  # GenericParameterMismatchError (felixefelip/rbs_infer#38).
  it "generic-class reopen carries the class's type parameters" do
    require "tmpdir"
    name = "lib/rails_ext/array_conversions"
    rbs = RbsInfer::Analyzer.new(
      target_file: "#{name}.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
    expect(rbs).to include("class Array[unchecked out Elem]")

    # The reopen must load cleanly alongside core RBS (the original crash
    # was a GenericParameterMismatchError raised while building ::Array).
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "gen.rbs"), rbs)
      loader = RBS::EnvironmentLoader.new
      loader.add(path: Pathname(dir))
      env = RBS::Environment.from_loader(loader).resolve_type_names
      defn = RBS::DefinitionBuilder.new(env: env)
                                   .build_instance(RBS::TypeName.parse("::Array").absolute!)
      expect(defn.methods).to have_key(:to_choice_sentence)
    end
  end

  # `Receiver.include` and an `included do` that defines a method, crossed
  # (felixefelip/rbs_infer#340). The dummy had each half on its own — the
  # replay reads a class-body `include`, the reopen reads a constant receiver —
  # and their crossing resolved nothing: the two reopens carried the `include`
  # and the concern came out empty, so `prepend_order` was declared nowhere.
  #
  # Both hosts, because the fizzy file this copies applies the concern twice and
  # a fix that reads only the first call site would still pass with one.
  it "a concern applied by `Receiver.include` carries its `included do` methods" do
    name = "lib/rails_ext/relation_prepend_order"
    rbs = RbsInfer::Analyzer.new(
      target_file: "#{name}.rb",
      source_files: source_files
    ).generate_rbs

    if ENV["UPDATE_EXPECTATIONS"]
      path = expectations_dir.join("#{name}.rbs")
      path.dirname.mkpath
      path.write(rbs)
    end

    expect(rbs.chomp).to eq(expected_rbs(name).chomp)
    # Once per host, and with the body still attached: a replay that lands the
    # method but loses what it returns would keep the first count and drop the
    # second.
    expect(rbs.scan("def prepend_order:").size).to eq(2)
    expect(rbs.scan('def prepend_order_marker: () -> "prepend_order"').size).to eq(2)
  end

  it "PostsController matches expected RBS" do
    assert_snapshot("controllers/posts_controller", target_class: "PostsController",
                                                    target_file: "app/controllers/posts_controller.rb")
  end

  it "UsersController matches expected RBS" do
    assert_snapshot("controllers/users_controller", target_class: "UsersController",
                                                    target_file: "app/controllers/users_controller.rb")
  end

  it "Users::AvatarsController matches expected RBS" do
    assert_snapshot("controllers/users/avatars_controller", target_class: "Users::AvatarsController",
                                                            target_file: "app/controllers/users/avatars_controller.rb")
  end

  # The Devise consumer. `@account = current_account` gets its type from the generated
  # `DeviseScopedHelpers` — nothing in the source names `Account` — so this snapshot is
  # what would catch the scoped helpers silently reverting to `untyped`.
  it "DashboardController matches expected RBS" do
    assert_snapshot("controllers/dashboard_controller", target_class: "DashboardController",
                                                        target_file: "app/controllers/dashboard_controller.rb")
  end

  it "AvatarUploader matches expected RBS" do
    assert_snapshot("uploaders/avatar_uploader", target_class: "AvatarUploader",
                                                 target_file: "app/uploaders/avatar_uploader.rb")
  end

  describe "CarrierWave mount_uploader generator" do
    require "rbs_infer/extensions/carrierwave/generator"
    require "tmpdir"
    require "fileutils"

    it "rewrites User accessors and strips conflicting rbs_rails column defs" do
      Dir.mktmpdir do |tmpdir|
        rbs_rails_copy = File.join(tmpdir, "rbs_rails")
        FileUtils.cp_r("sig/rbs_rails", rbs_rails_copy)

        generator = RbsInfer::Extensions::CarrierWave::Generator.new(
          app_dir: Dir.pwd,
          app_paths: RbsInfer::Extensions::Rails::AppPaths.conventional(Dir.pwd),
          output_dir: tmpdir,
          rbs_rails_dir: rbs_rails_copy
        )
        generator.generate_all

        rbs = File.read(File.join(tmpdir, "app/models/user.rbs"))

        if ENV["UPDATE_EXPECTATIONS"]
          path = expectations_dir.join("carrierwave/user.rbs")
          FileUtils.mkdir_p(path.dirname)
          path.write(rbs)
        end

        expect(rbs.chomp).to eq(expected_rbs("carrierwave/user").chomp)

        stripped = File.read(File.join(rbs_rails_copy, "app/models/user.rbs"))
        expect(stripped).not_to match(/^\s+def avatar:/)
        expect(stripped).not_to match(/^\s+def avatar=:/)
        expect(stripped).not_to match(/^\s+def avatar\?:/)
        expect(stripped).to match(/^\s+def avatar_changed\?:/)
        expect(stripped).to match(/^\s+def avatar_before_type_cast:/)
      end
    end

    it "skips models without mount_uploader" do
      Dir.mktmpdir do |tmpdir|
        rbs_rails_copy = File.join(tmpdir, "rbs_rails")
        FileUtils.cp_r("sig/rbs_rails", rbs_rails_copy)

        generator = RbsInfer::Extensions::CarrierWave::Generator.new(
          app_dir: Dir.pwd,
          app_paths: RbsInfer::Extensions::Rails::AppPaths.conventional(Dir.pwd),
          output_dir: tmpdir,
          rbs_rails_dir: rbs_rails_copy
        )
        generator.generate_all

        expect(File.exist?(File.join(tmpdir, "app/models/post.rbs"))).to be false
        expect(File.exist?(File.join(tmpdir, "app/models/comment.rbs"))).to be false
      end
    end
  end

  describe "Devise scoped helpers generator" do
    require "rbs_infer/extensions/devise/generator"
    require "tmpdir"

    # The unit specs drive this generator with synthetic fixtures. Here it runs against the
    # real dummy, so what it reads is the actual `devise_for :accounts` in config/routes.rb.
    # The emitted pseudo-code is snapshotted as the dummy's own file (it IS the checked-in
    # sig/generated/steep_devise_runtime/), which is also what `steep check` consumes.
    it "emits the pseudo-code checked into the dummy" do
      Dir.mktmpdir do |tmpdir|
        generator = RbsInfer::Extensions::Devise::Generator.new(
          app_dir: Dir.pwd,
          app_paths: RbsInfer::Extensions::Rails::AppPaths.conventional(Dir.pwd),
          output_dir: tmpdir
        )
        scopes = generator.generate_all

        expect(scopes).to eq([{ scope: "account", class_name: "Account" }])

        source = File.read(File.join(tmpdir, RbsInfer::Extensions::Devise::Generator::FILENAME))
        checked_in = Pathname.new(RbsInfer::Extensions::Devise::Generator::SIDECAR_DIR)
                             .join(RbsInfer::Extensions::Devise::Generator::FILENAME)

        expect(source).to eq(checked_in.read),
                          "sig/generated/steep_devise_runtime/ is stale — re-run `rake rbs_infer:devise:all`"
      end
    end

    # The whole chain, with nothing pre-derived anywhere in it.
    # `DashboardController#set_current_account` writes `Current.account = current_account`
    # under the Devise guard, and every link is now inferred:
    #
    #   1. `current_account` resolves from DashboardController — the helpers are included
    #      into ActionController::Base by the Devise sidecar, a reopening the resolver
    #      unions (felixefelip/rbs_infer#124);
    #   2. the attribute is typed from that call site, so `Current.account=` establishes
    #      the const;
    #   3. `set_current_account` cannot halt, so it establishes `Current.account`
    #      unconditionally (felixefelip/steep#100) and the fact reaches the action AND the
    #      view it renders.
    #
    # Link 3 is what `Rails::CurrentAttributesCallbacksGenerator` used to assert by hand,
    # and #125 removed it to leave the gap in the steep baseline. That entry is gone now,
    # which is what makes this the regression guard for all three at once.
    #
    # Asserted on the FACTS, not on `steep check` being clean: while the attribute was
    # still `untyped` the same read type-checked vacuously, and that read a clean run as
    # proof once already.
    it "carries a populated Current from the handler into the action and its view" do
      current_rbs = Pathname.new("sig/rbs_infer/sig/generated/steep_current_runtime/current.rbs").read
      postconditions = YAML.safe_load(Pathname.new("sig/generated/.steep_postconditions.yml").read)
      account_type = "(::Account & ::Account::Validated)"

      # Links 1 + 2.
      expect(current_rbs).to include("def self.account: () -> (Account & Account::Validated)?")
      expect(postconditions["postconditions"]).to include(
        a_hash_including("class" => "Current", "method" => "account=",
                         "unconditional" => a_hash_including(
                           "establishes_consts" => { "account" => account_type }
                         ))
      )

      # Link 3: the handler establishes it, with no gate to key it on...
      expect(postconditions["postconditions"]).to include(
        a_hash_including("class" => "DashboardController", "method" => "set_current_account",
                         "unconditional" => { "consts" => { "Current.account" => account_type } })
      )

      # ...and it lands at the action, at the render dispatch, and in the template body —
      # the last one being why `Current.account.label` in dashboard/show.html.erb needs no
      # nil check.
      carriers = (postconditions["method_entry_facts"] || [])
                 .select { |e| (e["consts"] || {})["Current.account"] == account_type }
                 .map { |e| "#{e["class"]}##{e["method"]}" }
      expect(carriers).to include("DashboardController#show", "DashboardController#render",
                                  "ERBDashboardShow#__rbs_infer__body")
    end
  end

  it "PostPublisher service matches expected RBS" do
    assert_snapshot("services/post_publisher", target_class: "PostPublisher",
                                               target_file: "app/services/post_publisher.rb")
  end

  it "ProfileFormatter service matches expected RBS" do
    assert_snapshot("services/profile_formatter", target_class: "ProfileFormatter",
                                                  target_file: "app/services/profile_formatter.rb")
  end

  # felixefelip/rbs_infer#175. Constructed only from inside a concern, with
  # `self` — so the parameter is whoever includes the module, which needs the
  # mixin graph. Two of the paths that walk caller files were not given it and
  # answered `untyped`, and those are the ones that decide an `initialize`
  # parameter. Fizzy's `Card::ActivitySpike::Detector.new(self)` is this shape.
  it "WidgetAuditor takes the includer's type from a concern's `self`" do
    assert_snapshot("services/widget_auditor", target_class: "WidgetAuditor",
                                               target_file: "app/services/widget_auditor.rb")
  end

  # felixefelip/rbs_infer#183. `initialize` assigns every ivar on one line
  # (`@user, @post, @expanded = user, post, expanded`), which Prism shapes as a
  # `MultiWriteNode` — the ivar → param link, and the definite-initialization
  # rule behind it, both have to read that shape or the attrs come out
  # `untyped`/`T?` while the params are fully typed. Fizzy's `User::Filtering`.
  it "PostFiltering types attrs assigned by a single multiple assignment" do
    assert_snapshot("services/post_filtering", target_class: "PostFiltering",
                                               target_file: "app/services/post_filtering.rb")
  end

  it "ApplicationJob base class matches expected RBS" do
    assert_snapshot("jobs/application_job", target_class: "ApplicationJob", target_file: "app/jobs/application_job.rb")
  end

  it "ProfileFormatterJob matches expected RBS" do
    assert_snapshot("jobs/profile_formatter_job", target_class: "ProfileFormatterJob",
                                                  target_file: "app/jobs/profile_formatter_job.rb")
  end

  # `PostsController#publish` enqueues this job with a `Post` and a `String`, and
  # the ActiveJob sidecar's forward now carries both all the way to `perform` —
  # the receiver of `AuthorDigestJob.perform_later(...)` says which job's
  # handler the arguments belong to (felixefelip/rbs_infer#331).
  it "AuthorDigestJob infers the arguments its perform_later site states" do
    assert_snapshot("jobs/author_digest_job", target_class: "AuthorDigestJob",
                                              target_file: "app/jobs/author_digest_job.rb")
  end

  # The second enqueue site, from another controller, with arguments sharing
  # nothing with the first job's. The base's `*args` still shows the union of
  # both — it genuinely receives both — but each job now takes only its own,
  # which is what a receiver filter too loose would break.
  it "AvatarThumbnailJob infers its own, without taking the other job's" do
    assert_snapshot("jobs/avatar_thumbnail_job", target_class: "AvatarThumbnailJob",
                                                 target_file: "app/jobs/avatar_thumbnail_job.rb")
  end

  it "EmailNotifier service matches expected RBS" do
    assert_snapshot("services/email_notifier", target_class: "EmailNotifier",
                                               target_file: "app/services/email_notifier.rb")
  end

  it "TagDestroy service matches expected RBS" do
    assert_snapshot("services/tag_destroy", target_class: "TagDestroy", target_file: "app/services/tag_destroy.rb")
  end

  it "ParseXml service matches expected RBS" do
    assert_snapshot("services/parse_xml", target_class: "ParseXml", target_file: "app/services/parse_xml.rb")
  end

  # felixefelip/rbs_infer#64: `action` is called with `String` (intra-class)
  # and `Symbol` (via EventReporter), so it should infer `(String | Symbol)`.
  it "EventTracker service unions param types across call-sites" do
    assert_snapshot("services/event_tracker", target_class: "EventTracker",
                                              target_file: "app/services/event_tracker.rb")
  end

  # felixefelip/rbs_infer#64: `track_event` (in a concern) is called *bare*
  # from the host's sibling concerns (Widget::Publishable/Closeable, which
  # don't name Eventable), with `String` and `Symbol` → `action: (String | Symbol)`.
  it "Eventable concern unions bare-call param types from sibling concerns" do
    assert_snapshot("models/eventable", target_class: "Eventable", target_file: "app/models/eventable.rb")
  end

  it "Post::Taggable concern matches expected RBS" do
    assert_snapshot("models/post/taggable", target_class: "Post::Taggable", target_file: "app/models/post/taggable.rb")
  end

  it "Post::Notifiable concern matches expected RBS" do
    assert_snapshot("models/post/notifiable", target_class: "Post::Notifiable",
                                              target_file: "app/models/post/notifiable.rb")
  end

  it "User::Recoverable concern matches expected RBS" do
    assert_snapshot("models/user/recoverable", target_class: "User::Recoverable",
                                               target_file: "app/models/user/recoverable.rb")
  end

  # felixefelip/rbs_infer#139. `has_many :notifications` is declared ONLY in this
  # concern's `included do`, so every method below derefs an association the
  # AR-runtime generator can emit only by reading the concern and attributing it
  # to `User`. Before the fix the getter did not exist and all four came out
  # `untyped`; the snapshot is where that regression would resurface.
  it "User::Notifiable concern (has_many from a concern) matches expected RBS" do
    assert_snapshot("models/user/notifiable", target_class: "User::Notifiable",
                                              target_file: "app/models/user/notifiable.rb")
  end

  it "User::Displayable concern matches expected RBS" do
    assert_snapshot("models/user/displayable", target_class: "User::Displayable",
                                               target_file: "app/models/user/displayable.rb")
  end

  it "Test::Filtrable concern matches expected RBS" do
    assert_snapshot("models/concerns/test/filtrable", target_class: "Test::Filtrable",
                                                      target_file: "app/models/concerns/test/filtrable.rb")
  end

  it "FilterConfiguration controller concern matches expected RBS" do
    assert_snapshot("controllers/concerns/filter_configuration", target_class: "FilterConfiguration",
                                                                 target_file: "app/controllers/concerns/filter_configuration.rb")
  end

  it "ApplicationHelper matches expected RBS" do
    assert_snapshot("helpers/application_helper", target_class: "ApplicationHelper",
                                                  target_file: "app/helpers/application_helper.rb")
  end

  it "PostsHelper matches expected RBS" do
    assert_snapshot("helpers/posts_helper", target_class: "PostsHelper", target_file: "app/helpers/posts_helper.rb")
  end

  # Regression for the ivar-vs-local name collision, combined with the `?` outer-unwrap in `extract_element_type`. The
  # `post_index_marker` helper is called ONLY from `posts/index.html.erb`
  # inside `@posts.each |post|`, so its parameter must come from the
  # block-element resolution (`Post::ActiveRecord_Relation?` →
  # `Post & Post::Validated`), not from the controller's `@post` ivar
  # (which has a wide nilable union and would pollute the local lookup
  # without the namespace separation).
  it "narrows helper param via block-param resolution (ivar/local name-collision regression)" do
    rbs = generate_rbs(
      target_class: "PostsHelper",
      target_file: "app/helpers/posts_helper.rb"
    )

    expect(rbs).to include("def post_index_marker: ((Post & Post::Validated) post)")
  end

  it "ApplicationController rails_custom matches expected RBS" do
    require "rbs_infer/extensions/rails/custom_generator"
    require "tmpdir"
    Dir.mktmpdir do |tmpdir|
      generator = RbsInfer::Extensions::Rails::CustomGenerator.new(
        output_dir: tmpdir,
        app_dir: Dir.pwd,
        app_paths: RbsInfer::Extensions::Rails::AppPaths.conventional(Dir.pwd),
        source_files: source_files
      )
      generator.generate_all
      rbs = File.read(File.join(tmpdir, "application_controller.rbs"))

      if ENV["UPDATE_EXPECTATIONS"]
        expectations_dir.join("controllers/application_controller.rbs").write(rbs)
      end

      expect(rbs.chomp).to eq(expected_rbs("controllers/application_controller").chomp)
    end
  end

  it "ActionViewContext rails_custom matches expected RBS" do
    require "rbs_infer/extensions/rails/custom_generator"
    require "tmpdir"
    Dir.mktmpdir do |tmpdir|
      generator = RbsInfer::Extensions::Rails::CustomGenerator.new(
        output_dir: tmpdir,
        app_dir: Dir.pwd,
        app_paths: RbsInfer::Extensions::Rails::AppPaths.conventional(Dir.pwd),
        source_files: source_files
      )
      generator.generate_all
      rbs = File.read(File.join(tmpdir, "action_view_context.rbs"))

      if ENV["UPDATE_EXPECTATIONS"]
        expectations_dir.join("rails_custom_action_view_context.rbs").write(rbs)
      end

      expect(rbs.chomp).to eq(expected_rbs("rails_custom_action_view_context").chomp)
    end
  end
end
