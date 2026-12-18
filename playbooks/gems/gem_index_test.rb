# frozen_string_literal: true

#   ruby playbooks/gems/gem_index_test.rb

require "minitest/autorun"
require "tmpdir"
load File.expand_path("gem-index", __dir__)

class GemIndexTest < Minitest::Test
  OLD = "created_at: 2026\n---\nrack 3.0.0 abc\n"
  ADDED = "puma 7.0.0 def\n"

  def digest(text) = Digest::SHA256.base64digest(text)

  # A stand-in for RubyGems holding `remote`: answers a range request with the rest, like the real one.
  def server(remote, asked, digest: digest(remote), ignore_range: false)
    lambda do |from|
      asked << from
      next [200, remote, digest] if from.nil? || ignore_range
      from < remote.bytesize ? [206, remote.byteslice(from..), digest] : [416, "", nil]
    end
  end

  def with_copy(text)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "cache", "versions")
      (FileUtils.mkdir_p(File.dirname(path)); File.binwrite(path, text)) if text
      yield path
    end
  end

  def test_with_no_copy_it_downloads_the_whole_file
    with_copy(nil) do |path|
      asked = []
      assert_match(/downloaded all/, GemIndex.update(path, get: server(OLD, asked)))
      assert_equal [OLD, [nil]], [File.binread(path), asked]
    end
  end

  def test_with_a_copy_it_fetches_only_what_was_added
    with_copy(OLD) do |path|
      asked = []
      assert_equal "fetched #{ADDED.bytesize} bytes added since last time", GemIndex.update(path, get: server(OLD + ADDED, asked))
      assert_equal [OLD + ADDED, [OLD.bytesize - 1]], [File.binread(path), asked]
    end
  end

  def test_nothing_added_changes_nothing
    with_copy(OLD) do |path|
      assert_equal "fetched 0 bytes added since last time", GemIndex.update(path, get: server(OLD, []))
      assert_equal OLD, File.binread(path)
    end
  end

  def test_a_file_rebuilt_on_the_server_is_downloaded_again
    rebuilt = "created_at: 2027\n---\nrack 3.0.0,3.1.0 xyz\npuma 7.0.0 def\n"
    with_copy(OLD) do |path|
      asked = []
      assert_match(/couldn't be added to/, GemIndex.update(path, get: server(rebuilt, asked)))
      assert_equal [rebuilt, [OLD.bytesize - 1, nil]], [File.binread(path), asked]
    end
  end

  def test_a_copy_longer_than_the_servers_file_is_downloaded_again
    with_copy(OLD + ADDED) do |path|
      GemIndex.update(path, get: server(OLD, []))
      assert_equal OLD, File.binread(path)
    end
  end

  def test_a_server_that_ignores_the_range_still_ends_with_the_right_file
    with_copy(OLD) do |path|
      GemIndex.update(path, get: server(OLD + ADDED, [], ignore_range: true))
      assert_equal OLD + ADDED, File.binread(path)
    end
  end

  def test_a_download_that_does_not_match_its_digest_is_refused_and_the_copy_kept
    with_copy(OLD) do |path|
      error = assert_raises(RuntimeError) { GemIndex.update(path, get: server(OLD + ADDED, [], digest: digest("something else"))) }
      assert_match(/doesn't match the digest/, error.message)
      assert_equal OLD, File.binread(path)
      refute File.exist?("#{path}.new")
    end
  end

  def test_the_cache_directory_is_the_one_bundler_uses_for_rubygems
    require "bundler"
    remote = Bundler::Source::Rubygems::Remote.new(URI("https://rubygems.org/"))
    assert_equal remote.cache_slug, GemIndex::SLUG
  end
end
