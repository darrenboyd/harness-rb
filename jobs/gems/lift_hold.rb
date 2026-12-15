# frozen_string_literal: true

# Remove the version requirement from one gem's line in the Gemfile: `gem "prism", "< 2"` becomes
# `gem "prism"`. A fixed edit made by the harness, so that lifting a hold doesn't need a model.
#
#   ruby lift_hold.rb <gem>     (run in the repository root)

name = ARGV.fetch(0)
line = /^(\s*gem\s+["']#{Regexp.escape(name)}["'])\s*,\s*["'][^"']*["']/
gemfile = File.read("Gemfile")
abort "no version requirement found for #{name}" unless gemfile.match?(line)
File.write("Gemfile", gemfile.sub(line, '\1'))
