# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "rbs_infer"
require "rbs_infer/project/string_eval_sidecar"

RSpec.describe RbsInfer::Project::StringEvalSidecar do
  def with_sidecar(content)
    Dir.mktmpdir do |dir|
      path = File.join(dir, described_class::PATH)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content) if content

      yield described_class.load(dir), dir
    end
  end

  it "reads what a call site writes" do
    with_sidecar(<<~YAML) do |sidecar|
      ---
      version: 1
      call_sites:
        app/models/article.rb:7:2:
        - "def content; end"
    YAML
      chunks = sidecar.sources_for(path: "app/models/article.rb", line: 7, column: 2)

      expect(chunks.map(&:source)).to eq(["def content; end"])
      expect(chunks.map(&:target)).to eq([nil])
    end
  end

  it "is empty when the project has no sidecar" do
    with_sidecar(nil) do |sidecar|
      expect(sidecar).not_to be_any
      expect(sidecar.sources_for(path: "app/models/article.rb", line: 7, column: 2)).to be_nil
    end
  end

  it "resolves an absolute path against the project" do
    with_sidecar(<<~YAML) do |sidecar, dir|
      ---
      version: 1
      call_sites:
        app/models/article.rb:7:2:
        - "def content; end"
    YAML
      absolute = File.join(dir, "app/models/article.rb")

      expect(sidecar.sources_for(path: absolute, line: 7, column: 2).map(&:source))
        .to eq(["def content; end"])
    end
  end

  # A hole is what the checker writes for a chunk whose value the call site does
  # not fix. Only that chunk is dropped; the rest of the call site still lands.
  it "drops a hole and keeps the chunks beside it" do
    with_sidecar(<<~YAML) do |sidecar|
      ---
      version: 1
      call_sites:
        app/models/article.rb:7:2:
        - "def content; end"
        -
    YAML
      expect(sidecar.sources_for(path: "app/models/article.rb", line: 7, column: 2).map(&:source))
        .to eq(["def content; end"])
    end
  end

  it "declines a call site whose every chunk is a hole" do
    with_sidecar(<<~YAML) do |sidecar|
      ---
      version: 1
      call_sites:
        app/models/article.rb:7:2:
        -
    YAML
      expect(sidecar.sources_for(path: "app/models/article.rb", line: 7, column: 2)).to be_nil
    end
  end

  it "ignores a sidecar written by a version it does not know" do
    with_sidecar(<<~YAML) do |sidecar|
      ---
      version: 99
      call_sites:
        app/models/article.rb:7:2:
        - "def content; end"
    YAML
      expect(sidecar).not_to be_any
    end
  end

  # Version 2 lets a chunk name the class it lands on, which a receiver like
  # `Target.class_eval "…"` knows and the lexical rule cannot (steep#175).
  it "reads the class a chunk names" do
    with_sidecar(<<~YAML) do |sidecar|
      ---
      version: 2
      call_sites:
        app/models/article.rb:7:2:
        - source: "def own; end"
        - source: "def elsewhere; end"
          target: "::Outer::Target"
    YAML
      chunks = sidecar.sources_for(path: "app/models/article.rb", line: 7, column: 2)

      expect(chunks.map(&:source)).to eq(["def own; end", "def elsewhere; end"])
      # No target means the class whose body holds the call — what version 1
      # meant by a bare string, and still what an eval on `self` writes.
      expect(chunks.map(&:target)).to eq([nil, "Outer::Target"])
    end
  end

  it "reads when the class a chunk names is a module" do
    with_sidecar(<<~YAML) do |sidecar|
      ---
      version: 3
      call_sites:
        app/models/widget.rb:2:2:
        - source: "def size; 1; end"
          target: "::Widget::GeneratedMethods"
          kind: module
        - source: "def elsewhere; end"
          target: "::Outer::Target"
    YAML
      chunks = sidecar.sources_for(path: "app/models/widget.rb", line: 2, column: 2)

      expect(chunks.map(&:kind)).to eq(["module", nil])
    end
  end

  it "reads the call sites of a sidecar whose folds are keyed by the eval as written" do
    with_sidecar(<<~YAML) do |sidecar|
      ---
      version: 4
      call_sites:
        app/models/article.rb:7:2:
        - def content; end
      folded:
      - 'app/models/concerns/rich_text.rb:class_eval "def \#{name}; end"'
    YAML
      chunks = sidecar.sources_for(path: "app/models/article.rb", line: 7, column: 2)

      expect(chunks.map(&:source)).to eq(["def content; end"])
    end
  end

  it "declines a chunk whose target it cannot read" do
    with_sidecar(<<~YAML) do |sidecar|
      ---
      version: 2
      call_sites:
        app/models/article.rb:7:2:
        - source: "def own; end"
          target: "   "
    YAML
      expect(sidecar.sources_for(path: "app/models/article.rb", line: 7, column: 2)).to be_nil
    end
  end

  it "ignores a sidecar it cannot parse" do
    with_sidecar("--- {[") do |sidecar|
      expect(sidecar).not_to be_any
    end
  end
end
