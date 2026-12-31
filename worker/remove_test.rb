# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"

# Runs worker/remove against a stand-in for the docker command, which answers from what a test says
# is on the daemon and writes down everything it was told to remove.
class RemoveTest < Minitest::Test
  OURS = %w[harness-proxy harness-a20261215-234728 harness-pg-a20261215-234728 harness-r20261212-004341 harness-model-r20261212-004341 harness-detect-20261215-234427].freeze
  NOT_OURS = %w[harness-web-963531aaa6d5 harness-job-963531aaa6d5 harness-postgres harness-proxy-old my-harness-proxy shop-web-1].freeze

  DOCKER = <<~'SH'
    #!/bin/sh
    case "$1 $2" in
      "info "*) echo "$SECURITY" ;;
      "ps "*) printf '%s\n' $CONTAINERS ;;
      "network ls") printf 'bridge\nharness-net\nharness-network\n' ;;
      "images "*) printf 'harness-worker:shop\nharness-proxy:latest\nharness:abc\npostgres:18.7\n' ;;
      "volume ls") ;;
      *) echo "$@" >> "$TOLD" ;;
    esac
  SH

  def remove(*args, security: "[name=seccomp,profile=builtin name=rootless]")
    Dir.mktmpdir do |dir|
      File.write("#{dir}/docker", DOCKER)
      FileUtils.chmod(0o755, "#{dir}/docker")
      env = { "PATH" => "#{dir}:#{ENV["PATH"]}", "HARNESS_DOCKER_HOST" => "ssh://harness@worker", "SECURITY" => security, "CONTAINERS" => (OURS + NOT_OURS).join(" "), "TOLD" => "#{dir}/told" }
      out, status = Open3.capture2e(env, File.join(__dir__, "remove"), *args)
      [out, status.success?, File.exist?("#{dir}/told") ? File.readlines("#{dir}/told", chomp: true) : []]
    end
  end

  def test_removes_what_the_scripts_made_and_never_the_app
    _, ok, told = remove("--yes")

    assert ok
    assert_equal ["rm -f -v #{OURS.sort.join(" ")}", "network rm harness-net", "rmi -f harness-proxy:latest harness-worker:shop"], told
  end

  def test_shows_it_and_removes_nothing_unless_told_to
    out, ok, told = remove

    assert ok
    assert_empty told
    OURS.each { assert_includes out, "  #{it}\n" }
    NOT_OURS.each { refute_includes out, "  #{it}\n" }
  end

  def test_refuses_a_daemon_that_runs_as_root
    out, ok, told = remove("--yes", security: "[name=apparmor name=seccomp,profile=builtin]")

    refute ok
    assert_empty told
    assert_includes out, "runs as root"
  end
end
