# A string `class_eval` on a module the class builds and includes —
# felixefelip/steep#208, the shape Active Record defines association readers
# with (`generated_association_methods.class_eval "def #{name}; …"`).
#
# `generated_methods` builds `<self>::GeneratedMethods` with
# `const_set(:GeneratedMethods, Module.new)`, includes it, and memoizes it.
# `define_reader` evaluates its string on that module; `define_reader_on_self`
# evaluates the same string on `self`, as the control.
#
# What `define_reader :size` does in `Widget` includes what `generated_methods`
# does there, on the same `self`: `const_set` declares `Widget::GeneratedMethods`
# and `include` puts it among `Widget`'s ancestors. Once declared, the module is
# what `generated_methods` answers on `Widget`, so the eval lands in it, and
# `size`/`weight` are defined there, beside the control's `color`/`shape`.
#
# `generated_methods` reads `() -> singleton(Example89::Widget::GeneratedMethods)`:
# `Widget` is the one class it runs on, and the body says so (#715).
#
# Nothing here states a type.
module Example89
  class Base
    def self.generated_methods
      @generated_methods ||= begin
        mod = const_set(:GeneratedMethods, Module.new)
        include mod
        mod
      end
    end

    def self.define_reader(name)
      generated_methods.class_eval "def #{name}; 1; end"
    end

    def self.define_reader_on_self(name)
      class_eval "def #{name}; 1; end"
    end
  end

  class Widget < Base
    define_reader :size
    define_reader :weight
    define_reader_on_self :color
    define_reader_on_self :shape
  end

  class Use
    def self.size = Widget.new.size
    def self.weight = Widget.new.weight
    def self.color = Widget.new.color
  end
end
