# frozen_string_literal: true

#   ruby playbooks/gems/proposal_test.rb

require "minitest/autorun"
require_relative "proposal"

# What a pull request for several gems is called.
class ProposalTest < Minitest::Test
  def proposal(names)
    moves = names.map { |n| { "name" => n, "from" => "3.13.6", "to" => "3.13.7", "why" => "planned" } } + [{ "name" => "diff-lcs", "from" => "1.0", "to" => "1.1", "why" => "forced" }]
    Proposal.allocate.tap do |p|
      p.instance_variable_set(:@plan, { "gems" => names.map { |n| { "name" => n, "key" => "shop:gem:#{n}:3.13.7", "advisories" => [] } } })
      p.instance_variable_set(:@guards, { "moves" => moves })
    end
  end

  def test_names_every_gem_of_a_family
    two = proposal(%w[phlex phlex-rails])
    assert_equal "Bump phlex from 3.13.6 to 3.13.7 and phlex-rails from 3.13.6 to 3.13.7", two.title
    assert_equal "gem-phlex-3.13.7-phlex-rails-3.13.7", two.topic
    assert_equal %w[shop:gem:phlex:3.13.7 shop:gem:phlex-rails:3.13.7], two.keys
  end

  def test_a_large_family_still_fits
    many, others = [12, 13].map { |n| proposal((1..n).map { |i| "aws-sdk-service#{i}" }) }
    assert_equal "Bump aws-sdk-service1 from 3.13.6 to 3.13.7 and 11 gems that go with it", many.title
    assert_match(/\Agem-aws-sdk-service1-3.13.7-and-11-more-\h{8}\z/, many.topic)
    refute_equal many.topic[-8..], others.topic[-8..]
  end
end
