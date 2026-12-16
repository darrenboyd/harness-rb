# frozen_string_literal: true

require "cgi/escape"
require "fileutils"
require "json"
require "securerandom"
require "socket"
require "uri"
require_relative "github_app"

# Creates the harness's GitHub App from a description, so nobody copies permissions by hand.
#
# GitHub wants the description posted from a browser signed in as whoever will own the App, and
# answers by sending that browser back with a code, good once and for an hour, that is exchanged
# for the App's ID and private key. So this serves two pages to this machine only: one that posts
# the description, and one that receives the answer. Then it stops.
class NewApp
  Failed = Class.new(StandardError)

  EXCHANGE = ->(code) { GithubApp.request(:post, "/app-manifests/#{code}/conversions", auth: nil) }
  ORG = /\A[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\z/

  attr_reader :port

  def initialize(key_dir:, org: nil, name: nil, port: 0, exchange: EXCHANGE)
    raise Failed, "#{org.inspect} is not an organization's name" if org && !org.match?(ORG)
    @key_dir, @org, @exchange = File.expand_path(key_dir), org, exchange
    @name = name || "harness-#{SecureRandom.hex(3)}"
    @state = SecureRandom.hex(20)
    # Found out now, because the key can only be fetched once.
    FileUtils.mkdir_p(@key_dir, mode: 0o700)
    raise Failed, "can't write to #{@key_dir}" unless File.writable?(@key_dir)
    @server = TCPServer.new("127.0.0.1", port)
    @port = @server.addr[1]
  rescue SystemCallError => e
    raise Failed, e.message
  end

  def url = "http://localhost:#{port}/"

  def manifest
    { name: @name, url: "https://github.com", public: false, default_permissions: GithubApp::NEEDS, default_events: [],
      description: "Opens pull requests for maintenance work, for a person to merge.", redirect_url: "#{url}created" }
  end

  # Waits for the App to be made. Returns its ID, name, page and the file its key is in.
  def call(wait: 3600)
    deadline = now + wait
    while (left = deadline - now).positive?
      next unless @server.wait_readable(left)
      made = answer(@server.accept)
      return made if made
    end
    raise Failed, "no App was created within #{wait / 60} minutes"
  ensure
    @server.close
  end

  private

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def answer(socket)
    socket.timeout = 2 # browsers open connections they never use
    request = socket.gets("\r\n", 4096).to_s
    headers = []
    while (line = socket.gets("\r\n", 4096)) && line != "\r\n" && headers.size < 100 do headers << line end
    # Only a page of ours, asked for by the name we gave: not another site that points its name here.
    return reply(socket, "403 Forbidden", "<p>Not here.</p>") unless headers.any? { it.match?(/\AHost: (localhost|127\.0\.0\.1):#{port}\r\n\z/i) }

    path, query = request[/\AGET (\S+) HTTP/, 1].to_s.split("?", 2)
    case path
    when "/" then reply(socket, "200 OK", form)
    when "/created" then created(socket, params(query))
    else reply(socket, "404 Not Found", "<p>Nothing here.</p>")
    end
  rescue IO::TimeoutError, SystemCallError
    nil
  ensure
    socket.close
  end

  def params(query)
    URI.decode_www_form(query.to_s).to_h
  rescue ArgumentError
    {}
  end

  def created(socket, params)
    return reply(socket, "400 Bad Request", "<p>That isn't the answer to this request. Start again from <a href=\"/\">here</a>.</p>") unless params["state"] == @state && params["code"].to_s.match?(/\A[\w-]+\z/)

    made = save(@exchange.(params["code"]))
    install = "#{made[:page]}/installations/new"
    reply(socket, "200 OK", "<h1>#{h(made[:slug])} is created</h1><p>Its key is saved on this machine. One thing left: <a href=\"#{h(install)}\">choose which repositories it may work on</a>. " \
                            "Pick <b>Only select repositories</b>.</p><p>The two settings to save are in the terminal.</p>")
    made.merge(install:)
  rescue GithubApp::Error => e
    reply(socket, "502 Bad Gateway", "<p>GitHub refused the exchange. See the terminal.</p>")
    raise Failed, "#{e.message}\nIf the App shows on GitHub, delete it there and run this again."
  end

  # The answer also holds a client secret and a webhook secret. The harness uses neither.
  def save(app)
    id, slug = app.fetch("id"), app.fetch("slug")
    key = File.join(@key_dir, "#{File.basename(slug)}.#{Integer(id)}.private-key.pem")
    File.open(key, File::WRONLY | File::CREAT | File::EXCL, 0o600) { it.write(app.fetch("pem")) }
    { id:, slug:, key:, page: app.fetch("html_url") }
  rescue SystemCallError => e
    raise Failed, "the App #{slug} (ID #{id}) was created, but its key could not be saved: #{e.message}\nMake another key on its page: #{app["html_url"]}"
  end

  def form
    to = @org ? "https://github.com/organizations/#{@org}/settings/apps/new" : "https://github.com/settings/apps/new"
    wants = GithubApp::NEEDS.map { |what, level| "<li>#{h(what.tr("_", " "))}: #{level == "read" ? "read" : "read and #{h(level)}"}</li>" }.join
    "<h1>Create the harness's GitHub App</h1><p>GitHub will ask you to confirm, and you can change the name there. The App will belong to #{@org ? h(@org) : "your account"} and ask for:</p><ul>#{wants}</ul>" \
      "<form action=\"#{to}?state=#{@state}\" method=\"post\"><input type=\"hidden\" name=\"manifest\" value=\"#{h(manifest.to_json)}\"><button>Continue to GitHub</button></form>"
  end

  def h(text) = CGI.escapeHTML(text.to_s)

  def reply(socket, status, body)
    page = "<!doctype html><meta charset=\"utf-8\"><title>Harness</title><style>body{font:16px/1.5 system-ui;max-width:36rem;margin:4rem auto;padding:0 1rem}button{font:inherit;padding:.5rem 1rem}</style>#{body}"
    socket.write("HTTP/1.1 #{status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: #{page.bytesize}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n#{page}")
    nil
  end
end
