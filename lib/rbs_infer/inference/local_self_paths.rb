# frozen_string_literal: true

module RbsInfer::Inference
  # The locals of each method that ARE a reader of `self` wherever they are
  # read after their assignment — `_ = user` makes `_` `user` — by the rule the
  # checker's contracts inferrer roots a deref with
  # (`Steep::Contracts::AliasResolver.local_aliases`, felixefelip/steep#203):
  # one assignment, from a reader of `self`, no parameter of that name, no
  # write to the reader in the body.
  #
  # The rule is the checker's, so the two never disagree about what a local
  # is. It runs on the checker's own AST of the SAME source text this pipeline
  # parsed, so a method is matched by name and line, not by a position one
  # side may have shifted.
  module LocalSelfPaths
    module_function

    # `{ [method name, def line] => Set[local name] }`. `path` names the file
    # in the warning below.
    def for(source, path:)
      @cache ||= {}
      @cache[source] ||= compute(source, path)
    end

    def compute(source, path)
      RbsInfer::Signatures::SteepCalls.local_aliases(source, path:)
    rescue ::Parser::SyntaxError, ArgumentError => e
      # The source Prism parsed, refused by the checker's parser (a construct
      # its translation does not take). No local is then read as a reader,
      # which costs types and nothing else — said here, since nothing else
      # shows it. Any other error is a bug, and is left to surface.
      warn "[rbs_infer] could not read the locals of #{path}: #{e.class}: #{e.message}"
      {}
    end
  end
end
