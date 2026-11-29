# frozen_string_literal: true

require "spec_helper"
require "rbs_infer"

RSpec.describe RbsInfer::Project::SelfTypeAnnotators do
  # A fake annotator that records the source it was asked to inspect and emits
  # a fixed entry, so we can assert detection-source vs injection-target without
  # depending on a real Rails extension.
  def fake_annotator(entries:, seen:)
    Module.new do
      define_singleton_method(:self_type_entries) do |path:, module_name:, source:|
        seen << { path: path, module_name: module_name, source: source }
        entries
      end
    end
  end

  around do |example|
    saved = described_class.annotators
    saved.each { |a| described_class.unregister(a) }
    example.run
    described_class.annotators.each { |a| described_class.unregister(a) }
    saved.each { |a| described_class.register(a) }
  end

  let(:target_source) { "module Foo\n  module Bar\n  end\nend\n" }
  let(:original_source) { "module Foo\n  bar do\n  end\nend\n" }

  describe ".register / .unregister" do
    it "is idempotent and reversible" do
      a = Module.new
      described_class.register(a)
      described_class.register(a)
      expect(described_class.annotators).to eq([a])

      described_class.unregister(a)
      expect(described_class.annotators).to eq([])
    end
  end

  describe ".apply" do
    it "injects each registered annotator's entry into the target source" do
      seen = []
      described_class.register(
        fake_annotator(seen: seen,
                       entries: [{ "anchor" => "Bar",
                                   "annotations" => ["# @type self: singleton(::Foo)"] }])
      )

      result = described_class.apply(
        target_source, detect_source: original_source, path: "app/models/foo.rb",
                       invoker_self_types: nil, module_name: "Foo"
      )

      expect(result).to include("# @type self: singleton(::Foo)")
    end

    it "detects from detect_source but injects into target_source" do
      seen = []
      described_class.register(fake_annotator(seen: seen, entries: []))

      described_class.apply(
        target_source, detect_source: original_source, path: "app/models/foo.rb",
                       invoker_self_types: nil, module_name: "Foo"
      )

      expect(seen.first[:source]).to eq(original_source)
      expect(seen.first[:module_name]).to eq("Foo")
    end

    it "returns the target source unchanged when no annotators are registered" do
      result = described_class.apply(
        target_source, detect_source: original_source, path: "x.rb", invoker_self_types: nil, module_name: "Foo"
      )
      expect(result).to eq(target_source)
    end

    it "asks for every module the detect source declares, the target first" do
      seen = []
      described_class.register(fake_annotator(seen: seen, entries: []))

      described_class.apply(
        target_source, detect_source: "module Foo\n  module Bar\n  end\nend\n", path: "x.rb",
                       invoker_self_types: nil, module_name: "Foo"
      )

      expect(seen.map { |call| call[:module_name] }).to eq(%w[Foo Foo::Bar])
    end

    it "places an entry's per-method self type on that method's signature line" do
      described_class.register(
        fake_annotator(seen: [], entries: [{ "anchor" => "Foo", "annotations" => ["# @type instance: Object"],
                                             "defs" => { "bar" => "singleton(::Baz)" } }])
      )

      result = described_class.apply(
        "module Foo\n  def bar\n  end\nend\n", detect_source: "module Foo\nend\n", path: "x.rb",
                                               invoker_self_types: nil, module_name: "Foo"
      )

      expect(result.lines[1]).to include("def bar").and include("# @type self: singleton(::Baz)")
    end

    it "is a no-op (and never calls annotators) when module_name is blank" do
      seen = []
      described_class.register(fake_annotator(seen: seen,
                                              entries: [{
                                                "anchor" => "Bar", "annotations" => ["# @type self: X"]
                                              }]))

      expect(described_class.apply(target_source, detect_source: original_source, path: "x.rb",
                                                  invoker_self_types: nil, module_name: nil)).to eq(target_source)
      expect(described_class.apply(target_source, detect_source: original_source, path: "x.rb",
                                                  invoker_self_types: nil, module_name: "")).to eq(target_source)
      expect(seen).to be_empty
    end
  end

  # The same entries `.apply` injects, read rather than injected: a file scanned
  # for call sites is parsed as it is on disk (felixefelip/rbs_infer#161).
  describe ".instance_type" do
    def entry(anchor, *annotations)
      { "anchor" => anchor, "annotations" => annotations }
    end

    # Parenthesized, unlike the annotation: `() -> A & B` is a syntax error and
    # `(A & B x) -> void` is not, so the type has to be usable in both.
    it "reads the instance annotation the module would have been given" do
      described_class.register(
        fake_annotator(seen: [], entries: [entry("Card::Entropic",
                                                 "# @type self: singleton(Card) & singleton(Card::Entropic)",
                                                 "# @type instance: Card & Card::Entropic")])
      )

      expect(described_class.instance_type(path: "app/models/card/entropic.rb", module_name: "Card::Entropic",
                                           source: ""))
        .to eq("(Card & Card::Entropic)")
    end

    # A file may declare more than one module, and each gets its own entry.
    it "matches on the anchor, so a sibling's answer cannot be borrowed" do
      described_class.register(
        fake_annotator(seen: [], entries: [entry("Other", "# @type instance: Card & Card::Other")])
      )

      expect(described_class.instance_type(path: "x.rb", module_name: "Card::Entropic", source: "")).to be_nil
    end

    it "is nil when no annotator covers the file" do
      expect(described_class.instance_type(path: "x.rb", module_name: "Card::Entropic", source: "")).to be_nil
    end

    it "is nil for an entry that carries no instance line" do
      described_class.register(
        fake_annotator(seen: [], entries: [entry("Card::Entropic", "# @type self: singleton(Card)")])
      )

      expect(described_class.instance_type(path: "x.rb", module_name: "Card::Entropic", source: "")).to be_nil
    end

    it "never calls annotators when module_name is blank" do
      seen = []
      described_class.register(fake_annotator(seen: seen, entries: [entry("Bar", "# @type instance: X")]))

      expect(described_class.instance_type(path: "x.rb", module_name: nil, source: "")).to be_nil
      expect(described_class.instance_type(path: "x.rb", module_name: "", source: "")).to be_nil
      expect(seen).to be_empty
    end
  end

  describe "default registrations" do
    it "registers the Rails self-type annotators at require time" do
      # Outside the around hook's teardown this is the real registration.
      expect(RbsInfer::Project::ModuleSelfTypeAnnotator).to respond_to(:self_type_entries)
    end
  end
end
