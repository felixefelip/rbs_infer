# frozen_string_literal: true

require "spec_helper"
require "rbs_infer"

RSpec.describe RbsInfer::Signatures::UntypedHoles do
  describe ".filled?" do
    it "accepts a type that fills the holes of the same shape" do
      expect(described_class.filled?("Hash[untyped, untyped]", "Hash[(:a | :b), (A | B)]")).to be(true)
    end

    it "matches record fields by key, whatever their order" do
      expect(described_class.filled?("Array[{ to: untyped, at: untyped }]",
                                     "Array[{ at: Time, to: String? }]")).to be(true)
    end

    it "rejects a type that differs outside the holes" do
      expect(described_class.filled?("Hash[Symbol, untyped]", "Hash[String, Integer]")).to be(false)
    end

    it "takes a tuple as filling an array of untyped" do
      expect(described_class.filled?("Array[untyped]", "[ singleton(A), singleton(B) ]")).to be(true)
      expect(described_class.filled?("Array[String]", "[ singleton(A) ]")).to be(false)
    end

    it "rejects another shape" do
      expect(described_class.filled?("Array[untyped]", "Hash[Symbol, Integer]")).to be(false)
      expect(described_class.filled?("{ a: untyped }", "{ a: String, b: Integer }")).to be(false)
    end

    it "takes a union whose every member fills the holes" do
      expect(described_class.filled?("Array[untyped]", "(Array[A] | Array[B])")).to be(true)
      expect(described_class.filled?("Array[untyped]?", "(Array[A] | Array[B] | nil)")).to be(true)
      expect(described_class.filled?("Array[untyped]", "(Array[A] | String)")).to be(false)
      expect(described_class.filled?("Array[untyped]", "(Array[A] | nil)")).to be(false)
    end

    it "rejects a union that still has the type with its holes" do
      expect(described_class.filled?("Array[untyped]", "(Array[A] | Array[untyped])")).to be(false)
      expect(described_class.filled?("Array[untyped]?", "(Array[A] | Array[untyped] | nil)")).to be(false)
    end
  end

  describe ".filled_without_nil?" do
    it "accepts the nilable type without its nil, however the nil is written" do
      expect(described_class.filled_without_nil?("String?", "String")).to be(true)
      expect(described_class.filled_without_nil?("(A | B | nil)", "(A | B)")).to be(true)
      expect(described_class.filled_without_nil?("(A | B)?", "(B | A)")).to be(true)
    end

    it "accepts its holes filled as well" do
      expect(described_class.filled_without_nil?("Array[untyped]?", "(Array[A] | Array[B])")).to be(true)
    end

    it "rejects a type that is still nilable, and one that was never nilable" do
      expect(described_class.filled_without_nil?("Array[untyped]?", "Array[A]?")).to be(false)
      expect(described_class.filled_without_nil?("Array[untyped]", "Array[A]")).to be(false)
    end

    it "rejects another type" do
      expect(described_class.filled_without_nil?("String?", "Integer")).to be(false)
    end
  end
end
