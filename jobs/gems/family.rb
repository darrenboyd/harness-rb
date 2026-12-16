# frozen_string_literal: true

require_relative "main_moved"

# Which gems belong together: made to work with each other, usually by the same people, and best
# upgraded and reviewed as one change. rspec-core and rspec-mocks are, though each accepts a range
# of the other's versions and bundler would move them one at a time.
#
# Two things have to be true. Their names start with the same word, and the lockfile links them:
# one needs the other, or both need a third gem of that name, and so on. The name alone would
# join gems that only share a word, such as solid_queue and solid_cache. The link alone would join
# half the lockfile.
module Family
  module_function

  # { "rspec-core" => "rspec-core+rspec-mocks+rspec-support", ... } for every gem in a lockfile
  # that has a family. The name of a family is its members, so two of the same word stay apart.
  def all(lockfile)
    needs = MainMoved.parse(lockfile).then { |lock| lock[:versions].to_h { |name, _| [name, lock[:needs][name].to_a] } }
    needs.keys.group_by { |name| name[/\A[^-_]+/] }.each_value.with_object({}) do |names, families|
      until names.empty?
        members = linked(names.first, names, needs)
        names -= members
        members.each { |name| families[name] = members.sort.join("+") } if members.size > 1
      end
    end
  end

  # Every gem among `names` that can be reached from one of them, in either direction.
  def linked(name, names, needs)
    found = [name]
    found.each { |a| found.concat(names.select { |b| !found.include?(b) && (needs[a].include?(b) || needs[b].include?(a)) }) }
    found
  end
end
