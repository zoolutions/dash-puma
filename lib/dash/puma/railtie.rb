# frozen_string_literal: true

module Dash
  module Puma
    # Puts the queue-time middleware first, so the stamp is read before any
    # other middleware spends time on the request.
    class Railtie < ::Rails::Railtie
      initializer "dash_puma.queue_time" do |app|
        app.config.middleware.insert_before 0, Dash::Puma::QueueTime
      end
    end
  end
end
