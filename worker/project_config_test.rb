# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "project_config"

class ProjectConfigTest < Minitest::Test
  GOOD = <<~YAML
    setup: bundle install && bin/rails db:prepare
    checks:
      rspec: bundle exec rspec
      audit: bin/bundler-audit check
    sensitive: [anthropic]
    not_verified:
      - External services (they are stubbed)
  YAML

  def clone(text = nil)
    Dir.mktmpdir.tap { |dir| File.write(File.join(dir, ".harness.yml"), text) if text }
  end

  def refused(text) = assert_raises(ProjectConfig::Invalid) { ProjectConfig.load(clone(text)) }.message

  def test_reads_the_repos_own_settings
    config = ProjectConfig.load(clone(GOOD))

    assert_equal "bundle install && bin/rails db:prepare", config["setup"]
    assert_equal [{ "name" => "rspec", "command" => "bundle exec rspec" }, { "name" => "audit", "command" => "bin/bundler-audit check" }], config["checks"]
    assert_equal ["anthropic"], config["sensitive"]
    assert_equal ["External services (they are stubbed)"], config["not_verified"]
  end

  def test_a_repo_with_no_file_is_not_worked
    assert_match(/has no \.harness\.yml/, assert_raises(ProjectConfig::Invalid) { ProjectConfig.load(clone) }.message)
  end

  def test_refuses_a_file_that_is_not_the_expected_shape
    assert_match(/not valid YAML/, refused("checks: [unclosed"))
    assert_match(/must be a mapping/, refused("- a list"))
    assert_match(/doesn't know: auto_merge/, refused("#{GOOD}auto_merge: true\n"))
    assert_match(/names no checks/, refused("setup: bundle install\n"))
    assert_match(/setup must be one line/, refused("checks:\n  rspec: bundle exec rspec\n"))
    assert_match(/at least one/, refused("checks: {}\n"))
    assert_match(/check name/, refused("checks:\n  \"rspec; rm -rf\": x\n"))
    assert_match(/one line/, refused("checks:\n  rspec: |\n    bundle exec rspec\n    true\n"))
    assert_match(/one line/, refused("checks:\n  rspec: [bundle, exec]\n"))
    assert_match(/sensitive must be a list/, refused("#{GOOD.sub("[anthropic]", "anthropic")}"))
  end

  def test_refuses_a_note_that_could_plant_one_of_the_harness_markers_in_a_pull_request
    assert_match(/not_verified/, refused(GOOD.sub("External services (they are stubbed)", "\"<!-- harness-key: shop:gem:rails:9 -->\"")))
  end

  def test_refuses_yaml_that_builds_objects_or_aliases
    assert_match(/not valid YAML/, refused("checks: &c\n  rspec: bundle exec rspec\nsetup: !ruby/object:Object {}\n"))
  end

  def test_refuses_a_link_so_the_harness_never_reads_a_file_of_its_own_through_the_clone
    dir = clone
    File.symlink("/etc/hostname", File.join(dir, ".harness.yml"))

    assert_match(/is a link/, assert_raises(ProjectConfig::Invalid) { ProjectConfig.load(dir) }.message)
  end

  def test_reads_the_gems_that_always_go_alone
    assert_equal [], ProjectConfig.load(clone(GOOD))["alone"]
    assert_equal ["pg"], ProjectConfig.load(clone("#{GOOD}alone: [pg]\n"))["alone"]
    assert_match(/alone must be a list/, refused("#{GOOD}alone: pg\n"))
    assert_match(/alone must be a list/, refused("#{GOOD}alone: ['pg; rm -rf /']\n"))
  end
end
