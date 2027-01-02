# A cached class lookup that two classes share, one inheriting from the other,
# whose constructors take different arguments. `issue` passes on with `...`
# what each one takes, the shape of `ActiveRecord::Delegation::ClassMethods#create`
# behind `Relation` and `CollectionProxy` (felixefelip/rbs_infer#749).
class Example131
  module BadgeCache
    def badge_class(badge) = @badge_classes[badge]

    def fill_badge_classes
      @badge_classes = badge_classes = {}
      [Badge, StaffBadge].each do |badge|
        badge_classes[badge] = const_set(badge.name.gsub("::", "_"), Class.new(badge))
      end
    end

    def inherited(venue)
      venue.fill_badge_classes
      super
    end
  end

  module Issues
    def issue(venue, ...) = venue.badge_class(self).new(venue, ...)
  end

  class Venue
    extend BadgeCache

    def self.visits = [allocate]
  end

  class Badge
    extend Issues

    def initialize(venue)
      @venue = venue
    end

    def visits = @venue.visits
  end

  class StaffBadge < Badge
    def initialize(venue, desk)
      @desk = desk
      super(venue)
    end

    def visits = @desk.visits
  end

  class Museum < Venue
  end

  class Theater < Venue
  end

  class Desk
    def initialize(venue)
      @venue = venue
    end

    def staff_badge = StaffBadge.issue(@venue, self)

    def visits = Badge.issue(@venue).visits
  end

  def self.museum_visits = Desk.new(Museum).staff_badge.visits

  def self.theater_visits = Desk.new(Theater).staff_badge.visits
end
