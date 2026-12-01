# frozen_string_literal: true

require "spec_helper"
require "rbs_infer"
require "rbs_infer/project/string_eval_macro_expander"

RSpec.describe RbsInfer::Project::StringEvalMacroExpander do
  # The sidecar as `steep check` writes it: what each call site evals, keyed by
  # `path:line:column`. Reading a macro is Steep's half (felixefelip/steep#169)
  # and is tested there; this side decides only where the source goes.
  def sidecar_for(call_sites)
    RbsInfer::Project::StringEvalSidecar.new(call_sites, base_dir: Dir.pwd)
  end

  def reopens(source, call_sites, path: "app/models/article.rb")
    described_class.reopens(source, path: path, sidecar: sidecar_for(call_sites))
  end

  # A method, not a constant: a constant written inside `RSpec.describe` lands
  # on Object and collides with the same name in another spec file.
  def accessor
    <<~RUBY
      def content
        @content
      end

      def content=(value)
        @content = value
      end
    RUBY
  end

  it "appends the source the call site writes, to the class that made the call" do
    source = <<~RUBY
      class Article
        has_slot :content
      end
    RUBY

    expect(reopens(source, { "app/models/article.rb:2:2" => [accessor] })).to eq(<<~RUBY)
      class Article
        def content
          @content
        end

        def content=(value)
          @content = value
        end
      end
    RUBY
  end

  it "renders one reopen per class, with every chunk the call writes" do
    source = <<~RUBY
      class Article
        has_slot :content
      end

      class Photo
        has_slot :caption
      end
    RUBY

    result = reopens(source, {
                       "app/models/article.rb:2:2" => ["def content; end"],
                       "app/models/article.rb:6:2" => ["def caption; end", "def caption=(v); end"]
                     })

    expect(result).to eq(<<~RUBY)
      class Article
        def content; end
      end

      class Photo
        def caption; end
        def caption=(v); end
      end
    RUBY
  end

  it "reopens the qualified name of a nested class" do
    source = <<~RUBY
      module Blog
        class Entry
          has_slot :content
        end
      end
    RUBY

    expect(reopens(source, { "app/models/article.rb:3:4" => ["def content; end"] }))
      .to include("class Blog::Entry")
  end

  it "reopens a module as a module" do
    source = <<~RUBY
      module Sluggable
        has_slot :slug
      end
    RUBY

    expect(reopens(source, { "app/models/article.rb:2:2" => ["def slug; end"] }))
      .to start_with("module Sluggable")
  end

  # A macro call written inside a `def` runs when that method runs, on whatever
  # `self` is then — which this cannot name.
  it "ignores a call written inside a method" do
    source = <<~RUBY
      class Article
        def install
          has_slot :content
        end
      end
    RUBY

    expect(reopens(source, { "app/models/article.rb:3:4" => ["def content; end"] })).to be_nil
  end

  it "returns nil when no call site in the file is recorded" do
    source = <<~RUBY
      class Article
        has_slot :content
      end
    RUBY

    expect(reopens(source, { "app/models/photo.rb:2:2" => ["def content; end"] })).to be_nil
  end

  it "returns nil when the sidecar is empty" do
    expect(reopens("class Article\n  has_slot :content\nend\n", {})).to be_nil
  end

  # A chunk whose value the call site does not fix comes through as a hole; the
  # chunks the checker did read still land.
  it "writes the part of a call site the checker read" do
    source = <<~RUBY
      class Article
        has_slot :content
      end
    RUBY

    expect(reopens(source, { "app/models/article.rb:2:2" => ["def content; end", nil] }))
      .to eq(reopens(source, { "app/models/article.rb:2:2" => ["def content; end"] })).and be_truthy
  end

  # The heredoc a macro is written with carries the gem's indentation; the
  # reopen supplies its own.
  it "dedents what it is handed and indents it into the reopen" do
    source = <<~RUBY
      class Article
        has_slot :content
      end
    RUBY

    written = "      def content\n        @content\n      end\n"

    expect(reopens(source, { "app/models/article.rb:2:2" => [written] })).to eq(<<~RUBY)
      class Article
        def content
          @content
        end
      end
    RUBY
  end

  it "matches a call site recorded relative to the project when handed an absolute path" do
    source = <<~RUBY
      class Article
        has_slot :content
      end
    RUBY
    absolute = File.join(Dir.pwd, "app/models/article.rb")

    expect(reopens(source, { "app/models/article.rb:2:2" => ["def content; end"] }, path: absolute))
      .to include("def content; end")
  end

  # `class ::Article` declares the top-level Article and says so; folding it
  # into the lexical namespace would reopen a class the program does not have.
  it "keeps an absolute constant path out of the lexical namespace" do
    source = <<~RUBY
      module Outer
        class ::Article
          has_slot :content
        end
      end
    RUBY

    expect(reopens(source, { "app/models/article.rb:3:4" => ["def content; end"] }))
      .to start_with("class Article\n")
  end

  # A macro call under a condition runs on the same `self` as one written bare,
  # and the checker has already said what it defines there.
  it "reads a call written inside the class body's control flow" do
    source = <<~RUBY
      class Article
        if Rails.env.production?
          has_slot :content
        end
      end
    RUBY

    expect(reopens(source, { "app/models/article.rb:3:4" => ["def content; end"] })).to eq(<<~RUBY)
      class Article
        def content; end
      end
    RUBY
  end

  # A block's body runs on whoever calls it, which this cannot name.
  it "ignores a call written inside a block" do
    source = <<~RUBY
      class Article
        with_options shallow: true do
          has_slot :content
        end
      end
    RUBY

    expect(reopens(source, { "app/models/article.rb:3:4" => ["def content; end"] })).to be_nil
  end

  # …unless the checker did: `included do` runs on the includer, and the
  # sidecar names it. `delegate` written in a concern's `included` block lands
  # on the host the checker resolved, not on the concern.
  it "places a call written inside a block on the class the checker named" do
    source = <<~RUBY
      module Post::Notifiable
        included do
          delegate :updated_at, to: :user, prefix: true
        end
      end
    RUBY
    chunk = { "source" => "def user_updated_at(...); user.updated_at(...); end", "target" => "::Post" }

    expect(reopens(source, { "app/models/post/notifiable.rb:3:4" => [chunk] }, path: "app/models/post/notifiable.rb"))
      .to eq("class Post\n  def user_updated_at(...); user.updated_at(...); end\nend\n")
  end

  it "writes a class an inherited hook names under its full name, outside a reopen of the class" do
    source = <<~RUBY
      class Comment < Base
      end
    RUBY
    chunk = { "source" => "class Relation < ::Relation\nend", "target" => "::Comment" }

    expect(reopens(source, { "app/models/comment.rb:1:16" => [chunk] }, path: "app/models/comment.rb"))
      .to eq("class Comment::Relation < ::Relation\nend\n")
  end

  it "keeps a class whose superclass is written relative to the target inside the reopen" do
    source = <<~RUBY
      class Comment < Base
        build_relation
      end
    RUBY

    call_sites = { "app/models/comment.rb:2:2" => ["class Relation < Base\nend"] }

    expect(reopens(source, call_sites, path: "app/models/comment.rb"))
      .to eq("class Comment\n  class Relation < Base\n  end\nend\n")
  end

  it "ignores what an inherited hook writes on a self the checker did not name" do
    source = <<~RUBY
      class Comment < Base
      end
    RUBY

    call_sites = { "app/models/comment.rb:1:16" => ["def content; end"] }

    expect(reopens(source, call_sites, path: "app/models/comment.rb")).to be_nil
  end

  it "reopens a target the sidecar says is a module as a module" do
    source = <<~RUBY
      class Widget < Base
        define_reader :size
        define_reader :weight
      end
    RUBY
    call_sites = {
      "app/models/widget.rb:2:2" => [
        "module GeneratedMethods\nend",
        "include ::Widget::GeneratedMethods",
        { "source" => "def size; 1; end", "target" => "::Widget::GeneratedMethods", "kind" => "module" }
      ],
      "app/models/widget.rb:3:2" => [
        { "source" => "def weight; 1; end", "target" => "::Widget::GeneratedMethods", "kind" => "module" }
      ]
    }

    expect(reopens(source, call_sites, path: "app/models/widget.rb")).to eq(<<~RUBY)
      module Widget::GeneratedMethods
      end

      class Widget
        include ::Widget::GeneratedMethods
      end

      module Widget::GeneratedMethods
        def size; 1; end
        def weight; 1; end
      end
    RUBY
  end

  it "returns nil for a file it cannot parse" do
    expect(reopens("class Article", { "app/models/article.rb:1:0" => ["def content; end"] })).to be_nil
  end
end
