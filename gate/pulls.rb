# frozen_string_literal: true

require "uri"
require "base64"
require_relative "../playbooks/gems/main_moved"
require_relative "plain"

# The harness's pull requests on a repo, as GitHub has them. GitHub is the only place that knows
# whether a proposal was merged, closed or left open, so the job's decisions and the work table
# both start from this one reading.
#
# What a pull request is about is read from hidden lines the harness wrote into its body
# (playbooks/gems/proposal.rb and gate/propose):
#
#   <!-- harness-key: shop:gem:puma:8.1.3 -->   a piece of work it answers
#   <!-- harness-move: puma 8.1.3 -->           a gem it moves
#   <!-- harness-head: 3f2a… -->                the commit the harness last pushed to its branch
#   <!-- harness-closed: on-main -->            the harness closed it, and why: main already has
#                                               it (on-main), or a newer version is out (newer)
#   <!-- harness-batch -->                      it is the project's batch of routine upgrades
module HarnessPulls
  BRANCH_PREFIX = "harness/"
  NOTE = /^Brought up to date with `main` at .*\n\n/

  module_function

  # One pull request from the API, reduced to what the harness uses.
  def parse(pull)
    body = pull["body"].to_s
    { number: pull["number"], title: pull["title"], url: pull["html_url"],
      state: pull["merged_at"] ? "merged" : pull["state"], # "open", "closed" or "merged"
      branch: pull.dig("head", "ref"), head: pull.dig("head", "sha"),
      harness_head: body[/<!-- harness-head: (\h+) -->/, 1],
      run: body[/^Run `([ar]\d{8}-\d{6})`/, 1], brought_up_to_date: body.match?(NOTE),
      closed_by_harness: body.include?("<!-- harness-closed:"), closed_because: body[/<!-- harness-closed: (\S+) -->/, 1],
      batch: body.include?("<!-- harness-batch -->"),
      keys: body.scan(/<!-- harness-key: (\S+) -->/).flatten,
      moves: body.scan(/<!-- harness-move: (\S+) \S+ -->/).flatten, **about(pull, body) }
  end

  # What the track record needs (gate/track_record.rb): when things happened, and what kind of
  # change it was, from the line the harness wrote under the title.
  def about(pull, body)
    tier, reasons = body.match(/^\*\*Tier (\d)\*\*: (.*)$/)&.captures
    { opened_at: pull["created_at"], merged_at: pull["merged_at"], closed_at: pull["closed_at"], merge_commit: pull["merge_commit_sha"], base: pull.dig("base", "sha"),
      moved_to: body.scan(/<!-- harness-move: (\S+) (\S+) -->/).to_h, tier: tier&.to_i,
      size: %w[major minor patch].find { |size| reasons.to_s.match?(/\b#{size}\b/) }, # the largest, when it moves several
      by_model: (body.match?(/^Run `\S+` · agent, /) if body.match?(/^Run `/)) }
  end

  # Every pull request the harness opened, as the list gives them. GitHub lists a repository's
  # pull requests a page at a time, everyone's together, so every page is read: these are the
  # harness's memory of what it proposed and what a person turned down, and a page not read is
  # a pull request forgotten. A repository with more than the limit stops the work and says so.
  PAGE = 100
  MOST_PAGES = 50

  #
  # Only the harness's own: opened by its bot, from a harness/ branch of this same repository.
  # A branch name is only a convention. Anyone who can open a pull request can call a branch
  # harness/x, in a fork or here, and write the hidden lines the harness reads; GitHub itself
  # says who opened it and where its branch is.
  def list(get, bot:)
    all = []
    (1..MOST_PAGES + 1).each do |number|
      page = get.("pulls?state=all&per_page=#{PAGE}&page=#{number}")
      raise "more than #{PAGE * MOST_PAGES} pull requests: too many to read, and reading only some would forget the rest" if number > MOST_PAGES
      all.concat(page)
      break if page.size < PAGE # a page that isn't full is the last
    end
    all.select { |p| ours?(p, bot: bot) }.map { |p| parse(p) }
  end

  def ours?(pull, bot:)
    pull.dig("head", "ref").to_s.start_with?(BRANCH_PREFIX) && !bot.to_s.empty? && pull.dig("user", "login") == bot &&
      !pull.dig("base", "repo", "full_name").nil? && pull.dig("head", "repo", "full_name") == pull.dig("base", "repo", "full_name")
  end

  # Every harness pull request. For each open one: how many commits main has that it lacks, and
  # when it lacks any, whether main already has what it proposes, and whether what main changed
  # since could affect it (playbooks/gems/main_moved.rb). A pull request main has overtaken can be
  # closed; one that isn't affected can be brought up to date; one that is has to be redone.
  def fetch(app, owner:, repo:)
    token = app.token_for(owner:, repo:, permissions: { pull_requests: "read", contents: "read" }).value
    get = ->(path) { app.request(:get, "/repos/#{owner}/#{repo}/#{path}", auth: token) }
    base = nil # the repo's default branch, asked for once and only if a pull request is open
    list(get, bot: app.bot_login).each do |pull|
      next unless pull[:state] == "open"
      base ||= app.default_branch(owner:, repo:, auth: token)
      ahead = get.("compare/#{URI.encode_www_form_component(base)}...#{URI.encode_www_form_component(pull[:branch])}")
      pull[:behind] = ahead.fetch("behind_by")
      next unless pull[:behind].positive?

      # Where the branch left main, and main now. What main changed is the difference.
      left, main = ahead.dig("merge_base_commit", "sha"), ahead.dig("base_commit", "sha")
      read = Hash.new { |h, ref| h[ref] = Base64.decode64(get.("contents/Gemfile.lock?ref=#{ref}").fetch("content")) }
      locks = -> { [read[left], read[main], read[pull[:head]]] }
      main_files, pull_files = files(get.("compare/#{left}...#{main}")), files(ahead)
      pull[:main] = main
      pull[:on_main] = MainMoved.already_there(pull_files:, &locks) if main_files.include?(MainMoved::LOCK)
      pull[:affected_by] = MainMoved.reason(main_files:, pull_files:, moves: pull[:moves], &locks)
      pull[:unaffected] = pull[:affected_by].nil?
    end
  end

  # The files a comparison changed. A renamed file counts under both of its names.
  def files(comparison) = (comparison["files"] || []).flat_map { |f| [f["filename"], f["previous_filename"]] }.compact

  # Close an open pull request that main has overtaken: main already has every version it
  # proposes, so there is nothing left for a person to decide. Or one that a newer version has
  # overtaken (pull[:newer]): the newer one is proposed in its place. Only while its branch is still at
  # the commit the harness last pushed. The body says why, in a line for people and a hidden one
  # the harness reads back. Returns [:closed], or [:left, why] when it isn't as it was read.
  def close(app, owner:, repo:, pull:, now: Time.now)
    token = app.token_for(owner:, repo:, permissions: { pull_requests: "write" }).value
    path = "/repos/#{owner}/#{repo}/pulls/#{pull[:number]}"
    current = app.request(:get, path, auth: token)
    return [:left, "it is #{current["state"]}, not open"] unless current["state"] == "open"
    left_at = current["body"].to_s[/<!-- harness-head: (\h+) -->/, 1]
    return [:left, "its branch isn't as the harness left it"] unless left_at && left_at == current.dig("head", "sha") && left_at == pull[:head]

    on = "Closed by the harness on #{now.utc.strftime("%Y-%m-%d")}"
    note = if pull[:newer]
      "#{on}: a newer version is out (#{pull[:newer].map { |gem| Plain.line(gem, limit: 80) }.join(", ")}), which the harness proposes in place of this.\n\n<!-- harness-closed: newer -->\n"
    else
      "#{on}: `main` already has what this proposes (#{pull[:on_main].map { |gem| Plain.line(gem, limit: 80) }.join(", ")}).\n\n<!-- harness-closed: on-main -->\n"
    end
    app.request(:patch, path, auth: token, body: { state: "closed", body: current["body"].sub(/^<!-- harness-/) { "#{note}#{it}" } })
    [:closed]
  end

  # Turn an open pull request into a draft. A redo can raise the tier of a pull request that was
  # opened ready, and from tier 2 up a pull request is a draft. GitHub's REST API can open a
  # draft but can't make one of an open pull request; its GraphQL API can. `pull` is the pull
  # request as the REST API gave it. Returns [:draft], or [:left, why].
  DRAFT = "mutation($id: ID!) { convertPullRequestToDraft(input: { pullRequestId: $id }) { pullRequest { isDraft } } }"

  def make_draft(app, pull:, auth:)
    return [:draft] if pull["draft"]

    answer = app.request(:post, "/graphql", auth: auth, body: { query: DRAFT, variables: { id: pull.fetch("node_id") } })
    # GraphQL answers 200 whatever happened, with the reasons under "errors".
    return [:draft] if answer.dig("data", "convertPullRequestToDraft", "pullRequest", "isDraft") == true

    [:left, Array(answer["errors"]).filter_map { |e| e["message"] }.join("; ").then { |why| why.empty? ? "GitHub didn't say why" : why }]
  rescue StandardError => e
    [:left, e.message]
  end

  # Bring an open pull request's branch up to date by merging main into it, without redoing the
  # work. Only for a pull request that main's changes can't affect, and only while its branch is
  # still at the commit the harness last pushed. GitHub makes the merge commit, as the harness's
  # bot; pushing it makes CI run again, on the change together with the new main.
  #
  # Returns [:updated, sha], or [:conflict] when it no longer merges cleanly (nothing changed),
  # or [:left, why] when the pull request isn't as it was when it was read.
  def update(app, owner:, repo:, pull:, now: Time.now)
    token = app.token_for(owner:, repo:).value
    path = "/repos/#{owner}/#{repo}"
    current = app.request(:get, "#{path}/pulls/#{pull[:number]}", auth: token)
    return [:left, "it is #{current["state"]}, not open"] unless current["state"] == "open"
    left_at = current["body"].to_s[/<!-- harness-head: (\h+) -->/, 1]
    return [:left, "its branch isn't as the harness left it"] unless left_at && left_at == current.dig("head", "sha") && left_at == pull[:head]

    # Merge the main that was looked at, by its commit, and not whatever main is by now.
    message = "Bring up to date with main at #{pull[:main][0, 7]}\n\n" \
              "Nothing main changed since this was made can affect it, so the work wasn't redone.\n\nHarness-Main: #{pull[:main]}\n"
    merged = begin
      app.request(:post, "#{path}/merges", auth: token, body: { base: pull[:branch], head: pull[:main], commit_message: message })
    rescue GithubApp::Error => e
      return [:conflict] if e.status == 409
      raise
    end
    return [:left, "it already has everything main has"] unless merged["sha"] # 204: nothing to merge
    # If someone pushed in the moment between the check and the merge, their commit is under
    # this one. Then the branch isn't the harness's alone any more, and it says nothing about it.
    return [:left, "its branch was pushed to while it was being brought up to date"] unless merged["parents"].map { |c| c["sha"] } == [left_at, pull[:main]]

    note = "Brought up to date with `main` at `#{pull[:main][0, 7]}` on #{now.utc.strftime("%Y-%m-%d")} without redoing the work: " \
           "nothing `main` changed since can affect it. The evidence above is from the run; CI ran again on the result.\n\n"
    body = current["body"].sub(NOTE, "").sub(/<!-- harness-head: \h+ -->/, "<!-- harness-head: #{merged["sha"]} -->")
    body = body.sub(/^<!-- harness-/) { "#{note}#{it}" }
    app.request(:patch, "#{path}/pulls/#{pull[:number]}", auth: token, body: { body: body })
    [:updated, merged["sha"]]
  end
end
