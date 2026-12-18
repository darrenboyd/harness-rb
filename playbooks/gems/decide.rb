# frozen_string_literal: true

require "time"

# Decide what to do about each candidate today, given what has already been done. This is what
# lets the job run every day: the same inputs give the same decisions, and work that has been
# proposed, refused by a person, or tried and found impossible isn't done again.
#
# Inputs, all plain data:
#   candidates  from a tiered detection file
#   pulls       the harness's pull requests on the repo (gate/pulls.rb): state ("open",
#               "merged", "closed"), number, the keys they answer and the gems they move, and for
#               an open one how far behind main it is, whether main already has what it
#               proposes, whether what main changed could affect it, and whether its branch is
#               still as the harness left it
#   ledger      what earlier runs of the job tried: key => [{ "outcome", "at", "run", "gems" }, ...]
#               (Run.history, from the runs table). A person asking for parked work to be tried
#               again is an entry too, with the outcome "retry": coming after the run that
#               failed, it is what makes the work no longer parked, once.
module Decide
  RETRY_NOT_MOVED_AFTER = 7 * 86_400 # ask bundler again weekly; its answer changes only when other gems do
  OPEN_PULLS_CAP = 3                 # more unreviewed pull requests than this helps nobody; a fix for an advisory is opened anyway

  Decision = Struct.new(:candidates, :action, :reason, :pull) do
    def names = candidates.map { |c| c["name"] }
    def keys = candidates.map { |c| c["key"] }
  end

  # What can be decided, besides the work itself (close, update, refresh, attempt):
  #   wait    it could be done, and a limit holds it back for a later turn
  #   parked  a run tried it and failed, and it waits for a person
  #   report  tier 3: a person should do it, and is told
  #   held    it is behind and can't move yet: the cooldown, a requirement, or bundler won't
  #   skip    it is already taken care of: proposed, moved by another pull request, or turned down

  module_function

  def call(candidates:, pulls:, ledger:, now: Time.now)
    open_pulls = pulls.select { |p| p[:state] == "open" }

    # A pull request main has overtaken is closed: main already has every version it proposes,
    # so nothing it answers is detected any more. Not if its branch was changed by someone
    # else, and not if a person reopened one the harness had closed: they want it open.
    detected = candidates.map { |c| c["key"] }
    closing, open_pulls = open_pulls.partition do |p|
      p[:on_main] && (p[:keys] & detected).empty? && !p[:closed_by_harness] && p[:harness_head] && p[:harness_head] == p[:head]
    end
    close = closing.map do |p|
      Decision.new(p[:moves].map { |name| { "name" => name } }, :close, "##{p[:number]}: main already has what it proposes (#{p[:on_main].join(", ")})", p[:number])
    end

    decisions = candidates.map { |c| Decision.new([c], *one(c, pulls, open_pulls, ledger, now)) }

    # Gems with advisories go together: each one alone would still fail the advisory check
    # because of the others, and no pull request could merge.
    urgent, rest = decisions.partition { |d| d.action == :attempt && d.candidates.first["advisories"].any? }
    urgent = [Decision.new(urgent.flat_map(&:candidates), :attempt, "fixes known advisories; attempted together")] if urgent.size > 1

    # Gems of one family go together: they are made to work with each other, and one review
    # does for all of them (playbooks/gems/family.rb). Not one that is being tried alone because doing
    # them together came to nothing.
    attempts, rest = rest.partition { |d| d.action == :attempt }
    attempts = attempts.group_by { |d| (!alone?(d.candidates.first, ledger) && d.candidates.first["family"]) || d.names.first }.values.map do |ds|
      next ds.first if ds.one?
      Decision.new(ds.flat_map(&:candidates), :attempt, "a family, attempted together: #{ds.map { |d| "#{d.names.first} #{d.reason}" }.join("; ")}")
    end
    rest += attempts

    # A pull request that answers several pieces of work is refreshed, or brought up to date,
    # once, as one piece.
    refresh, rest = rest.partition { |d| %i[refresh update].include?(d.action) }
    refresh = refresh.group_by(&:pull).map { |number, ds| Decision.new(ds.flat_map(&:candidates), ds.first.action, ds.first.reason, number) }

    # Finish what's started before starting anything new. Then lowest risk first, and no more
    # open pull requests than the cap. A refresh opens nothing, so it doesn't count against it,
    # and a pull request about to be closed leaves its place free. A fix for an advisory is
    # attempted whatever is open: the cap is there so pull requests nobody has read don't pile
    # up, and this is the one a person wants however many are waiting. Once open it counts like
    # any other, so ordinary upgrades wait until there is room again.
    ordered = close + refresh + urgent + rest.sort_by { |d| [d.action == :attempt ? 0 : 1, d.candidates.map { |c| c["tier"] || 9 }.max, d.names.first] }
    room = OPEN_PULLS_CAP - open_pulls.size
    ordered.each do |d|
      next unless d.action == :attempt
      if urgent.include?(d) then d.reason += "; past the limit of #{OPEN_PULLS_CAP} open pull requests, because it fixes an advisory" unless room.positive?
      elsif room.positive? then room -= 1
      else d.action, d.reason = :wait, "only #{OPEN_PULLS_CAP} harness pull requests may be open at once"
      end
    end
    ordered
  end

  def one(candidate, pulls, open_pulls, ledger, now)
    key, name = candidate["key"], candidate["name"]
    return [:held, candidate["tier_reasons"].join("; ")] unless candidate["target"]
    return [:report, "tier 3: #{candidate["tier_reasons"].join("; ")}"] if candidate["tier"] == 3

    if (pull = open_pulls.find { |p| p[:keys].include?(key) })
      return refresh(pull, ledger[key]) if pull[:behind].to_i.positive?
      return [:skip, "already proposed in ##{pull[:number]}"]
    end
    if (pull = pulls.find { |p| p[:keys].include?(key) })
      return [:skip, "##{pull[:number]} was closed without merging; not proposing this version again"] if pull[:state] == "closed"
    end
    if (pull = open_pulls.find { |p| p[:moves].include?(name) })
      return [:skip, "##{pull[:number]} already moves it"]
    end

    history = ledger[key] || []
    last = history.last
    return [:attempt, "#{candidate["tier_reasons"].join("; ")}; alone, since #{last["run"]} couldn't do its family together"] if alone?(candidate, ledger)
    case last && last["outcome"]
    when "not_moved"
      wait = RETRY_NOT_MOVED_AFTER - (now - Time.parse(last["at"]))
      return [:held, "bundler wouldn't move it on #{last["at"][0, 10]}; asking again in #{(wait / 86_400).ceil} days"] if wait.positive?
    when "broke", "repair_failed", "refused", "timed_out"
      return [:parked, "#{last["outcome"].tr("_", " ")} in #{last["run"]}; needs a person"]
    when "died" # once is bad luck and is tried again from a clean clone; twice running is a pattern
      return [:parked, "two runs in a row died, the last #{last["run"]}; needs a person"] if history[-2] && history[-2]["outcome"] == "died"
    end
    [:attempt, candidate["tier_reasons"].join("; ")]
  end

  # Was this gem last tried with others of its family, and held up by one of them? All it takes is
  # one that bundler won't move. Then each is tried by itself, once, and what comes of that counts.
  # Gems with advisories aren't: they were together because none can pass alone.
  def alone?(candidate, ledger)
    last = (ledger[candidate["key"]] || []).last
    !last.nil? && last["gems"].to_i > 1 && %w[not_moved refused].include?(last["outcome"]) && candidate["advisories"].empty?
  end

  # An open pull request that main has moved past. Its checks and its evidence describe a main
  # that no longer exists. If what main changed could affect it, the work is done again on the
  # new main. If it can't, bringing the branch up to date is enough: CI runs again on the
  # result, and no container is needed. Either way the branch is left alone unless it is as the
  # harness left it, and a pull request that couldn't be redone last time waits for a person.
  def refresh(pull, history)
    number, behind = pull[:number], "#{pull[:behind]} commit#{"s" unless pull[:behind] == 1} behind main"
    return [:skip, "##{number} is #{behind}, but its branch was changed by someone else; leaving it alone"] unless pull[:harness_head] && pull[:harness_head] == pull[:head]

    last = (history || []).last
    return [:parked, "##{number} is #{behind} and couldn't be redone in #{last["run"]}; needs a person"] if last && last["outcome"] == "refresh_failed"
    # Only a reading that says main's changes can't matter is believed; without one, redo.
    return [:update, "##{number} is #{behind}, and nothing main changed can affect it; bringing its branch up to date", number] if pull[:unaffected] == true
    [:refresh, "##{number} is #{behind}#{", and #{pull[:affected_by]}" if pull[:affected_by]}; doing it again on the new main", number]
  end
end
