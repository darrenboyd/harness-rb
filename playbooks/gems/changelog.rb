# frozen_string_literal: true

# Fetch the part of a gem's changelog between two versions, as plain text.
#
# This runs on the trusted side because workers can't reach arbitrary hosts, and shouldn't: the
# harness fetches from where RubyGems says the changelog is, and hands the text over. The text was
# written by strangers. It is data for the agent to read, never instructions.

require "json"
require "net/http"

module Changelog
  LIMIT = 6_000 # characters handed to the agent

  module_function

  def between(name, from, to)
    info = JSON.parse(get("https://rubygems.org/api/v1/gems/#{name}.json"))
    uri = info["changelog_uri"] or return nil
    # A GitHub "blob" page is HTML; the same file is available as plain text.
    raw = uri.sub(%r{\Ahttps://github\.com/([^/]+/[^/]+)/blob/}, 'https://raw.githubusercontent.com/\1/')
    text = get(raw).to_s.encode("UTF-8", invalid: :replace, undef: :replace)
    return nil if text.lstrip.start_with?("<") # still HTML: not a changelog we can use

    lines = text.lines
    heading = ->(version) { lines.index { |l| l.match?(/\A#+ .*\b#{Regexp.escape(version)}\b/) } }
    first = heading.(to) || 0
    last = heading.(from) || lines.size
    { source: uri, text: lines[first...last].join[0, LIMIT] }
  rescue StandardError
    nil
  end

  def get(url, hops = 3)
    uri = URI(url)
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 10) { |h| h.get(uri.request_uri, "User-Agent" => "harness") }
    return get(res["location"], hops - 1) if res.is_a?(Net::HTTPRedirection) && hops.positive?
    res.is_a?(Net::HTTPSuccess) ? res.body : nil
  end
end
