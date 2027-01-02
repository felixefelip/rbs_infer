# frozen_string_literal: true

require "spec_helper"
require "rbs_infer"
require "tmpdir"
require "fileutils"

RSpec.describe "the literals a class writes to its ivars" do
  around do |ex|
    Dir.mktmpdir { |dir| Dir.chdir(dir) { ex.run } }
  end
  before do
    RbsInfer::Signatures::RbsTypeLookup.reset!
    RbsInfer::Project::Corpus.reset!
    FileUtils.mkdir_p(%w[app sig/generated/app])
  end

  def rbs_of(target_class, source, signature: nil)
    File.write("app/target.rb", source)
    File.write("sig/generated/app/target.rbs", signature) if signature
    RbsInfer::Signatures::SteepEnvironment.reset!
    RbsInfer::Analyzer.new(target_class: target_class, target_file: "app/target.rb", source_files: Dir["app/*.rb"])
                      .generate_rbs
  end

  it "are the values of a reader, whichever method writes them" do
    rbs = rbs_of("Clerk", <<~RUBY)
      class Clerk
        attr_reader :mood

        def initialize
          @mood = :calm
          @level = 1
        end

        def hurry
          @mood = :rushed
          @level = 2
          nil
        end
      end
    RUBY

    expect(rbs).to include("attr_reader mood: :calm | :rushed", "@level: 1 | 2")
    expect(rbs).to include("class AfterHurry\n    attr_reader mood: :rushed")
  end

  it "are not all the values of an ivar also written by an operator" do
    rbs = rbs_of("Counter", <<~RUBY)
      class Counter
        attr_reader :total

        def initialize
          @total = 0
          @count = 0
        end

        def up
          @total += 2
          @count += 1
          nil
        end
      end
    RUBY

    expect(rbs).to include("attr_reader total: Integer", "@count: Integer")
  end

  it "are not all the values of an ivar a destructured or rescued value goes to" do
    rbs = rbs_of("Reader", <<~RUBY)
      class Reader
        def initialize(pair)
          @first = :none
          @first, @second = pair
          @left, @right = :a, :b
          @error = :none
        rescue StandardError => @error
          nil
        end
      end
    RUBY

    expect(rbs).to include("@first: Symbol", "@left: :a", "@right: :b", "@error: Symbol")
  end

  it "are not all the values of an ivar a subclass writes too" do
    rbs = rbs_of("Base", <<~RUBY, signature: "class Base\nend\nclass Kid < Base\nend\n")
      class Base
        attr_reader :kind

        def initialize
          @kind = :base
          @own = :base
        end
      end

      class Kid < Base
        def initialize
          @kind = :kid
        end
      end
    RUBY

    expect(rbs).to include("attr_reader kind: Symbol", "@own: :base")
  end

  it "are not all the values of an ivar an included module writes too" do
    rbs = rbs_of("Host", <<~RUBY, signature: "module Mix\nend\nclass Host\n  include Mix\nend\n")
      module Mix
        def mix
          @state = :mixed
        end
      end

      class Host
        include Mix

        def initialize
          @state = :new
        end
      end
    RUBY

    expect(rbs).to include("@state: Symbol")
  end

  it "are not all the values of an ivar another file reopening the class writes" do
    File.write("app/reopen.rb", "class Order\n  def finish\n    @state = :done\n  end\nend\n")
    rbs = rbs_of("Order", <<~RUBY)
      class Order
        def initialize
          @state = :new
        end
      end
    RUBY

    expect(rbs).to include("@state: Symbol")
  end

  it "join the values assigned through the writer from outside" do
    File.write("app/caller.rb", "class Caller\n  def run\n    Desk.new.mood = :closed\n  end\nend\n")
    signature = "class Desk\n  attr_accessor mood: untyped\n  def initialize: () -> void\nend\n"
    rbs = rbs_of("Desk", <<~RUBY, signature: signature)
      class Desk
        attr_accessor :mood

        def initialize
          @mood = :open
        end
      end
    RUBY

    expect(rbs).to include("attr_accessor mood: :open | :closed")
  end

  it "leave a string, which can change in place, its class" do
    rbs = rbs_of("Text", <<~RUBY)
      class Text
        attr_reader :name

        def initialize
          @name = "a"
          @buffer = ""
        end

        def rename
          @name = "b"
          @buffer << "x"
          nil
        end
      end
    RUBY

    expect(rbs).to include("attr_reader name: String", "@buffer: String")
  end
end
