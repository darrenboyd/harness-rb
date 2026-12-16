#!/usr/bin/env ruby
# frozen_string_literal: true

# The harness's identity on GitHub: a GitHub App. This is trusted code. It runs on the operator's
# machine and is never copied into a worker container.
#
# Getting a usable token takes two steps:
#
#   1. Prove we are the App. Sign a short note ("I am app 123, valid for the next 9 minutes") with
#      the App's private key. That signed note is a JWT. It can't touch any repo; it only lets us
#      ask GitHub questions about the App itself.
#   2. Trade the JWT for an installation token: a token for the App as installed on one account,
#      which we narrow further to one repo. It expires after an hour and can't be renewed, only
#      replaced by repeating step 1.
#
#   direnv exec . control/github_app.rb owner/name     # describes a fresh token for that repo; never prints it

require "openssl"
require "json"
require "base64"
require "net/http"
require "time"

class GithubApp
  API = "https://api.github.com"
  # Everything the harness asks of a repo: push a branch, open, edit and close pull requests, and
  # read how CI went on what it pushed (which CI services report in one of two ways).
  # GitHub adds read access to metadata by itself.
  NEEDS = { "contents" => "write", "pull_requests" => "write", "checks" => "read", "statuses" => "read" }.freeze

  # A request GitHub answered with an error. The status tells a refusal that means something (a
  # merge that conflicts is a 409) from one that doesn't.
  class Error < RuntimeError
    attr_reader :status

    def initialize(message, status)
      super(message)
      @status = status
    end
  end
  Token = Data.define(:value, :expires_at, :permissions, :repositories)

  def initialize(app_id: ENV.fetch("HARNESS_GITHUB_APP_ID"), key: self.class.key_from_env)
    @app_id = app_id
    @key = OpenSSL::PKey::RSA.new(key)
  end

  # The App's private key. In development it is a .pem file outside the repo, named by
  # HARNESS_GITHUB_APP_KEY_PATH. Deployed there is no such file: the key arrives as a secret in
  # HARNESS_GITHUB_APP_KEY_BASE64, encoded because a secret passed to a container must be one line.
  def self.key_from_env
    encoded = ENV["HARNESS_GITHUB_APP_KEY_BASE64"]
    encoded ? Base64.decode64(encoded) : File.read(ENV.fetch("HARNESS_GITHUB_APP_KEY_PATH"))
  end

  # Step 1. A JWT is three base64 parts joined by dots: a header, the claims, and a signature over
  # the first two. GitHub checks the signature with the App's public key.
  def jwt
    now = Time.now.to_i
    header = { alg: "RS256", typ: "JWT" }
    claims = { iss: @app_id, iat: now - 60, exp: now + 540 } # backdated a minute for clock drift
    signed = [header, claims].map { |part| encode(part.to_json) }.join(".")
    "#{signed}.#{encode(@key.sign("SHA256", signed))}"
  end

  # Step 2. A token for one repo, with only the permissions named (never more than the App has).
  def token_for(owner:, repo:, permissions: { contents: "write", pull_requests: "write" })
    installation = request(:get, "/repos/#{owner}/#{repo}/installation", auth: jwt)
    grant = request(:post, "/app/installations/#{installation.fetch("id")}/access_tokens", auth: jwt,
                    body: { repositories: [repo], permissions: permissions })
    Token.new(value: grant.fetch("token"), expires_at: Time.parse(grant.fetch("expires_at")),
              permissions: grant.fetch("permissions"),
              repositories: grant.fetch("repositories", []).map { |r| r.fetch("full_name") })
  end

  # The name the App acts under, such as "my-harness[bot]". GitHub knows it, so nobody configures it.
  def bot_login = "#{request(:get, "/app", auth: jwt).fetch("slug")}[bot]"

  # The branch a repo's pull requests are made against. Read from GitHub, not assumed.
  def default_branch(owner:, repo:, auth:) = request(:get, "/repos/#{owner}/#{repo}", auth: auth).fetch("default_branch")

  def request(method, path, auth:, body: nil) = self.class.request(method, path, auth:, body:)

  # auth is nil only for the one request made before there is an App to make it as.
  def self.request(method, path, auth:, body: nil)
    uri = URI("#{API}#{path}")
    klass = { get: Net::HTTP::Get, post: Net::HTTP::Post, patch: Net::HTTP::Patch }.fetch(method)
    req = klass.new(uri, "Accept" => "application/vnd.github+json",
                         "X-GitHub-Api-Version" => "2022-11-28", "User-Agent" => "harness")
    req["Authorization"] = "Bearer #{auth}" if auth
    req.body = body.to_json if body
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.request(req) }
    # An error from in front of the API (a 502, say) isn't JSON, so the status is what gets reported.
    parsed = begin
      res.body.to_s.empty? ? {} : JSON.parse(res.body)
    rescue JSON::ParserError
      { "message" => res.body.to_s.strip[0, 100] }
    end
    raise Error.new("GitHub #{method.upcase} #{path}: #{res.code} #{parsed["message"]}", res.code.to_i) unless res.is_a?(Net::HTTPSuccess)
    parsed
  end

  private

  def encode(string) = Base64.urlsafe_encode64(string, padding: false)
end

if $PROGRAM_NAME == __FILE__
  require "time"
  owner, repo = ARGV.fetch(0) { abort "usage: control/github_app.rb owner/name" }.split("/", 2)
  app = GithubApp.new
  about = app.request(:get, "/app", auth: app.jwt)
  token = app.token_for(owner: owner, repo: repo)
  puts "app:          #{about["slug"]} (acts as #{about["slug"]}[bot])"
  puts "app may:      #{about["permissions"].map { |k, v| "#{k}=#{v}" }.join(", ")}"
  puts "token for:    #{token.repositories.join(", ")}"
  puts "token may:    #{token.permissions.map { |k, v| "#{k}=#{v}" }.join(", ")}"
  puts "expires in:   #{((token.expires_at - Time.now) / 60).round} minutes"
  puts "token:        #{token.value[0, 4]}… (#{token.value.length} characters, not shown)"
end
