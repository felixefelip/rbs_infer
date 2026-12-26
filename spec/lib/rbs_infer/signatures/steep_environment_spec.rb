require "spec_helper"
require "rbs_infer"

RSpec.describe RbsInfer::Signatures::SteepEnvironment, :dummy_app do
  describe ".definition_builder" do
    after { described_class.reset! }

    it "is memoized" do
      expect(described_class.definition_builder).to be(described_class.definition_builder)
    end

    it "is rebuilt after reset! (env may have changed between levels)" do
      before_reset = described_class.definition_builder
      described_class.reset!

      expect(described_class.definition_builder).not_to be(before_reset)
    end
  end
end
