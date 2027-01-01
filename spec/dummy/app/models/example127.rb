# The records a relation loads once and keeps, the shape of
# `ActiveRecord::Relation#first` (felixefelip/steep#967). `@records` is one
# array per model and `@offsets` a memo by position, so what each relation
# answers depends on the model it was created with.
class Example127
  class Row
    def self.load_rows(count)
      return [] if count.zero?

      Array.new(count) { allocate }
    end
  end

  class Invoice < Row
  end

  class Receipt < Row
  end

  class Listing
    attr_reader :source

    def initialize(source)
      @source = source
      @records = nil
      @offsets = nil
    end

    def first = find_nth(0)

    def records
      @records ||= source.load_rows(3)
    end

    private

    def find_nth(index)
      @offsets ||= {}
      @offsets[index] ||= records[index]
    end
  end

  def self.first_invoice = Listing.new(Invoice).first

  def self.first_receipt = Listing.new(Receipt).first
end
