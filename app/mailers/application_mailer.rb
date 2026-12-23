class ApplicationMailer < ActionMailer::Base
  default from: -> { ENV.fetch("MAILER_FROM_ADDRESS", "Mark My Spots <postmaster@sandbox0cbd6eca1add40c9abe424af1d9e275f.mailgun.org>") }
  layout "mailer"
end
