class ApplicationMailer < ActionMailer::Base
  default from: -> { ENV.fetch("MAILER_FROM_ADDRESS", "Mark My Spots <markmyspots.dpdns.org@gmail.com>") }
  layout "mailer"
end
