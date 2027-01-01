# frozen_string_literal: true

# ruby playbooks/gems/detector_test.rb
#
# The detector runs in a worker container, against a real bundle and the registry. These tests
# run it here against a bundle with no gems, with stand-ins for the two programs it calls, to
# show what it does when the listing of what is behind fails.
require "minitest/autorun"
require "json"
require "open3"
require "tmpdir"

class DetectorTest < Minitest::Test
  DETECTOR = File.expand_path("detector.rb", __dir__)

  # Runs the detector where `bundle outdated` prints `output` and exits with `status`.
  def detect(output:, status:)
    Dir.mktmpdir do |dir|
      File.write("#{dir}/Gemfile", %(source "https://rubygems.org"\n))
      File.write("#{dir}/Gemfile.lock", "GEM\n  remote: https://rubygems.org/\n  specs:\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n")
      File.write("#{dir}/bundle", "#!/bin/sh\nprintf '%s' '#{output}'\nexit #{status}\n")
      File.write("#{dir}/bundle-audit", %(#!/bin/sh\necho '{"results":[]}'\n))
      File.chmod(0o755, "#{dir}/bundle", "#{dir}/bundle-audit")
      # The detector calls bundle-audit with Bundler's environment cleared, which puts back the
      # PATH from before Bundler started. Both are set, so the stand-ins are found either way.
      path = "#{dir}:#{ENV["PATH"]}"
      env = { "BUNDLE_GEMFILE" => "#{dir}/Gemfile", "PATH" => path, "BUNDLER_ORIG_PATH" => path, "RUBYOPT" => nil, "BUNDLE_BIN_PATH" => nil, "RUBYLIB" => nil }
      Open3.capture3(env, RbConfig.ruby, DETECTOR, chdir: dir)
    end
  end

  def test_nothing_behind_is_a_list_of_nothing
    out, _, status = detect(output: "Resolving dependencies...\n", status: 0)
    assert status.success?
    assert_equal [], JSON.parse(out)["candidates"]
  end

  def test_a_listing_that_failed_is_not_a_list_of_nothing
    out, err, status = detect(output: "Could not fetch specs from http://registry/ due to underlying error <bad response Bad Gateway 502>\n", status: 17)
    refute status.success?
    assert_empty out
    assert_includes err, "failed (exit 17), so what is behind isn't known"
    assert_includes err, "Bad Gateway 502"
  end

  def test_an_exit_of_one_that_lists_no_gem_is_a_failure_too
    out, err, status = detect(output: "undefined method for nil\n", status: 1)
    refute status.success?
    assert_empty out
    assert_includes err, "failed (exit 1)"
  end
end
