# A collection that loads its records into an ivar on first use, and a
# subclass of it that asks an association for them, which builds another
# collection: the shape of `ActiveRecord::Relation`, `CollectionProxy` and
# `CollectionAssociation` (felixefelip/rbs_infer#750).
class Example132
  class Base
    def self.load_rows(rows, &block)
      return [] if rows.empty?

      rows.map { |row| build_one(self, row, &block) }
    end

    def self.build_one(row_class, row, &) = row_class.allocate.read_from(row, &)

    def read_from(row)
      @row = row
      yield self if block_given?
      self
    end
  end

  class Comment < Base; end
  class Tag < Base; end

  class Relation
    attr_reader :model, :loaded

    def initialize(model)
      @model = model
      @loaded = false
      @records = nil
      @rows_by_position = nil
    end

    def first = find_nth(0)

    def records
      load
      @records
    end

    def load
      unless loaded
        @records = exec_queries
        @loaded = true
      end
      self
    end

    def find_nth(index)
      @rows_by_position ||= {}
      @rows_by_position[index] ||= find_nth_with_limit(index, 1).first
    end

    def find_nth_with_limit(index, limit) = records[index, limit] || []
    def exec_queries = model.load_rows([{ "id" => "1" }]).freeze
  end

  class Proxy < Relation
    def initialize(row_class, association)
      @association = association
      super(row_class)
    end

    def loaded = @association.loaded
    def load_target = @association.load_target
    def records = load_target
    def exec_queries = load_target
  end

  class Association
    attr_reader :row_class, :loaded

    def initialize(row_class)
      @row_class = row_class
      @loaded = false
      @target = []
    end

    def load_target
      @target = find_target unless loaded
      @loaded = true
      @target
    end

    def find_target = Relation.new(row_class).records
    def rows = Proxy.new(row_class, self)
  end

  def self.comment = Association.new(Comment).rows.first
  def self.tag = Association.new(Tag).rows.first
end
