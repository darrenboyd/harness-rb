# What a run was produced by, in a form two runs can be compared on.
#
# A version here is a short digest of the files that hold the thing. It changes when one of them
# changes and at no other time, and nobody has to remember to bump a number. It doesn't say what
# changed; `commit` does that: it is the commit of this repo that was running, so the files
# behind any version can be read.
module Versions
  # The rules: which tier a change is, what to do about it, what counts as a clean base, what a
  # diff may contain, what a pull request claims, and how an agent's report is checked.
  POLICY = %w[playbooks/gems/tier.rb playbooks/gems/family.rb playbooks/gems/decide.rb playbooks/gems/attempt_plan.rb playbooks/gems/baseline.rb playbooks/gems/planned_moved.rb
              playbooks/gems/guards.rb playbooks/gems/proposal.rb worker/project_config.rb worker/check].freeze
  # What the harness tells an agent and lets it do: its standing rules, the task it writes, the
  # shape of the answer it demands, and the script holding the model and the tools allowed. The
  # project's own CLAUDE.md is also given to the agent; that is in the run's record, at the base commit.
  PROMPT = %w[worker/rules.md playbooks/gems/repair_task.rb worker/result.schema.json playbooks/gems/repair].freeze

  module_function

  def policy = digest(POLICY)
  def prompt = digest(PROMPT)

  def digest(paths, root: Rails.root)
    Digest::SHA256.hexdigest(paths.map { |path| "#{path}\0#{root.join(path).read}" }.join("\0"))[0, 12]
  end

  # Deployed, Kamal names the commit the image was built from. In development it is the checkout's
  # commit, marked when files differ from it, because then the commit doesn't say what ran.
  def commit
    ENV["KAMAL_VERSION"].presence || begin
      head = `git -C #{Rails.root.to_s.shellescape} rev-parse HEAD 2>/dev/null`.strip
      dirty = `git -C #{Rails.root.to_s.shellescape} status --porcelain 2>/dev/null`.strip.present?
      head.presence && "#{head}#{"+changes" if dirty}"
    end
  end
end
