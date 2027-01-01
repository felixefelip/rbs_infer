# An owner that hands itself to the proxy it builds, which reads its records
# back from the owner, the shape of `CollectionProxy#load_target`
# (felixefelip/steep#971). The mood is written after the proxy is built, so
# what the proxy reads of it is its declared type.
class Example129
  class Novel
    def self.shelve = [allocate]
  end

  class Comic
    def self.shelve = [allocate]
  end

  class Display
    def initialize(librarian)
      @librarian = librarian
    end

    def front = volumes.first

    def volumes = @librarian.fetch_volumes

    def mood = @librarian.mood
  end

  class Librarian
    attr_reader :mood

    def initialize(genre)
      @genre = genre
      @mood = :calm
      @display = nil
    end

    def display = @display ||= Display.new(self)

    def fetch_volumes = @genre.shelve

    def hurry
      @mood = :rushed
      display
    end
  end

  def self.novel = Librarian.new(Novel).display.front

  def self.comic = Librarian.new(Comic).display.front

  def self.mood_after_hurrying
    librarian = Librarian.new(Novel)
    display = librarian.display
    librarian.hurry
    display.mood
  end
end

Example129.mood_after_hurrying
