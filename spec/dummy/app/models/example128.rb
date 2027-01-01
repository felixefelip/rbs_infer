# A proxy handed its owner, the shape of
# `ActiveRecord::Associations::CollectionAssociation#reader`
# (felixefelip/steep#969). The owner passes itself on through `...`, and the
# class built depends on the source, so what each proxy answers does too.
class Example128
  class Parcel
    def self.shelf_class = ParcelShelf
  end

  class Letter
    def self.shelf_class = LetterShelf
  end

  class Shelf
    attr_reader :stored
    alias kind stored

    def self.open(stored, ...) = stored.shelf_class.new(stored, ...)

    def initialize(stored)
      @stored = stored
    end
  end

  class OwnedShelf < Shelf
    def initialize(stored, keeper, **)
      @keeper = keeper
      super stored
    end
  end

  class ParcelShelf < OwnedShelf
  end

  class LetterShelf < OwnedShelf
  end

  class Keeper
    def initialize(goods)
      @goods = goods
    end

    def shelf = OwnedShelf.open(@goods, self)
  end

  def self.parcels = Keeper.new(Parcel).shelf.stored

  def self.letters = Keeper.new(Letter).shelf.stored

  def self.kind_of_parcels = Keeper.new(Parcel).shelf.kind
end
