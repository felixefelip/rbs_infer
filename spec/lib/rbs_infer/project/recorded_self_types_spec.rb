# frozen_string_literal: true

require "spec_helper"
require "rbs_infer"
require "tmpdir"
require "fileutils"

RSpec.describe RbsInfer::Project::RecordedSelfTypes do
  around { |example| Dir.mktmpdir { |dir| (@dir = dir) && example.run } }

  def load_written(content)
    path = File.join(@dir, described_class::PATH)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    described_class.load(@dir)
  end

  it "reads a method's types without the root prefix" do
    recorded = load_written(<<~YAML)
      version: 1
      selves:
        Issues#issue:
        - singleton(::Badge)
        - "::Desk"
    YAML

    expect(recorded.of("Issues#issue")).to eq(["singleton(Badge)", "Desk"])
    expect(recorded.of("Issues#other")).to be_nil
  end

  it "records nothing without a sidecar, or for one that records no self" do
    expect(described_class.load(@dir).of("Issues#issue")).to be_nil
    expect(load_written("version: 1\n").of("Issues#issue")).to be_nil
  end

  it "ignores another version and a file that is not YAML" do
    { "version: 9\nselves: {A#b: [A]}\n" => /version 9/, "version: [" => /failed to load/ }.each do |content, warning|
      expect { expect(load_written(content).of("A#b")).to be_nil }.to output(warning).to_stderr
    end
  end
end
