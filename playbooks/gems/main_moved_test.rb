# frozen_string_literal: true

#   ruby playbooks/gems/main_moved_test.rb

require "minitest/autorun"
require_relative "main_moved"

class MainMovedTest < Minitest::Test
  def lock(gems)
    specs = gems.map { |name, (version, needs)| "    #{name} (#{version})\n" + Array(needs).map { |n| "      #{n} (>= 0)\n" }.join }.join
    "GEM\n  remote: https://rubygems.org/\n  specs:\n#{specs}\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  rails\n\nCHECKSUMS\n  uri (1.0.0) sha256=abc\n"
  end

  BASE = { "rack" => ["3.0.0"], "rack-session" => ["2.0.0", %w[rack]], "puma" => ["6.0.0", %w[nio4r]], "nio4r" => ["2.7.0"],
           "uri" => ["1.0.0"], "pg" => ["1.5.0"], "net-http" => ["0.4.0", %w[uri]] }.freeze

  def reason(main_files: ["Gemfile.lock"], pull_files: ["Gemfile.lock"], moves: ["uri"], main: {}, pull: {})
    asked = false
    result = MainMoved.reason(main_files:, pull_files:, moves:) do
      asked = true
      [lock(BASE), lock(BASE.merge(main)), lock(BASE.merge(pull))]
    end
    [result, asked]
  end

  def test_main_changing_only_other_files_does_not_matter_and_reads_no_lockfile
    assert_equal [nil, false], reason(main_files: %w[app/models/user.rb README.md])
  end

  def test_main_changing_the_gemfile_or_the_project_settings_matters
    assert_equal "main changed Gemfile", reason(main_files: %w[Gemfile Gemfile.lock]).first
    assert_equal "main changed .harness.yml", reason(main_files: %w[.harness.yml]).first
  end

  def test_main_changing_a_file_the_pull_request_also_changes_matters
    assert_equal "main changed spec/a_spec.rb, which it changes too",
                 reason(main_files: %w[spec/a_spec.rb], pull_files: %w[Gemfile.lock spec/a_spec.rb]).first
  end

  def test_main_moving_an_unrelated_gem_does_not_matter
    assert_equal [nil, true], reason(main: { "pg" => ["1.5.1"] }, pull: { "uri" => ["1.0.1"] })
  end

  def test_main_moving_the_same_gem_matters
    assert_equal "main moved uri, which it moves too", reason(main: { "uri" => ["1.0.2"] }).first
  end

  def test_main_moving_a_gem_that_needs_ours_matters
    assert_equal "main moved net-http, which shares dependencies with uri", reason(main: { "net-http" => ["0.5.0", %w[uri]] }).first
  end

  def test_main_moving_a_gem_ours_needs_matters
    assert_equal "main moved nio4r, which shares dependencies with puma", reason(moves: ["puma"], main: { "nio4r" => ["2.7.1"] }).first
  end

  def test_main_moving_a_gem_that_needs_what_ours_needs_matters
    base = { "rackup" => ["2.0.0", %w[rack]] }
    result = MainMoved.reason(main_files: ["Gemfile.lock"], pull_files: ["Gemfile.lock"], moves: ["rack-session"]) do
      [lock(BASE.merge(base)), lock(BASE.merge("rackup" => ["2.1.0", %w[rack]])), lock(BASE.merge(base))]
    end
    assert_equal "main moved rackup, which shares dependencies with rack-session", result
  end

  def test_a_dependency_only_the_branch_has_counts
    assert_equal "main moved pg, which shares dependencies with uri", reason(main: { "pg" => ["1.5.1"] }, pull: { "uri" => ["1.0.1", %w[pg]] }).first
  end

  def test_main_adding_or_removing_a_gem_is_a_move
    assert_equal "main moved base64, which shares dependencies with uri", reason(main: { "base64" => ["0.2.0", %w[uri]] }).first
  end

  def test_a_list_of_files_that_may_be_cut_short_matters
    assert_match(/too many files/, reason(main_files: Array.new(300) { "f#{it}" }).first)
  end

  def there(pull_files: ["Gemfile.lock"], before: {}, main: {}, pull: {})
    MainMoved.already_there(pull_files:) { [lock(BASE.merge(before)), lock(BASE.merge(main)), lock(BASE.merge(pull))] }
  end

  def test_main_has_it_when_every_gem_the_branch_moved_is_there_or_newer
    assert_equal ["uri 1.0.1"], there(main: { "uri" => ["1.0.1"] }, pull: { "uri" => ["1.0.1"] })
    assert_equal ["pg 1.5.2", "uri 1.0.10"], there(main: { "uri" => ["1.0.10"], "pg" => ["1.5.2"] }, pull: { "uri" => ["1.0.9"], "pg" => ["1.5.2"] })
  end

  def test_main_does_not_have_it_when_any_gem_is_older_or_missing
    assert_nil there(main: {}, pull: { "uri" => ["1.0.1"] })
    assert_nil there(main: { "uri" => ["1.0.1"] }, pull: { "uri" => ["1.0.1"], "pg" => ["1.5.1"] })
    assert_nil there(main: { "uri" => ["1.0.1"] }, pull: { "uri" => ["1.0.1"], "base64" => ["0.2.0"] })
  end

  def test_a_pull_request_that_changes_more_than_the_lockfile_or_moves_nothing_is_not_judged
    assert_nil there(pull_files: %w[Gemfile.lock app/models/user.rb], main: { "uri" => ["1.0.1"] }, pull: { "uri" => ["1.0.1"] })
    assert_nil there(main: { "uri" => ["1.0.1"] })
  end

  def test_a_gem_the_branch_drops_has_to_be_gone_from_main
    before = { "base64" => ["0.2.0"] }
    assert_nil there(before: before, main: { "uri" => ["1.0.1"], "base64" => ["0.2.0"] }, pull: { "uri" => ["1.0.1"] })
    assert_equal ["uri 1.0.1"], there(before: before, main: { "uri" => ["1.0.1"] }, pull: { "uri" => ["1.0.1"] })
  end

  def test_versions_are_compared_as_versions_and_without_their_platform
    assert_equal ["pg 1.7.1"], there(main: { "pg" => ["1.7.1-x86_64-linux"] }, pull: { "pg" => ["1.7.1-arm64-darwin"] })
    assert_nil there(main: { "pg" => ["not a version"] }, pull: { "pg" => ["1.7.1"] })
  end

  def test_a_gem_locked_for_several_platforms_is_one_gem
    text = "GEM\n  specs:\n    nokogiri (1.18.0-arm64-darwin)\n      racc (~> 1.4)\n    nokogiri (1.18.0-x86_64-linux)\n      racc (~> 1.4)\n    racc (1.8.0)\n"
    parsed = MainMoved.parse(text)
    assert_equal Set["1.18.0-arm64-darwin", "1.18.0-x86_64-linux"], parsed[:versions]["nokogiri"]
    assert_equal Set["racc"], parsed[:needs]["nokogiri"]
  end
end
