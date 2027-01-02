# frozen_string_literal: true

require "spec_helper"
require "rbs_infer"
require "tmpdir"
require "fileutils"

RSpec.describe "a call that reaches a method through `...`" do
  around do |ex|
    Dir.mktmpdir { |dir| Dir.chdir(dir) { ex.run } }
  end
  before { RbsInfer::Signatures::RbsTypeLookup.reset! }

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def generate(target, target_class:)
    RbsInfer::Analyzer.new(
      target_class: target_class, target_file: target, source_files: Dir["app/*.rb"]
    ).generate_rbs
  end

  before do
    write("app/assoc.rb", "class Assoc\nend\n")
    write("app/proxy.rb", <<~RUBY)
      class Proxy
        def initialize(klass, association)
          @klass = klass
          @association = association
        end
      end
    RUBY
    write("app/factory.rb", <<~RUBY)
      class Factory
        def self.create(model, ...)
          Proxy.new(model, ...)
        end
      end
    RUBY
    write("app/owner.rb", <<~RUBY)
      class Owner
        def proxy = Factory.create(String, Assoc.new)
      end
    RUBY
  end

  def factory_signature(params)
    write("sig/generated/factory.rbs", "class Factory\n  def self.create: #{params} -> Proxy\nend\n")
  end

  it "types the parameters `...` took from the method it forwards to" do
    write("sig/generated/proxy.rbs", <<~RBS)
      class Proxy
        def initialize: (untyped klass, untyped association) -> void
      end
    RBS
    factory_signature("(singleton(String) model, untyped association)")

    expect(generate("app/factory.rb", target_class: "Factory"))
      .to match(/def self.create: \(singleton\((::)?String\) model, Assoc association\) -> Proxy/)
  end

  it "hands what `...` holds to the method it forwards to" do
    factory_signature("(singleton(String) model, Assoc association)")

    expect(generate("app/proxy.rb", target_class: "Proxy"))
      .to include("def initialize: (singleton(String) klass, Assoc association) -> void")
  end

  it "hands what the longer of two lists holds to the method it forwards to" do
    factory_signature("(singleton(String) model) -> Proxy | (singleton(String) model, Assoc association)")

    expect(generate("app/proxy.rb", target_class: "Proxy"))
      .to include("def initialize: (singleton(String) klass, Assoc association) -> void")
  end

  it "places nothing past `...` where two lists name a position apart" do
    factory_signature("(singleton(String) model, Assoc association) -> Proxy | (singleton(String) model, String label)")

    expect(generate("app/proxy.rb", target_class: "Proxy"))
      .to include("def initialize: (singleton(String) klass, untyped association) -> void")
  end

  it "places nothing past `...` where the method's signature does not say what it holds" do
    factory_signature("(singleton(String) model, *untyped, **untyped) ?{ (*untyped) -> untyped }")

    expect(generate("app/proxy.rb", target_class: "Proxy"))
      .to include("def initialize: (singleton(String) klass, untyped association) -> void")
  end
end
