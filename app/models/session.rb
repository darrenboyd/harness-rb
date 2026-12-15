# One browser's sign-in. The browser holds this row's id in a signed cookie, and the row is what
# counts: deleting it signs the browser out.
class Session < ApplicationRecord
  LASTS = 30.days

  belongs_to :user

  scope :current, -> { where(created_at: LASTS.ago..) }
end
