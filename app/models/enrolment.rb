require "open3"
require Rails.root.join("control/github_app")
require Rails.root.join("jobs/project_config")

# Adding a repository to the ones the harness works on, and checking the harness can work on it.
#
# Enrolling is a decision to let the harness spend money on a repo and push to it, so it is made
# by someone with a shell on the deployment (bin/rails harness:enrol), with the limits they chose.
# It only goes ahead when every check passes: a project the harness can't reach would fail in
# every job from then on.
class Enrolment
  Check = Data.define(:name, :ok, :detail)

  # What the harness asks the App for when it works: push a branch, open and close pull requests.
  NEEDS = { "contents" => "write", "pull_requests" => "write" }.freeze
  LEVELS = %w[read write admin].freeze
  FULL_NAME = %r{\A[\w.-]+/[\w.-]+\z}

  # Asks the workers' Docker daemon about an image: [found?, what it said].
  IMAGE = lambda do |tag|
    host = ENV["HARNESS_DOCKER_HOST"].presence or return [ false, "HARNESS_DOCKER_HOST is not set, so the worker machine can't be asked" ]
    out, status = Open3.capture2e({ "DOCKER_HOST" => host }, "docker", "image", "inspect", "--format", "{{range .Config.Env}}{{println .}}{{end}}", tag)
    [ status.success?, out ]
  rescue Errno::ENOENT
    [ false, "there is no docker command here to ask the worker machine with" ]
  end

  attr_reader :owner, :repo

  def initialize(full_name, app: nil, image: IMAGE)
    raise ArgumentError, "#{full_name.inspect} is not owner/name" unless full_name.to_s.match?(FULL_NAME)
    @owner, @repo = full_name.split("/", 2)
    @app = app
    @image = image
  end

  # What runs and work items call the project. One name per repo name, since the worker image is
  # named for it too.
  def name = repo

  def full_name = "#{owner}/#{repo}"

  def checks = @checks ||= [ installed, *(installed.ok ? [ gemfile_lock, settings ] : []), image ]

  def ready? = checks.all?(&:ok)

  # Enrols the project, or changes the limits of one already enrolled. Nothing is saved unless
  # every check passes.
  def call(run_budget_usd: nil, monthly_budget_usd: nil)
    taken = Project.find_by(name:)
    raise ArgumentError, "the name #{name} is taken by #{taken.owner}/#{taken.repo}" if taken && [ taken.owner, taken.repo ] != [ owner, repo ]
    return unless ready?

    (taken || Project.new(name:, owner:, repo:)).tap { it.update!({ run_budget_usd:, monthly_budget_usd: }.compact) }
  end

  private

  def app = @app ||= GithubApp.new

  def installed
    @installed ||= begin
      has = app.request(:get, "/repos/#{owner}/#{repo}/installation", auth: app.jwt).fetch("permissions", {})
      short = NEEDS.reject { |what, level| LEVELS.index(has[what].to_s).to_i >= LEVELS.index(level) && has.key?(what) }
      if short.empty?
        Check.new("GitHub App", true, "installed on #{full_name}, and may #{NEEDS.map { "#{_2} #{_1}" }.join(", ")}")
      else
        Check.new("GitHub App", false, "installed on #{full_name}, but it needs #{short.map { "#{_2} on #{_1}" }.join(" and ")}: change the App's permissions and accept them on the installation")
      end
    rescue GithubApp::Error => e
      raise unless e.status == 404
      Check.new("GitHub App", false, "not installed on #{full_name}: add the repo to the App's installation (or check the name)")
    end
  end

  def gemfile_lock
    found = file("Gemfile.lock")
    Check.new("Gemfile.lock", !found.nil?, found ? "found on #{branch}" : "#{full_name} has none on #{branch}, so there are no gems to keep up to date")
  end

  # The project's own settings. The harness won't work a repo without them: it would be guessing
  # how to check a change, and which gems are too risky to try.
  def settings
    text = file(ProjectConfig::FILE)
    return Check.new(ProjectConfig::FILE, false, "#{full_name} has none on #{branch}: add one saying how to set the project up and check it (guides/project-settings.md)") unless text
    checks = ProjectConfig.parse(text)["checks"].map { it["name"] }
    Check.new(ProjectConfig::FILE, true, "found on #{branch}, with checks #{checks.join(", ")}")
  rescue ProjectConfig::Invalid => e
    Check.new(ProjectConfig::FILE, false, e.message)
  end

  # A file on the repo's default branch, or nil when there is no such file.
  def file(path)
    Base64.decode64(app.request(:get, "/repos/#{owner}/#{repo}/contents/#{path}", auth: token)["content"].to_s).force_encoding("UTF-8")
  rescue GithubApp::Error => e
    raise unless e.status == 404
  end

  def token = @token ||= app.token_for(owner:, repo:, permissions: { contents: "read" }).value

  def branch = @branch ||= app.default_branch(owner:, repo:, auth: token)

  def image
    tag = "harness-worker:#{repo}"
    found, said = @image.(tag)
    ruby = said[/^RUBY_VERSION=(.+)$/, 1]
    if found then Check.new("worker image", true, "#{tag} is on the worker machine#{", with Ruby #{ruby}" if ruby}")
    elsif said.match?(/no such image/i) then Check.new("worker image", false, "#{tag} is not on the worker machine: build it with worker/build-image #{repo} <the project's Ruby version>")
    else Check.new("worker image", false, "couldn't look for #{tag}: #{said.strip.lines.last.to_s.strip}")
    end
  end
end
