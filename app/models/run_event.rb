# One thing that happened in a run. Together, in order, a run's events are its record.
#
# There are two sources, and they aren't equally trustworthy. A harness event is written by
# trusted code about something it did or saw: a script started, a script ended, the outcome. An
# agent event comes from the worker's own event stream: what it said, each tool it used and what
# came back. Agent events say what the agent did; anything the agent says about its work is a
# claim until a harness event backs it.
#
# Events are append-only: written once, never changed, never deleted.
class RunEvent < ApplicationRecord
  SOURCES = %w[harness agent].freeze

  belongs_to :run

  validates :source, inclusion: { in: SOURCES }
  validates :kind, :summary, :at, presence: true

  def readonly? = persisted?
  before_destroy { raise ActiveRecord::ReadOnlyRecord, "run events are append-only" }

  # Turn one line of an agent's event stream (Claude Code's stream-json) into zero or more events,
  # as hashes of kind, summary and data. A line can hold several things: an assistant message may
  # be some text and two tool calls.
  def self.from_agent_line(line)
    event = JSON.parse(line)
    case event["type"]
    when "system"
      return [] unless event["subtype"] == "init"
      [ { kind: "init", summary: "model #{event["model"]}, permission mode #{event["permissionMode"]}, #{Array(event["tools"]).size} tools",
          data: event.slice("model", "permissionMode", "tools") } ]
    when "assistant", "user"
      Array(event.dig("message", "content")).filter_map { part(it) }
    when "result"
      denials = Array(event["permission_denials"]).map do |d|
        { kind: "denied", summary: "#{d["tool_name"]} #{d["tool_input"].to_json.truncate(200)}", data: d.slice("tool_name", "tool_input") }
      end
      denials + [ { kind: "result", data: event.slice("subtype", "num_turns", "total_cost_usd", "duration_ms", "is_error"),
                    summary: format("%s: %s turns, $%.4f, %.0f s", event["subtype"], event["num_turns"], event["total_cost_usd"] || 0, (event["duration_ms"] || 0) / 1000.0) } ]
    else []
    end
  rescue JSON::ParserError
    [ { kind: "unreadable", summary: line.to_s.truncate(200), data: {} } ]
  end

  def self.part(content)
    return { kind: "said", summary: content.truncate(2000), data: {} } if content.is_a?(String)

    case content["type"]
    when "text" then { kind: "said", summary: content["text"].truncate(2000), data: {} }
    when "tool_use" then { kind: "tool_use", summary: "#{content["name"]} #{content["input"].to_json.truncate(300)}", data: content.slice("name", "input") }
    when "tool_result"
      body = content["content"].then { it.is_a?(String) ? it : it.to_json }
      { kind: content["is_error"] ? "tool_error" : "tool_result", summary: body.truncate(600), data: {} }
    end
  end
  private_class_method :part
end
