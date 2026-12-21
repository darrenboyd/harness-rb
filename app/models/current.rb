# Who is making this request, and whether it is reading the sample harness.
class Current < ActiveSupport::CurrentAttributes
  attribute :session, :public_names, :sample
  delegate :user, to: :session, allow_nil: true
end
