# frozen_string_literal: true

require "open3"

# Read what a run's diff really changes, with this side's own git, on this side's own clean
# clone of the project.
#
#   ReadChange.call(repo: "/tmp/x/repo", diff: "runs/a1/changes.diff")
#   # => { "applies" => true, "files" => [{ "path" => "Gemfile.lock", "status" => "M", "mode" => "100644" }],
#   #      "diff" => "diff --git a/Gemfile.lock ...", "lock_after" => "GEM\n ..." }
#
# The diff is text the worker wrote, and a worker that has been taken over chooses every byte of
# it. Reading file names out of that text means agreeing with the worker about how to read it: a
# name with a space in it, or one git writes in quotes, was once invisible to the guards. So the
# guards are never given the worker's text to parse. The diff is applied here, to the commit the
# run started from, and git is asked what changed:
#
#   files       every path that differs, with its mode, from git's own list (NUL-separated, so
#               no name needs quoting; a rename is a removal and an addition)
#   diff        the Gemfile's and the lockfile's changes, written by this git with each whole
#               file as context, so every changed line can be placed under its gem
#   lock_after  the lockfile as the change leaves it
#
# A diff that doesn't apply changes nothing, and the guards refuse it.
module ReadChange
  GEM_FILES = %w[Gemfile Gemfile.lock].freeze

  module_function

  def call(repo:, diff:)
    git = ->(*args) { Open3.capture3("git", "-C", repo, *args) }
    must = lambda do |*args|
      out, err, status = git.(*args)
      raise "git #{args.first} failed: #{err}" unless status.success?
      out
    end
    # The clone is used once per collection. Start each from the commit, whatever came before.
    must.("reset", "--quiet", "--hard")
    must.("clean", "--quiet", "-fdx")
    return { "applies" => true, "files" => [], "diff" => "", "lock_after" => lockfile(git, "HEAD") } if File.zero?(diff)

    _, err, status = git.("apply", "--index", File.expand_path(diff))
    return { "applies" => false, "error" => err.lines.first(3).join.strip, "files" => [], "diff" => "", "lock_after" => nil } unless status.success?

    { "applies" => true, "files" => files(must.("diff", "--cached", "--raw", "-z", "--no-renames", "--no-abbrev")),
      "diff" => must.("diff", "--cached", "--no-renames", "--no-color", "--no-ext-diff", "-U1000000", "--", *GEM_FILES),
      "lock_after" => lockfile(git, "") }
  end

  # ":100644 100755 <sha> <sha> M\0path\0" for each file. The mode is the one it ends up with, or
  # the one it had if it was removed.
  def files(raw)
    raw.split("\0").each_slice(2).map do |meta, path|
      old_mode, new_mode, _, _, status = meta.delete_prefix(":").split(" ")
      { "path" => path, "status" => status, "mode" => status == "D" ? old_mode : new_mode }
    end
  end

  # From the index ("") or a commit, never from the working tree: a lockfile turned into a link
  # must not be followed on this machine.
  def lockfile(git, tree)
    out, _, status = git.("show", "#{tree}:Gemfile.lock")
    status.success? ? out : nil
  end
end
