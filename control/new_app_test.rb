# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "new_app"

class NewAppTest < Minitest::Test
  MADE = { "id" => 42, "slug" => "acme-harness", "html_url" => "https://github.com/apps/acme-harness", "pem" => "THE KEY", "client_secret" => "cs", "webhook_secret" => "ws" }.freeze

  def setup
    @dir = Dir.mktmpdir
    @codes = []
  end

  def teardown = FileUtils.rm_rf(@dir)

  def start(exchange: ->(code) { @codes << code and MADE }, **)
    @app = NewApp.new(key_dir: "#{@dir}/keys", exchange:, **)
    @result = Thread.new { @app.call(wait: 10) }
    @result.report_on_exception = false
  end

  def get(path, host: "localhost:#{@app.port}")
    socket = TCPSocket.new("127.0.0.1", @app.port)
    socket.write("GET #{path} HTTP/1.1\r\nHost: #{host}\r\n\r\n")
    socket.read
  ensure
    socket&.close
  end

  def state = get("/")[/state=(\h+)/, 1]

  def test_posts_a_description_asking_for_exactly_what_the_harness_needs
    start(org: "acme", name: "acme-harness")
    page = get("/")
    manifest = JSON.parse(CGI.unescapeHTML(page[/name="manifest" value="([^"]*)"/, 1]))

    assert_includes page, 'action="https://github.com/organizations/acme/settings/apps/new?state='
    assert_equal({ "contents" => "write", "pull_requests" => "write", "checks" => "read", "statuses" => "read" }, manifest["default_permissions"])
    assert_equal ["acme-harness", false, [], "http://localhost:#{@app.port}/created"], manifest.values_at("name", "public", "default_events", "redirect_url")
    refute manifest.key?("hook_attributes")
  end

  def test_saves_the_key_for_its_owner_alone_and_shows_no_secret
    start
    page = get("/created?code=abc123&state=#{state}")
    made = @result.value

    assert_equal ["abc123"], @codes
    assert_equal [42, "https://github.com/apps/acme-harness/installations/new"], made.values_at(:id, :install)
    assert_equal "THE KEY", File.read(made[:key])
    assert_equal 0o600, File.stat(made[:key]).mode & 0o777
    assert_equal 0o700, File.stat("#{@dir}/keys").mode & 0o777
    assert_includes page, made[:install]
    ["THE KEY", "cs\"", "ws\""].each { refute_includes "#{page}#{made}", it }
  end

  def test_takes_no_answer_but_the_one_to_its_own_request
    start
    real = state
    ["/created?code=abc&state=wrong", "/created?code=abc", "/created?code=../x&state=#{real}", "/created?state=#{real}", "/created?%zz"].each { assert_includes get(it), "400 Bad Request" }
    assert_includes get("/", host: "evil.example:#{@app.port}"), "403"
    assert_includes get("/other"), "404"
    assert_empty @codes
    assert @result.alive?
  end

  def test_a_connection_that_says_nothing_does_not_block_the_rest
    start
    idle = TCPSocket.new("127.0.0.1", @app.port)
    assert_includes get("/"), "200 OK"
  ensure
    idle&.close
  end

  def test_never_writes_over_a_key
    start
    File.write("#{@dir}/keys/acme-harness.42.private-key.pem", "older")
    get("/created?code=abc&state=#{state}")

    assert_includes assert_raises(NewApp::Failed) { @result.value }.message, "could not be saved"
    assert_equal "older", File.read("#{@dir}/keys/acme-harness.42.private-key.pem")
  end

  def test_says_when_github_refuses
    start(exchange: ->(_) { raise GithubApp::Error.new("GitHub POST: 404 Not Found", 404) })
    assert_includes get("/created?code=abc&state=#{state}"), "502"
    assert_includes assert_raises(NewApp::Failed) { @result.value }.message, "404"
  end

  def test_gives_up_and_refuses_a_name_that_could_change_the_address
    assert_raises(NewApp::Failed) { NewApp.new(key_dir: "#{@dir}/keys").call(wait: 0.1) }
    assert_raises(NewApp::Failed) { NewApp.new(key_dir: "#{@dir}/keys", org: "a/../b") }
  end
end
