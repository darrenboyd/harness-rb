# frozen_string_literal: true

require "yaml"
require "json"

# What a project says about itself, read from the `.harness.yml` in a fresh clone of its main
# branch: how to set it up, which checks say it works, which gems are never to be attempted, and
# what a green result doesn't tell a reviewer.
#
#   setup: bundle install && bin/rails db:prepare
#   checks:
#     rspec: bundle exec rspec
#     audit: bin/bundler-audit check     # the check named `audit` is the advisory check
#   sensitive: [anthropic]
#   alone: [pg]                         # always its own pull request, never in the batch
#   not_verified:
#     - External services (they are stubbed)
#
# It is in the repo so that a change to the rules is a reviewed pull request there. What the
# harness allows the project (budgets, the image, how many pull requests, whether it may push)
# is not in this file: that stays in the control plane.
#
# The file is data from outside, read on the trusted side. It is parsed, never run here: the
# commands in it only ever run inside a worker container. A file that isn't exactly the expected
# shape stops the project's work; nothing is guessed.
module ProjectConfig
  Invalid = Class.new(StandardError)

  FILE = ".harness.yml"
  KEYS = %w[setup checks sensitive alone not_verified].freeze

  module_function

  # clone: a checkout of the project's main branch. A repo with no file is not worked at all:
  # without it the harness would be guessing which gems the project considers too risky.
  def load(clone)
    path = File.join(clone, FILE)
    raise Invalid, "it has no #{FILE} on its main branch" unless File.exist?(path) || File.symlink?(path)
    raise Invalid, "#{FILE} is a link, not a file" if File.symlink?(path)
    raise Invalid, "#{FILE} is larger than 20 KB" if File.size(path) > 20_000

    parse(File.read(path))
  end

  def parse(text)
    data = begin
      YAML.safe_load(text) # no aliases, no objects: plain strings, lists and mappings only
    rescue Psych::Exception => e
      raise Invalid, "#{FILE} is not valid YAML: #{e.message}"
    end
    raise Invalid, "#{FILE} must be a mapping of settings" unless data.is_a?(Hash)
    unknown = data.keys.map(&:to_s) - KEYS
    raise Invalid, "#{FILE} has settings the harness doesn't know: #{unknown.join(", ")}" if unknown.any?

    checks = data.fetch("checks") { raise Invalid, "#{FILE} names no checks" }
    raise Invalid, "checks must be a mapping of name to command, with at least one" unless checks.is_a?(Hash) && checks.any?
    checks.each do |check, command|
      raise Invalid, "check name #{check.inspect} must be lowercase letters, digits and underscores" unless check.is_a?(String) && check.match?(/\A[a-z][a-z0-9_]{0,30}\z/)
      line!("the #{check} check", command)
    end

    {
      "setup" => line!("setup", data["setup"]),
      "checks" => checks.map { |check, command| { "name" => check, "command" => command } },
      "sensitive" => list!("sensitive", data.fetch("sensitive", []) || []) { |gem| gem.match?(/\A[A-Za-z0-9_.-]+\z/) },
      "alone" => list!("alone", data.fetch("alone", []) || []) { |gem| gem.match?(/\A[A-Za-z0-9_.-]+\z/) },
      # These lines are printed in pull requests, where the harness also keeps hidden markers of
      # its own, so a note may not contain a comment.
      "not_verified" => list!("not_verified", data.fetch("not_verified", []) || []) { |note| !note.include?("<!--") && !note.include?("\n") && note.size <= 200 }
    }
  end

  def line!(what, value)
    ok = value.is_a?(String) && !value.strip.empty? && !value.include?("\n") && value.size <= 300
    ok ? value : raise(Invalid, "#{what} must be one line of text, at most 300 characters")
  end

  def list!(what, value, &valid)
    ok = value.is_a?(Array) && value.all? { |item| item.is_a?(String) && valid.(item) }
    ok ? value : raise(Invalid, "#{what} must be a list of plain one-line strings")
  end
end
