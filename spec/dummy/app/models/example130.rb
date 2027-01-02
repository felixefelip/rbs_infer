# A class that looks up, in a cache of its own, which class to build. The cache
# is filled by an `inherited` hook that only a module the superclass extends
# defines, the shape of `ActiveRecord::Delegation::DelegateCache`
# (felixefelip/rbs_infer#746).
class Example130
  module TicketCache
    def ticket_class(ticket) = @ticket_classes[ticket]

    def fill_ticket_classes
      @ticket_classes = ticket_classes = {}
      [Ticket].each { |ticket| ticket_classes[ticket] = const_set(:OwnTicket, Class.new(ticket)) }
    end

    def inherited(event)
      event.fill_ticket_classes
      super
    end
  end

  class Event
    extend TicketCache

    def self.upcoming = [allocate]
  end

  class Ticket
    def self.issue(event, ...) = event.ticket_class(self).new(event, ...)

    def initialize(event, seller)
      @event = event
      @seller = seller
    end

    def admits = @seller.on_sale.first
  end

  class Concert < Event
  end

  class Play < Event
  end

  class Seller
    def initialize(event)
      @event = event
    end

    def sell = Ticket.issue(@event, self)

    def on_sale = @event.upcoming
  end

  def self.concert = Seller.new(Concert).sell.admits

  def self.play = Seller.new(Play).sell.admits
end
