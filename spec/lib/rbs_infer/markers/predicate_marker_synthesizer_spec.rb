require "spec_helper"
require "rbs_infer"
require "steep/postconditions/marker_naming"

# Unit specs for the predicate-marker synthesizer. The input here is
# `SteepBridge::PostconditionEntries::Entry` values (hand-built, no
# live type-checker) so the rules are tested in isolation from
# Steep's source-walking machinery — that machinery is covered by
# Steep's own `PostconditionsInferrerTest`.
RSpec.describe RbsInfer::Markers::PredicateMarkerSynthesizer do
  Member = RbsInfer::Inference::Member
  Entry = RbsInfer::Signatures::SteepBridge::PostconditionEntries::Entry

  def member(kind:, name:)
    Member.new(kind: kind, name: name, signature: "#{name}: untyped", visibility: :public)
  end

  def entry(class_name:, method_name:, when_true_ivars: {}, when_true_methods: {}, singleton: false)
    Entry.new(class_name:, method_name: method_name.to_s, singleton:,
              when_true_ivars: when_true_ivars.transform_keys(&:to_s),
              when_true_methods: when_true_methods.transform_keys(&:to_s))
  end

  def string_type = "::String"

  it "emits a marker for a predicate whose when_true narrows an attr_reader ivar" do
    markers = described_class.synthesize(
      inferred_entries: [
        entry(
          class_name: "Venue",
          method_name: :confirmed?,
          when_true_ivars: { "@name": string_type }
        )
      ],
      target_class: "Venue",
      members: [member(kind: :attr_accessor, name: "name")]
    )

    expect(markers.size).to eq(1)
    expect(markers.first.marker_name).to eq("AfterConfirmed")
    expect(markers.first.overrides).to eq({ "name" => "::String" })
  end

  it "emits a marker for a predicate whose when_true narrows a sibling method" do
    # The concern shape: `def entropic?; entropy.present?; end`. There is no
    # ivar and no reader — the subject is a method, and the marker restates it
    # as a `def`, not as an `attr_reader` (which would also declare an `@window`
    # this class does not have).
    markers = described_class.synthesize(
      inferred_entries: [
        entry(
          class_name: "Source",
          method_name: :windowed?,
          when_true_methods: { window: string_type }
        )
      ],
      target_class: "Source",
      members: []
    )

    expect(markers.size).to eq(1)
    expect(markers.first.marker_name).to eq("AfterWindowed")
    expect(markers.first.overrides).to eq({})
    expect(markers.first.method_overrides).to eq({ "window" => "::String" })
  end

  it "carries both readings when a predicate narrows an ivar and a method at once" do
    markers = described_class.synthesize(
      inferred_entries: [
        entry(
          class_name: "Source",
          method_name: :both?,
          when_true_ivars: { "@cache": string_type },
          when_true_methods: { window: string_type }
        )
      ],
      target_class: "Source",
      members: [member(kind: :attr_reader, name: "cache")]
    )

    expect(markers.size).to eq(1)
    expect(markers.first.overrides).to eq({ "cache" => "::String" })
    expect(markers.first.method_overrides).to eq({ "window" => "::String" })
  end

  # No `members` filter for the method half: the inferrer read the type off the
  # BUILT definition, so a Rails column reader (`read_at`, from rbs_rails) is a
  # real method of the program even though it appears nowhere in the source file
  # this class is generated from.
  it "keeps a method slot the target file does not declare" do
    markers = described_class.synthesize(
      inferred_entries: [
        entry(
          class_name: "Notification",
          method_name: :read?,
          when_true_methods: { read_at: string_type }
        )
      ],
      target_class: "Notification",
      members: []
    )

    expect(markers.first.method_overrides).to eq({ "read_at" => "::String" })
  end

  it "skips ivars without a corresponding attr_reader/attr_accessor" do
    # `@internal_state` narrowed but no reader — the marker would be
    # unobservable from any caller, so skip.
    markers = described_class.synthesize(
      inferred_entries: [
        entry(
          class_name: "Venue",
          method_name: :ready?,
          when_true_ivars: { "@internal_state": string_type }
        )
      ],
      target_class: "Venue",
      members: []
    )

    expect(markers).to be_empty
  end

  it "ignores entries for other classes" do
    # The analyzer scopes per-file; we shouldn't accidentally emit a
    # marker for class B inside class A's RBS file.
    markers = described_class.synthesize(
      inferred_entries: [
        entry(
          class_name: "OtherClass",
          method_name: :confirmed?,
          when_true_ivars: { "@name": string_type }
        )
      ],
      target_class: "Venue",
      members: [member(kind: :attr_accessor, name: "name")]
    )

    expect(markers).to be_empty
  end

  it "ignores entries with no when_true narrowing" do
    # Setter-style entries are handled by `SetterMarkerSynthesizer`.
    # This synthesizer focuses on `when_true` narrowings; mixing
    # would double-emit markers for the same method.
    markers = described_class.synthesize(
      inferred_entries: [
        entry(
          class_name: "Venue",
          method_name: :set_default_name
        )
      ],
      target_class: "Venue",
      members: [member(kind: :attr_accessor, name: "name")]
    )

    expect(markers).to be_empty
  end

  it "skips singleton entries" do
    markers = described_class.synthesize(
      inferred_entries: [
        entry(
          class_name: "Venue",
          method_name: :self_check?,
          singleton: true,
          when_true_ivars: { "@name": string_type }
        )
      ],
      target_class: "Venue",
      members: [member(kind: :attr_accessor, name: "name")]
    )

    expect(markers).to be_empty
  end

  it "produces markers sorted by marker_name for deterministic output" do
    markers = described_class.synthesize(
      inferred_entries: [
        entry(
          class_name: "Venue",
          method_name: :zebra?,
          when_true_ivars: { "@name": string_type }
        ),
        entry(
          class_name: "Venue",
          method_name: :alpha?,
          when_true_ivars: { "@name": string_type }
        )
      ],
      target_class: "Venue",
      members: [member(kind: :attr_accessor, name: "name")]
    )

    expect(markers.map(&:marker_name)).to eq(%w[AfterAlpha AfterZebra])
  end

  it "agrees with Steep::Postconditions::MarkerNaming naming convention" do
    # The marker class generated here must match exactly what
    # `Steep::Postconditions::Inferrer` writes into the sidecar's
    # `when_true.self` slot. Drift would mean the sidecar references
    # a marker that doesn't exist in RBS, which triggers the
    # defensive guard on the consumer side and silently no-ops the
    # refinement.
    expected = Steep::Postconditions::MarkerNaming.marker_name_for("Venue", :confirmed?)
    expect(expected).to eq("::Venue::AfterConfirmed")

    markers = described_class.synthesize(
      inferred_entries: [
        entry(
          class_name: "Venue",
          method_name: :confirmed?,
          when_true_ivars: { "@name": string_type }
        )
      ],
      target_class: "Venue",
      members: [member(kind: :attr_accessor, name: "name")]
    )

    expect(markers.first.marker_name).to eq("AfterConfirmed")
  end
end
