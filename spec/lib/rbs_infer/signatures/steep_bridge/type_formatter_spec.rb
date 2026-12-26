require "spec_helper"
require "rbs_infer"

RSpec.describe RbsInfer::Signatures::SteepBridge::TypeFormatter do
  describe ".format_answer" do
    it "writes a predicate's type as bool" do
      expect(described_class.format_answer(:logic)).to eq("bool")
    end

    it "writes a tuple as RBS does, its elements formatted" do
      expect(described_class.format_answer(["::String", :logic, ["1"]])).to eq("[ String, bool, [ 1 ] ]")
    end

    # `^() -> Symbol?` is a proc whose RETURN is optional
    # (felixefelip/rbs_infer#237).
    it "parenthesizes a proc before making it optional" do
      expect(described_class.format_answer("(^() -> ::Symbol | nil)")).to eq("(^() -> Symbol)?")
    end
  end

  describe ".format_type" do
    it "writes an RBS type, type variables included" do
      expect(described_class.format_type(RBS::Parser.parse_type("::Array[Elem]"))).to eq("Array[Elem]")
    end
  end
end
