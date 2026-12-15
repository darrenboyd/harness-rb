# A person who may sign in to the pages.
#
# Accounts are made by whoever has a shell on the deployment (bin/rails harness:user). There is
# no sign-up page, and no password reset by email: the harness sends no mail.
class User < ApplicationRecord
  has_secure_password
  has_many :sessions, dependent: :destroy

  normalizes :email_address, with: -> { it.strip.downcase }
  validates :email_address, presence: true, uniqueness: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :password, length: { minimum: 12 }, allow_nil: true

  # Makes the account, or gives an existing one a new password and signs it out everywhere.
  # Returns the password, which is kept nowhere else.
  def self.issue(email_address)
    password = SecureRandom.base58(24)
    user = find_or_initialize_by(email_address: normalize_value_for(:email_address, email_address))
    transaction do
      user.update!(password:)
      user.sessions.destroy_all
    end
    [ user, password ]
  end
end
