# frozen_string_literal: true

require "spec_helper"
require "rbs_infer"
require "tmpdir"
require "fileutils"

RSpec.describe "a class method called on a constant" do
  around do |ex|
    Dir.mktmpdir { |dir| Dir.chdir(dir) { ex.run } }
  end
  before do
    RbsInfer::Signatures::RbsTypeLookup.reset!
    RbsInfer::Project::Corpus.reset!
  end

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def rbs_of(target_class, source, signature)
    target = write("app/shelf.rb", source)
    write("sig/generated/shelf.rbs", signature)
    RbsInfer::Analyzer.new(target_class: target_class, target_file: target, source_files: Dir["app/*.rb"]).generate_rbs
  end

  it "counts a call on a subclass where every object has a method of that name" do
    write("app/caller.rb", "class Caller\n  def run = OwnedShelf.open(:parcel)\nend\n")

    rbs = rbs_of("Shelf", <<~RUBY, <<~RBS)
      class Shelf
        def self.open(stored) = stored
      end
      class OwnedShelf < Shelf
      end
    RUBY
      class Shelf
        def self.open: (untyped stored) -> untyped
      end
      class OwnedShelf < Shelf
      end
    RBS

    expect(rbs).to include("def self.open: (:parcel stored) ->")
  end

  it "does not count a call on a subclass for the instance method of that name" do
    write("app/caller.rb", "class Caller\n  def run = OwnedShelf.label(:parcel)\nend\n")

    rbs = rbs_of("Shelf", <<~RUBY, <<~RBS)
      class Shelf
        def label(stored) = stored
      end
      class OwnedShelf < Shelf
        def self.label(stored) = stored
      end
    RUBY
      class Shelf
        def label: (untyped stored) -> untyped
      end
      class OwnedShelf < Shelf
        def self.label: (untyped stored) -> untyped
      end
    RBS

    expect(rbs).to include("def label: (untyped stored) ->")
  end

  it "does not count a call on a class for the override a subclass has" do
    write("app/caller.rb", "class Caller\n  def run = Shelf.label(:parcel)\nend\n")

    rbs = rbs_of("OwnedShelf", <<~RUBY, <<~RBS)
      class Shelf
        def self.label(stored) = stored
      end
      class OwnedShelf < Shelf
        def label(stored) = stored
      end
    RUBY
      class Shelf
        def label: (untyped stored) -> untyped
        def self.label: (untyped stored) -> untyped
      end
      class OwnedShelf < Shelf
        def label: (untyped stored) -> untyped
      end
    RBS

    expect(rbs).to include("def label: (untyped stored) ->")
  end
end
