# frozen_string_literal: true

# Coverage is measured where `CI` is set (GitHub Actions sets it; locally,
# `CI=1 bundle exec rspec`). It starts before anything in lib/ is required, or
# those lines go uncounted. Code the suite runs in a subprocess (`rbs_infer` and
# `steep check` on the dummy, the scenario projects) is not measured. A run per
# `RBS_INFER_BRIDGE` is merged into one report, so the merge timeout has to
# outlast the slowest of them.
if ENV["CI"]
  require "simplecov"
  SimpleCov.start do
    command_name "rspec (#{ENV.fetch("RBS_INFER_BRIDGE", "ruby")} bridge)"
    merge_timeout 3 * 60 * 60
    enable_coverage :branch
    cover "lib/**/*.rb"
    formats :html, :json
  end
end

require "rbs_infer"

DUMMY_APP_ROOT = File.expand_path("dummy", __dir__)

# Test-only constant resolver (felixefelip/rbs_infer#56). Production code threads
# a real env-aware ConstantArgTypeResolver into every value-typing class; the
# dependency is required (not defaulted) so an un-wired production caller fails
# loudly. Unit specs build this instead — a name→type map (empty resolves to
# nil) — keeping the production API strict per docs/engineering/required-threaded-deps.
module ConstantResolverHelper
  FakeConstantResolver = Struct.new(:map) do
    def resolve(name:, namespace:)
      map[name]
    end

    def constructed_class(name:, namespace:) = name&.delete_prefix("::")
  end

  def fake_constant_resolver(map = {})
    FakeConstantResolver.new(map)
  end
end

RSpec.configure do |config|
  config.include ConstantResolverHelper

  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
  config.filter_run_when_matching :focus
  config.exclude_pattern = ""
  config.disable_monkey_patching!
  config.order = :random
  Kernel.srand config.seed

  # Integration tests requiring a real external project (PROJECT_ROOT env var)
  config.filter_run_excluding :integration unless ENV["PROJECT_ROOT"]

  config.around(:each, :integration) do |example|
    project_root = ENV.fetch("PROJECT_ROOT", nil)
    if project_root && Dir.exist?(project_root)
      Dir.chdir(project_root) { example.run }
    else
      skip "Set PROJECT_ROOT to run integration tests"
    end
  end

  # Dummy Rails app integration tests (always run)
  config.around(:each, :dummy_app) do |example|
    Dir.chdir(DUMMY_APP_ROOT) { example.run }
  end

  config.before(:each, :rust_port_gap) do |example|
    pending example.metadata[:rust_port_gap] if RbsInfer::Signatures::SteepBridge::RustChecker.mode == "rust"
  end
end
