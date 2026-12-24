# RbsInfer

Infer RBS type signatures from Ruby source code via static analysis using [Prism](https://github.com/ruby/prism), backed by [Steep](https://github.com/soutaro/steep) and [RBS](https://github.com/ruby/rbs) for downstream type checking.

No annotations required — types are inferred from `initialize` call-sites, `attr` assignments, method bodies, return statements, collection operations, and (in Rails projects) controller actions, partial render call-sites, and `enumerize` declarations.

## Project goal

**Zero manual typing annotations, ever.** The tooling — `rbs_infer` and the forked checker/generators it composes with — should infer types as precisely as they occur at runtime, reading the same code a human reads.

The guiding rule:

> If a human can infer the type by reading the source (without running it), the tooling has to.

Annotations like `#: T`, `@type var`, or hand-written sidecars are treated as **tooling debt**, not solutions. When inference fails today, the response is to open an issue and improve the generator/checker — not to push the burden onto the user.

This drives a coordinated fork strategy across three repos:

- [`felixefelip/steep`](https://github.com/felixefelip/steep) — type checker, augmented with conditional postconditions, unconditional ivar narrowing, callback sidecars, `drops:` for marker subtraction, and self/ivar refinement for predicates.
- [`felixefelip/rbs_rails`](https://github.com/felixefelip/rbs_rails) — emits markers and postcondition sidecars from ActiveRecord validations, associations, lifecycle callbacks, and through-derived markers.
- [`felixefelip/rbs_infer`](https://github.com/felixefelip/rbs_infer) (this repo) — emits markers and sidecars from generic Ruby patterns (delegation, ivar unions with nilability, cross-action ERB rendering, helper inference).

Each PR removes one class of "a human can see this is well-typed but the ferramenta can't" — turning what used to need an annotation into automatic inference. Out-of-scope is reserved for cases where **no static analysis can decide** (`eval`, dynamic `method_missing`, runtime-generated method names, instance_eval with external blocks, etc.) — never for "complex but tractable".

Concrete examples of patterns the forks now cover automatically (and used to require annotations):

| Pattern | Removed annotation |
|---|---|
| `@x = ...` only in `set_x` method (not `initialize`) | ivar typed `T?` automatically |
| Multiple `@x = ...` with different types across methods | ivar typed as syntactic union |
| `if @model.save then @model.name end` | self/ivar narrows to `Validated` marker |
| `before_action :set_x` callbacks | action body sees `@x` populated |
| `update`/`save` returning false | `drops:` marker on the falsy branch |
| Helper called with `@x` from controller view | helper param inferred from ivar type |
| `<% @posts.each |post| %>` in views | block param typed from collection element |
| View rendered by multiple actions (`render :edit` in `update`) | view ivars use the wide controller union |

For the current list of patterns still under work, see open issues across the three repos.

## Status

Pre-release (`0.1.0`); not yet published to RubyGems. Add via local path or git:

```ruby
# Gemfile
gem "rbs_infer", path: "../rbs_infer"
# or
gem "rbs_infer", git: "https://github.com/felixefelip/rbs_infer.git"
```

Requires Ruby >= 3.3.0 and the runtime deps in [`rbs_infer.gemspec`](rbs_infer.gemspec): `prism (>= 1.0)`, `rbs`, `steep`.

## CLI

```bash
# Print RBS to stdout for a single file
bundle exec rbs_infer app/models/user.rb

# Print RBS for every .rb file under a directory
bundle exec rbs_infer app/models

# Write each RBS next to its source (default: sig/generated/<original-path>.rbs)
bundle exec rbs_infer app/models --output

# Custom output dir (implies --output)
bundle exec rbs_infer app/models --output-dir sig/rbs_infer

# Tune iterative convergence (default 10 passes)
bundle exec rbs_infer app/ --output --max-passes 15
```

The arguments say *what to generate RBS for*. What a run *resolves against* — call sites and the declarations the expansion passes read — is the project's **Steepfile**: every `check` pattern, `ignore`d paths included (an `ignore` says "report no diagnostics here", not "this file is not part of the program"), plus the paths given on the command line. So the corpus never drifts from what `steep check` sees, and a project that keeps code outside `app/`/`lib/` needs no flag. With no usable Steepfile the run resolves against its arguments alone and says so on stderr.

When `--output` is enabled the analyzer runs in dependency order (topological sort over `RbsInfer::DependencySorter`) and then re-runs files whose RBS still changes — that's the *stabilization pass loop* controlled by `--max-passes`.

## Ruby API

```ruby
require "rbs_infer"

rbs = RbsInfer::Analyzer.new(
  target_class: "User",
  target_file:  "app/models/user.rb",
  source_files: Dir["app/**/*.rb"]
).generate_rbs

puts rbs
```

The `Analyzer` orchestrates `ClassMemberCollector`, `InitializeBodyAnalyzer`, `IntraClassCallAnalyzer`, `NewCallCollector`, `ParamTypeInferrer`, `ReturnTypeResolver`, `ClassBodyAttrAnalyzer`, `RbsBuilder`, and merges everything via `TypeMerger`. See `lib/rbs_infer/` for the components.

## What it infers

- `initialize` parameter types from call-sites (`User.new(name: "Jo")` → `String`)
- Optional parameters with defaults
- `attr_reader` / `attr_writer` / `attr_accessor` types from assignments and usage
- Method return types (literals, constants, method calls, forwarding, collection ops)
- Element types for arrays/hashes from operations (`array << Item.new` → `Array[Item]`)
- Module vs class detection and nested class naming
- Cross-call resolution via `RbsTypeLookup` / `MethodTypeResolver` (resolves types using existing RBS, including stdlib, gems via `gem_rbs_collection`, and previously-generated `sig/`)

## Rails extensions

Loaded automatically when running inside a Rails app via [`RbsInfer::Railtie`](lib/rbs_infer/railtie.rb). All three rake tasks are registered without an explicit `require`:

| Task | Source generator | Output dir |
|---|---|---|
| `rake rbs_infer:ruby_runtime:all` | `RbsInfer::Project::RubyRuntimeGenerator` | `sig/generated/steep_ruby_runtime/` |
| `rake rbs_infer:enumerize:all` | `RbsInfer::Extensions::Enumerize::Generator` | `sig/rbs_enumerize/` |
| `rake rbs_infer:devise:all` | `RbsInfer::Extensions::Devise::Generator` | `sig/generated/steep_devise_runtime/` |
| `rake rbs_infer:rails_custom:all` | `RbsInfer::Extensions::Rails::CustomGenerator` | `sig/rbs_rails_custom/` |
| `rake rbs_infer:module_self_types:all` | `RbsInfer::Project::ModuleSelfTypeGenerator` | `sig/generated/.steep_module_self_types.yml` |
| `rake rbs_infer:controller_runtime:all` | `RbsInfer::Extensions::Rails::Controllers::RuntimeGenerator` | `sig/generated/steep_controller_runtime/` |
| `rake rbs_infer:current_runtime:all` | `RbsInfer::Extensions::Rails::CurrentAttributesRuntimeGenerator` | `sig/generated/steep_current_runtime/` |
| `rake rbs_infer:job_runtime:all` | `RbsInfer::Extensions::Rails::ActiveJob::RuntimeGenerator` | `sig/generated/steep_activejob_runtime/` |
| `rake rbs_infer:actionview_runtime:all` | `RbsInfer::Extensions::Rails::Views::RuntimeGenerator` | `sig/generated/steep_actionview_runtime/` |
| `rake rbs_infer:actiontext_runtime:all` | `RbsInfer::Extensions::Rails::ActionText::RuntimeGenerator` | `sig/generated/steep_actiontext_runtime/` |
| `rake rbs_infer:activesupport_runtime:all` | `RbsInfer::Extensions::Rails::ActiveSupport::RuntimeGenerator` | `sig/generated/steep_activesupport_runtime/` |
| `rake rbs_infer:concurrent_runtime:all` | `RbsInfer::Extensions::ConcurrentRuby::RuntimeGenerator` | `sig/generated/steep_concurrent_runtime/` |

**Enumerize generator** — walks `app/models/**/*.rb`, captures `enumerize :attr, in: [...]`, and emits per-attribute `Value` / `Attribute` classes plus instance/class accessors, predicate methods, and scope methods (shallow/deep).

**Devise generator** — emits *pseudo-code* for the per-scope controller helpers Devise `class_eval`s at boot (`current_<scope>`, `authenticate_<scope>!`, `<scope>_signed_in?`, `<scope>_session`), read from the `devise_for` declarations in `config/routes.rb` — the only statically readable trace of a scope. One module included into `ActionController::Base`, exactly where Devise puts it, so the app's own controllers are never named.

Nothing in the emitted file states a type. `current_<scope>` is written as the finder warden amounts to, so rbs_rails' signature is what makes it `(Model & Model::Validated)?`; `authenticate_<scope>!` halts on the nil branch, so the postconditions inferrer is what turns "did not halt" into `current_<scope>` being non-nil, and the controller-runtime pseudo-code — which already inlines the effective callback chain with a halt check after each link — is what carries that into the action. It used to emit the helpers' RBS directly plus a `<Scope>Authenticated` marker and a `.steep_callbacks.yml` naming every guarded controller; all three are now inferred instead of derived.

**Rails custom generator** — emits `application_controller.rbs` and `action_view_context.rbs` with framework-level mix-ins (`ApplicationHelper`, `ActionView::Helpers`, optionally `Kaminari::Helpers`, `_RbsRailsPathHelpers`) so controllers/views resolve helper methods.

**Controller runtime generator** — emits *pseudo-code* (plain `.rb` Steep type-checks, same Forma-2 idea as the AR runtime sidecar) modelling what Rails does at request time, so the checker can *infer* what an action may assume on entry instead of being handed pre-derived facts. Per controller it reopens the class with a private `__rbs_infer__run_<action>` holding that action's effective `before_action` chain inlined — ancestors first, concerns' `included do` spliced at the include site, `only:`/`except:`/`skip_before_action` applied, `if:`/`unless:` emitted as literal Ruby conditions — each link followed by a halt check, and the action call last. A framework reopen gives `redirect_to`/`render`/`head` a body that records the halt. Consuming these bodies as proof (so `@post` set by `set_post`, or `Current.user` past a halting guard, narrow inside the action) needs felixefelip/steep#68; see felixefelip/rbs_infer#81.

**Job runtime generator** — emits *pseudo-code* for the round trip ActiveJob makes between
`perform_later` and `perform`. A job's `perform` is never called by the app;
`MyJob.perform_later(user)` is, and the gem RBS types that as `(*untyped) -> untyped`, so every
`perform` parameter infers `untyped` however unambiguous the call site. One reopen of
`ActiveJob::Base` writes what the framework does as plain Ruby — `def self.perform_later(*args,
**kwargs); job = new; job.perform(*args, **kwargs); job; end` — following the real `perform_later`
line for line (`job = job_or_instantiate(...)`, `job.enqueue`, `enqueue_result`) with the queue
between the two ends collapsed. One instantiation, and the job returned is the job that received
the arguments.

Written once on the base class, the reopen is shared by every job, so its own `*args` receives
every enqueue site in the app. Each job's `perform` takes only its own:
`RbsInfer::Inference::InheritedForwards` reads a forward the base class makes transparently (rest
and keyrest, splatted, nothing else) to a method the subclass implements, and counts
`MyJob.perform_later(...)` as a call site of `MyJob#perform`, keeping the receiver
(felixefelip/rbs_infer#331). Nothing in it names ActiveJob; `example65` is the same shape in plain
Ruby.

**ActionText runtime generator** — writes one file: ActionText's own
`has_rich_text`, sliced from the installed gem. `has_rich_text :content` defines three
ordinary methods plus one `has_one`; the `has_one` is a reflection, so rbs_rails types it,
but the three methods are written by `class_eval` on a heredoc **string**, and no static
reader sees inside one (`ClassEvalExpander` desugars the *block* form; felixefelip/steep#135
declines the string form for the same reason). So `post.content` is not `untyped` today — it
is a `NoMethodError`: the method does not exist for the checker at all.

Nothing was missing but the source, and the source ships in a gem — the same thing the AR
runtime's Concern transcription found for `included do … end`. What the macro writes at each
call site is then a question about a VALUE, and this project answers those with the type
machinery: with the string-literal work of #345 in place, a specialized body types `name` as
`:content`, an interpolation over literals folds, and the folded literal *is* the source.
`steep check` records it per call site in `sig/generated/.steep_string_evals.yml`
(felixefelip/steep#169), and `RbsInfer::Project::StringEvalMacroExpander` places it in the
class that made the call — so which branch of the macro runs, and what an omitted keyword
defaults to, are decided by narrowing rather than by a second reader of the macro.

What it places is written as checked Ruby, one file per file that makes such calls
(`RbsInfer::Project::StringEvalSources`, under `sig/generated/steep_string_evals/`, on every
`--output` run). The methods exist at run time, so their bodies are part of the program: a
Steepfile's `check "sig/**/*.rb"` reads them, so `steep check` checks them, infers their
preconditions and narrows on them, and this pipeline reads the same file for their RBS.

That expander is core, not a Rails feature: `class_eval` of an interpolated string is a
plain-Ruby idiom, so an app that writes the same shape in its own concern gets the same
treatment with no generator at all. The per-model accessors are therefore **inferred**, not
generated, and land in the RBS of the file that writes them down
(`sig/generated/steep_string_evals/app/models/article.rb`):

```rbs
class Article
  def content: () -> ActionText::RichText
  def content?: () -> bool
end
```

`content` because `rich_text_content || build_rich_text_content` is the union of rbs_rails'
nilable reader and its non-nilable builder; `content?` because `.present?` is. Neither the
generator nor the emitted file states a type — the one annotation in it is
`# @rbs_infer no-signature`, which says this file declares none: gem_rbs_collection already
declares `has_rich_text`, accurately, and it is that declaration's `Symbol` that keeps the
call site's `:content` a literal all the way into the heredoc. Runs after rbs_rails, which
supplies the reader and the builder, and one `steep check` ahead of the run that reads it —
the same loop every other sidecar already lives in.

*Scope:* the app-side accessors. `ActionText::RichText`'s own methods (`to_plain_text`,
`to_trix_html`, the `delegate`s to `body`) are equally plain Ruby and equally
transcribable, but they all read `body`, which rbs_rails types `::String?` — the column
type — rather than `::ActionText::Content`, because its serializer handling special-cases
only JSON/Array/Hash coders. Transcribing them before that is fixed would emit bodies that
report an error instead of a type, so that half waits on the rbs_rails coder fix.

**ActiveSupport runtime generator** — writes one file: `Module#delegate`,
`Module#delegate_missing_to` and the `ActiveSupport::Delegation` they hand their
arguments to, sliced from the installed gem. It replaced a reader in the core
(`ClassMemberCollector#extract_delegates`), which was an ActiveSupport concept in
`lib/rbs_infer/inference/` and guessed what the gem decides: the receiver's class
by capitalizing the reader's name, nothing at all for `to: :@ivar` or
`to: SomeModule` (felixefelip/rbs_infer#355).

`delegate :email, to: :user` defines its method by `module_eval` on a string the
macro builds, so it takes the same path as `has_rich_text`: the checker folds the
string at each call site (felixefelip/steep#171) and
`Project::StringEvalMacroExpander` places it. The method it writes is
`def email(...); _ = user; _.email(...); …; end`, and a method whose parameter
list is `...` takes the parameters of the method it forwards to — which the
checker resolves through `user`'s type (`ForwardedParametersResolver`, core and
framework-agnostic). Where `user` may be nil the checker rejects the call (the
body's `NoMethod` is the precondition, `requires: not_nil self.user`, Steep
infers), and the method is typed as any call on a nilable reader is: the nil
branch raises, a `NoMethodError` is `bot`, and `T | bot` is `T`. `_` is read
as the `user` it holds, by the checker's own rule for when a local IS a reader
(`Steep::Contracts::AliasResolver.local_aliases`), and a `rescue` that only
raises adds no value. The one annotation in the file is
`# @rbs_infer |...` on each macro: the signature inferred from the app's call
sites goes ahead of gem_rbs_collection's `(*untyped …)`, whose `untyped` would
otherwise stop the call site's literals from reaching the body.

The same generator writes `class_attribute.rb` (`Class#class_attribute` and its
`ActiveSupport::ClassAttribute` store) and `inflector.rb`: `String#singularize`,
`camelize`, `demodulize`, `constantize` and `safe_constantize`, the `Inflector`
methods they run, the `Inflections` store they read and the English rules
ActiveSupport loads into it, so a macro that names a method
`"#{name.to_s.singularize}_ids"` is folded by the gem's own rules, and Active
Record's `compute_type` finds a model class the way the gem does. Every `def`
in `inflector.rb` is marked `# @rbs_infer |...`, since gem_rbs_collection
declares them all.

It also writes `i18n.rb`: `I18n.fallbacks` and the `I18n::Locale` files it loads,
which the inflector runs to find a locale's rules. The chain does not fold yet,
so what `I18n.fallbacks[locale]` answers is still `untyped`.

**concurrent-ruby runtime generator** — writes, verbatim, every file of the
installed concurrent-ruby that `require "concurrent/map"` loads, measured in a
fresh interpreter. gem_rbs_collection declares `Concurrent::Map[K, V]` flat, with
no backend and no bodies, so a memo kept in one (ActiveSupport's inflections)
could not be followed. `map.rb` picks its backend with
`case when Concurrent.on_cruby?`, which is why the files are measured rather than
listed: the checker folds `RUBY_ENGINE` and resolves `Map`'s superclass the same
way the interpreter did. Each `def` is marked `# @rbs_infer |...`, because
gem_rbs_collection already declares `Map`'s methods and a second plain
declaration would take the environment down; the core keeps the mark only where
another signature declares the method.

**View runtime generator** — emits *pseudo-code* (one plain `.rb` per
`app/views/**/*.{html,turbo_stream}.erb`) modelling what ActionView does at render time, so
the analyzer derives each view's RBS the same way it derives any other class's. Per template
it emits a class named by the ERB convention (`ERBPostsShow`, `ERBPartialPostsForm`) taking
the ivars the template reads — or, for a partial, its locals — as keyword arguments, plus a
`render` hosting one constructor call per partial the template renders. Because each render
is a real call site, the type flows `action -> view ivar -> partial local` through the
ordinary pipeline instead of being computed by the generator: a partial rendered from two
actions gets each path's type rather than a union over every call site in the app. Renders
inside an iteration (and `collection:`) are re-emitted AS the loop, so the element type comes
from the pipeline too.

## Layout

```
bin/rbs_infer                                # CLI
lib/rbs_infer/
  analyzer.rb                                # orchestrator
  class_member_collector.rb, def_collector.rb, ...
  rbs_builder.rb, type_merger.rb             # RBS assembly
  rbs_type_lookup.rb, method_type_resolver.rb,
  rbs_definition_resolver.rb, steep_bridge.rb # cross-call resolution via RBS/Steep
  string_eval_macro_expander.rb,
  string_eval_sidecar.rb,
  string_eval_sources.rb                     # `class_eval "def #{name}"`, placed per call site, written as checked Ruby
  parse_cache.rb, file_index.rb,
  source_index.rb, caller_file_cache.rb      # caches that drive perf
  railtie.rb                                 # auto-registers rake tasks
  extensions/
    enumerize/                               # Enumerize generator
    rails/
      custom_generator.rb                    # ApplicationController / ActionViewContext
      erb_caller_resolver.rb                 # helpers ↔ ERB call-sites
      views/                                 # view-runtime pseudo-code
      controllers/                           # controller-runtime pseudo-code
      action_text/                           # has_rich_text, sliced from the gem
      active_support/                        # delegate, sliced from the gem
spec/
  dummy/                                     # Rails 8 dummy app used by integration suite
  integration/rails_dummy_spec.rb            # snapshot tests vs spec/expectations/
  expectations/                              # checked-in expected RBS output
  lib/rbs_infer/                             # unit specs
docs/tasks/                                  # design notes / open work
```

## Development workflow

The `spec/dummy/` Rails 8 app is the integration playground. Most work consists of:
1. Add/modify fixtures under `spec/dummy/app/`.
2. Regenerate the relevant snapshots.
3. Run `bundle exec rspec spec/integration/`.
4. Optionally run `steep check` inside the dummy to validate generated RBS against real source.

### Makefile shortcuts (run at the repo root)

```bash
make rbs_infer            # run rbs_infer on spec/dummy/app/models/
make rbs_models           # alias of above
make rbs_controllers      # spec/dummy/app/controllers/
make rbs_services         # spec/dummy/app/services/
make rbs_helpers          # spec/dummy/app/helpers/

make rbs_rails_generator  # cd spec/dummy && rake rbs_rails:all
make rbs_rails_custom     # ApplicationController + ActionViewContext
make rbs_infer_enumerize  # rake rbs_infer:enumerize:all
make rbs_infer_devise     # rake rbs_infer:devise:all (after rbs_rails_generator)
make rbs_generators_all   # every generator above, in order

make test                 # bundle exec rspec
make lint                 # bundle exec rubocop (double-quoted strings; debt in .rubocop_todo.yml)
make steep                # STEEP_ERB_CONVENTION=1 STEEP_MODULE_CONVENTION=1 steep check
make dummy_fixpoint       # steep check --jobs 2 -> make rbs_infer, until spec/dummy/sig stops changing (ROUNDS=6, logs in tmp/dummy-fixpoint/)
STEEP_RUST=../steep make dummy_fixpoint  # same loop, checked by steep's Rust port (rust/target/release/steep_check)
```

### Snapshot tests

`spec/integration/rails_dummy_spec.rb` calls `RbsInfer::Analyzer` (and the extension generators) against the dummy app and compares the output against checked-in expectations under `spec/expectations/`. To regenerate after an intentional change:

```bash
UPDATE_EXPECTATIONS=1 bundle exec rspec spec/integration/
```

Review the resulting diff against the previous expectation before committing.

`spec/integration/expanded_source_spec.rb` pins the other half: the *expanded view*
(`spec/expectations/expanded/`), which is the pipeline's actual input for every file a
macro touches. It asserts both the set of sources an expander rewrites and what each one
becomes — an expander can change its output without moving any emitted RBS, and that
would otherwise go unnoticed. Same `UPDATE_EXPECTATIONS=1` workflow.

### Coverage

`CI=1 bundle exec rspec` measures line and branch coverage of `lib/` with
SimpleCov, into `coverage/` (`bundle exec simplecov open` for the HTML report,
`bundle exec simplecov uncovered` for the least covered files); without `CI`
the suite runs unmeasured. Code the suite runs in a subprocess — `rbs_infer`
and `steep check` on the dummy, the scenario projects — is not measured. In CI
it is a result of its own: the `coverage` job is named after the totals, fails
when lines or branches fall under their minimum (`MIN_LINE_COVERAGE`,
`MIN_BRANCH_COVERAGE` in `.github/workflows/test.yml`) and, on a pull request,
annotates the changed lines no example runs.

### Unit specs

```bash
bundle exec rspec spec/lib/                  # all unit specs
bundle exec rspec spec/lib/rbs_infer/analyzer_spec.rb
```

## Steep integration

`RbsInfer::Signatures::SteepEnvironment` keeps a long-lived Steep environment loaded so the analyzer can resolve method return types against existing RBS (stdlib, gems, Rails, your own previously-generated `sig/`). When `--output` regenerates files, `SteepEnvironment.reset!` is called between dependency levels so each pass sees the previously-emitted RBS. This is what lets call-chains across files converge in `--max-passes` iterations.

Everything derived from that environment hangs off it and is invalidated with it: `SteepBridge` shares its type-check results and its sidecar stores (`Steep::Contracts` / `Postconditions` / `Callbacks`) in a bucket keyed by the environment's identity, so one `reset!` drops the lot and no cache can outlive the RBS it was computed against.

`RBS_INFER_BRIDGE` picks who answers the bridge's queries: `ruby` (the default), `rust` (steep's Rust port, loaded from the `steep_ext.so` named by `RBS_INFER_STEEP_EXT`), or `compare`, where Ruby answers and every answer the port gives otherwise is logged to `RBS_INFER_BRIDGE_LOG` (stderr without it). The port answers the queries read off a typing's nodes (`all_expression_types`, `local_var_types_per_method`, `local_var_read_types`, `constant_types`, `unreachable_branch_ranges`) the sidecar reads (`callback_self_types`, `postcondition_established_ivars`, `argument_entry_partitions`, `unreached_definitions`) the return types (`method_return_types`, `method_return_types_by_kind`) the type relations (`accepts?`, `refinement?`, `literal_refinement?`) and the queries that walk a checked source (`forwarded_call_targets`, `forwarded_block_requirements`, `handed_block_params`, `stored_block_self_types`, `ivar_write_types`, `ivar_write_types_per_method`, `with_stored_keys`, `class_variable_types`) and the postconditions inferrer's entries (`postcondition_inferred_entries`) so far (felixefelip/steep#929).

## Performance

The hot paths are file parsing and RBS lookups. Caches that materially affect throughput:

- `RbsInfer::ParseCache` — memoizes `Prism.parse` per file.
- `RbsInfer::FileIndex` — O(1) file lookup by class path.
- `RbsInfer::SourceIndex` — class → defining file pre-built from a single sweep.
- Per-file RBS declaration index — avoids re-running `RBS::Parser.parse_signature` for repeated class lookups in the same file.

See `docs/tasks/performance_optimizations.md` for measured results and rejected approaches.

## Design notes / open work

`docs/tasks/` holds plans and gap analyses:

- [`type_inference_gaps.md`](docs/tasks/type_inference_gaps.md) — patterns the analyzer still misses (constant receivers, `||`/`||=`, ternaries, comparison results, etc.), with a coverage matrix and prioritized implementation order. Appendix covers per-gem coverage (e.g. CarrierWave).
- [`enumerize_generator_gaps.md`](docs/tasks/enumerize_generator_gaps.md) + [`enumerize_class_accessors_and_modules.md`](docs/tasks/enumerize_class_accessors_and_modules.md) — pending enumerize work.
- [`erb_type_convention.md`](docs/tasks/erb_type_convention.md), [`helper_type_convention.md`](docs/tasks/helper_type_convention.md) — Rails view/helper conventions.
- [`carrierwave_mount_uploader_generator.md`](docs/tasks/carrierwave_mount_uploader_generator.md) — proposed generator for `mount_uploader`.
- [`steep_integration_plan.md`](docs/tasks/steep_integration_plan.md), [`steep_inspired_improvements.md`](docs/tasks/steep_inspired_improvements.md), [`rbs_based_type_resolution.md`](docs/tasks/rbs_based_type_resolution.md) — how the Steep dependency works and what we still want from it.
- [`performance_optimizations.md`](docs/tasks/performance_optimizations.md) — perf playbook.

## License

MIT — see [LICENSE.txt](LICENSE.txt).
