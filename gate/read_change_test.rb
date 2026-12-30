# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "json"
require_relative "read_change"
require_relative "../playbooks/gems/guards"

# Real git throughout: the point of ReadChange is what git itself says, so nothing here is faked.
# "work" plays the worker's copy, where the change is made and the diff written the way a worker
# writes it. "clean" plays the gate's own clone of the same commit.
class ReadChangeTest < Minitest::Test
  LOCK = "GEM\n  remote: https://rubygems.org/\n  specs:\n    nio4r (2.7.4)\n    puma (8.1.2)\n      nio4r (~> 2.0)\n    rack (3.2.9)\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n  puma\n  rack\n"

  def setup
    @dir = Dir.mktmpdir("read-change")
    @work, @clean = "#{@dir}/work", "#{@dir}/clean"
    Dir.mkdir(@work)
    git(@work, "init", "--quiet", "--initial-branch=main")
    write("Gemfile.lock", LOCK)
    write(".harness.yml", "checks: []\n")
    write("spec/models/user_spec.rb", "it works\n")
    write("app/models/user.rb", "class User; end\n")
    commit("start")
    git(@dir, "clone", "--quiet", @work, @clean)
  end

  def teardown = FileUtils.rm_rf(@dir)

  def git(dir, *args)
    out, status = Open3.capture2e({ "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_SYSTEM" => "/dev/null" }, "git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.com", *args)
    raise "git #{args.join(" ")}: #{out}" unless status.success?
    out
  end

  def write(path, content)
    FileUtils.mkdir_p(File.dirname("#{@work}/#{path}"))
    File.write("#{@work}/#{path}", content)
  end

  def commit(message) = git(@work, "add", "-A") && git(@work, "commit", "--quiet", "-m", message)

  # The diff as a worker collects it: everything staged, then `git diff --cached`.
  def collected
    git(@work, "add", "-A")
    File.write("#{@dir}/changes.diff", git(@work, "diff", "--cached"))
    "#{@dir}/changes.diff"
  end

  def read(diff = collected) = ReadChange.call(repo: @clean, diff: diff)
  def paths(change) = change["files"].map { it["path"] }.sort
  def bump = write("Gemfile.lock", LOCK.sub("puma (8.1.2)", "puma (8.1.3)"))

  def test_a_plain_bump_is_one_file_and_the_lockfile_it_leaves
    bump
    change = read

    assert change["applies"]
    assert_equal [{ "path" => "Gemfile.lock", "status" => "M", "mode" => "100644" }], change["files"]
    assert_equal LOCK.sub("puma (8.1.2)", "puma (8.1.3)"), change["lock_after"]
    assert_includes change["diff"], "-    puma (8.1.2)\n+    puma (8.1.3)\n"
  end

  def test_names_with_spaces_and_names_git_would_quote_are_all_listed
    bump
    write("config/initializers/zz audit.rb", "puts 1\n")
    write("bin/rails x", "#!/bin/sh\n")
    write("spec/support/café.rb", "x\n")
    write("app/\"quoted\".rb", "x\n")
    diff = collected

    # The worker's text really is the kind the old pattern could not read.
    refute_match(%r{^diff --git a/bin/rails\S* b/bin/rails\S*$}, File.read(diff))
    assert_equal ["Gemfile.lock", "app/\"quoted\".rb", "bin/rails x", "config/initializers/zz audit.rb", "spec/support/café.rb"], paths(read(diff))
  end

  def test_a_rename_is_listed_as_both_the_name_removed_and_the_name_added
    bump
    FileUtils.mv("#{@work}/.harness.yml", "#{@work}/harness yml.bak")
    FileUtils.mv("#{@work}/spec/models/user_spec.rb", "#{@work}/spec/models/user spec.txt")
    change = read

    assert_equal [".harness.yml", "Gemfile.lock", "harness yml.bak", "spec/models/user spec.txt", "spec/models/user_spec.rb"], paths(change)
    assert_equal %w[D M A A D], change["files"].sort_by { it["path"] }.map { it["status"] }
  end

  def test_a_link_shows_its_mode_and_a_lockfile_made_a_link_is_not_followed
    File.write("#{@dir}/secret", "on the gate's machine\n")
    File.delete("#{@work}/Gemfile.lock")
    File.symlink("#{@dir}/secret", "#{@work}/Gemfile.lock")
    File.symlink("/etc/hostname", "#{@work}/app/models/link.rb")
    change = read

    assert_equal({ "Gemfile.lock" => "120000", "app/models/link.rb" => "120000" }, change["files"].to_h { [it["path"], it["mode"]] })
    assert_equal "#{@dir}/secret", change["lock_after"] # where it points, as text: never what is there
  end

  def test_a_diff_that_does_not_apply_changes_nothing_and_says_so
    File.write("#{@dir}/bad.diff", "diff --git a/Gemfile.lock b/Gemfile.lock\n--- a/Gemfile.lock\n+++ b/Gemfile.lock\n@@ -1,1 +1,1 @@\n-not what is there\n+something else\n")
    change = read("#{@dir}/bad.diff")

    assert_equal [false, [], "", nil], change.values_at("applies", "files", "diff", "lock_after")
    assert_match(/patch|apply/i, change["error"])
    assert_empty git(@clean, "status", "--porcelain")
  end

  def test_no_change_at_all_is_an_empty_list
    File.write("#{@dir}/empty.diff", "")
    assert_equal({ "applies" => true, "files" => [], "diff" => "", "lock_after" => LOCK }, read("#{@dir}/empty.diff"))
  end

  def test_each_reading_starts_from_the_commit_whatever_the_last_one_left
    write("app/models/extra one.rb", "x\n")
    assert_equal ["app/models/extra one.rb"], paths(read)
    git(@work, "reset", "--quiet", "--hard")
    FileUtils.rm_f("#{@work}/app/models/extra one.rb")
    bump

    assert_equal ["Gemfile.lock"], paths(read)
  end

  def test_a_file_left_lying_in_the_clean_copy_does_not_stop_a_diff_that_adds_it
    File.write("#{@clean}/app/models/new.rb", "left lying about\n")
    write("app/models/new.rb", "class New; end\n")
    change = read

    assert change["applies"], change["error"]
    assert_equal ["app/models/new.rb"], paths(change)
  end

  def test_the_lockfiles_diff_carries_the_whole_file_so_every_line_sits_under_its_gem
    long = LOCK.sub("    rack (3.2.9)\n", (1..30).map { "    filler#{it} (1.0.0)\n" }.join + "    rack (3.2.9)\n")
    write("Gemfile.lock", long)
    commit("a longer lockfile")
    git(@clean, "pull", "--quiet")
    write("Gemfile.lock", long.sub("    rack (3.2.9)\n", "    rack (3.2.9)\n      evil (>= 0)\n"))
    diff = read["diff"]

    assert_includes diff.lines, " GEM\n"
    assert_includes diff, "     rack (3.2.9)\n+      evil (>= 0)\n"
    assert_equal 1, diff.scan(/^@@/).size
  end

  def test_only_the_gemfile_and_the_lockfile_are_in_the_diff_it_hands_on
    bump
    write("app/models/user.rb", "class User; def x; end; end\n")
    change = read

    assert_equal ["Gemfile.lock", "app/models/user.rb"], paths(change)
    assert_equal ["diff --git a/Gemfile.lock b/Gemfile.lock"], change["diff"].lines.grep(/^diff --git/).map(&:chomp)
  end

  def test_the_script_writes_the_record_beside_the_diff
    bump
    run = "#{@dir}/run"
    Dir.mkdir(run)
    FileUtils.cp(collected, "#{run}/changes.diff")
    out, status = Open3.capture2e(File.expand_path("read-change", __dir__), @clean, run)

    assert status.success?, out
    assert_equal "change: 1 file(s)\n", out
    assert_equal ["Gemfile.lock"], JSON.parse(File.read("#{run}/change.json"))["files"].map { it["path"] }
  end

  # The two together, on the change an audit once got past the guards: the planned bump, with an
  # initializer and a script added, a spec renamed out of the test run and the project's
  # settings renamed away, all under names with a space in them.
  def test_a_change_hidden_behind_names_with_spaces_is_read_whole_and_refused
    bump
    write("config/initializers/zz audit.rb", "puts 1\n")
    write("bin/rails x", "#!/bin/sh\n")
    FileUtils.mv("#{@work}/spec/models/user_spec.rb", "#{@work}/spec/models/user spec.txt")
    FileUtils.mv("#{@work}/.harness.yml", "#{@work}/harness yml.bak")
    plan = { "tier" => 1, "gems" => [{ "name" => "puma", "installed" => "8.1.2", "target" => "8.1.3", "tier" => 1, "distance" => "patch" }] }
    verdict = Guards.check(change: read, plan: plan, sensitive: [])

    refute verdict[:passed]
    assert_equal [".harness.yml", "Gemfile.lock", "bin/rails x", "config/initializers/zz audit.rb", "harness yml.bak", "spec/models/user spec.txt", "spec/models/user_spec.rb"], verdict[:files].sort
    assert_equal ["only allowed files changed", "no spec, CI or tooling file changed"], verdict[:guards].reject { it[:passed] }.map { it[:guard] }
    assert_includes verdict[:guards].find { it[:guard] == "no spec, CI or tooling file changed" }[:detail], ".harness.yml"

    # The same bump with nothing else passes, so the refusal is for the extra files.
    git(@work, "reset", "--quiet", "--hard")
    git(@work, "clean", "--quiet", "-fd")
    bump
    assert Guards.check(change: read, plan: plan, sensitive: [])[:passed]
  end
end
