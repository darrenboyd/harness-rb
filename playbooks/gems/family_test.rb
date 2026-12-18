# frozen_string_literal: true

#   ruby playbooks/gems/family_test.rb

require "minitest/autorun"
require_relative "family"

class FamilyTest < Minitest::Test
  def lock(gems) = "GEM\n  remote: https://rubygems.org/\n  specs:\n#{gems.map { |name, needs| "    #{name} (1.0.0)\n#{needs.map { |n| "      #{n} (~> 1.0)\n" }.join}" }.join}\nDEPENDENCIES\n  rspec-core\n"

  def families(gems) = Family.all(lock(gems)).group_by(&:last).values.map { |pairs| pairs.map(&:first).sort }.sort

  def test_gems_of_one_name_that_need_a_third_are_a_family
    assert_equal [%w[rspec-core rspec-mocks rspec-support]], families("rspec-core" => %w[rspec-support], "rspec-mocks" => %w[diff-lcs rspec-support], "rspec-support" => [], "diff-lcs" => [])
  end

  def test_a_gem_and_its_extension_are_a_family
    assert_equal [%w[phlex phlex-rails]], families("phlex" => %w[refract], "phlex-rails" => %w[phlex railties], "refract" => [], "railties" => [])
  end

  def test_the_same_word_is_not_enough
    assert_empty families("solid_queue" => %w[railties], "solid_cache" => %w[railties], "railties" => [])
    assert_equal [%w[net-imap net-protocol], %w[net-scp net-ssh]], families("net-imap" => %w[net-protocol], "net-protocol" => [], "net-scp" => %w[net-ssh], "net-ssh" => [])
  end

  def test_a_link_is_not_enough
    assert_empty families("rails_semantic_logger" => %w[semantic_logger], "semantic_logger" => [])
  end
end
