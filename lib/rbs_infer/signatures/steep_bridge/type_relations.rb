# frozen_string_literal: true

module RbsInfer
  module Signatures
    class SteepBridge
      # How a signature's type relates to the one Steep gives a body, asked of
      # Steep's own subtyping so the answer cannot drift from its diagnostics.
      #
      # Three-valued on purpose: `nil` is "cannot decide" — no environment, an
      # unparsable type, or a type whose meaning depends on a context this check
      # does not have (`self`/`instance`/`class`, whose referent is the enclosing
      # definition). A caller that corrects a signature on `false` must not
      # correct on `nil`, so the two are never collapsed here.
      module TypeRelations
        # Whether a body typed `value` satisfies a declaration of `declared` —
        # exactly the relation `Ruby::MethodBodyTypeMismatch` reports on.
        def accepts?(declared, value) = relation("accepts", declared, value)

        # Whether `declared` and `value` are the same type up to how exactly it is
        # said, with `value` the strictly more precise of the two:
        # `("name_delete" | "delete")` against `String`, `"name_delete"` against
        # `("name_delete" | "delete")`, `Array["a"]` against `Array[String]`,
        # `["a", "b"]` against `Array[String]`, `false` against `bool`.
        def literal_refinement?(declared, value) = relation("literal_refinement", declared, value)

        # Whether `value` is strictly more precise than `declared`, with `nil`
        # among both or neither: `Integer` against `Numeric`, `String` against
        # `(String | Integer)`, `"a"` against `String`.
        def refinement?(declared, value) = relation("refinement", declared, value)

        private

        def relation(name, declared, value) = session&.relation(name, declared.to_s, value.to_s)
      end
    end
  end
end
