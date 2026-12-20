# Who is making this request.
class Current < ActiveSupport::CurrentAttributes
  attribute :session, :public_names
  delegate :user, to: :session, allow_nil: true
end
