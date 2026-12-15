# frozen_string_literal: true

# A work item's state as a small coloured label.
#
#   render Components::StateBadge.new("in_review")
class Components::StateBadge < Components::Base
  VARIANTS = {
    "queued" => "bg-idle text-idle-ink",
    "running" => "bg-active text-active-ink",
    "in_review" => "bg-active text-active-ink",
    "merged" => "bg-notice text-notice-ink",
    "needs_human" => "bg-alert text-alert-ink",
    "abandoned" => "bg-idle text-muted"
  }.freeze

  def initialize(state)
    @state = state
  end

  def view_template
    span(class: "inline-block rounded-full px-2 py-0.5 text-xs font-medium #{VARIANTS.fetch(@state)}") { @state.tr("_", " ") }
  end
end
