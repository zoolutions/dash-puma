# frozen_string_literal: true

module Dash
  module Puma
    # Puts the queue-time middleware first, so the stamp is read before any
    # other middleware spends time on the request.
    class Railtie < ::Rails::Railtie
      initializer "dash_puma.queue_time" do |app|
        # Rails applies moves after all inserts. Register ours on the Railtie
        # stack so the application's own moves and deletes still run last.
        stack = app.config.app_middleware
        stack.insert_before 0, Dash::Puma::QueueTime
        stack.move_before 0, Dash::Puma::QueueTime
      end
    end
  end
end
