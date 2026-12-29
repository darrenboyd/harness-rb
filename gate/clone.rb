# frozen_string_literal: true

require "open3"

# Clone a repo with a short-lived token, and try once more when GitHub says the repo isn't there.
#
#   Clone.call(url: "https://github.com/owner/name.git", token: "...", destination: "/tmp/x/repo", options: ["--depth", "1"])
#   # => [true, ""] or [false, "what git said"]
#
# A private repo answers "not found" to a credential it doesn't recognise. A token is used the
# moment it is granted, and now and then GitHub's git servers haven't heard of it yet: the same
# clone a few seconds later works. Any other failure is returned as it is: trying again
# wouldn't help a repo that really is gone, and a network that hangs has its own time limit.
module Clone
  PAUSE = 5 # seconds before the second try
  NOT_FOUND = /Repository not found|repository '.*' not found/

  module_function

  def call(url:, token:, destination:, options: [], pause: PAUSE, git: method(:git), wait: method(:sleep), say: ->(line) { warn line })
    out, ok = git.call(env(token), options, url, destination)
    return [ok, out] if ok || out !~ NOT_FOUND

    say.call("clone: GitHub said the repository was not found; trying once more in #{pause} seconds")
    wait.call(pause)
    out, ok = git.call(env(token), options, url, destination)
    [ok, out]
  end

  # git gets the token through its environment, so it never appears in a command line, in the
  # clone's remote URL or in its .git/config.
  def env(token)
    {
      "HARNESS_GH_TOKEN" => token,
      "GIT_CONFIG_COUNT" => "1",
      "GIT_CONFIG_KEY_0" => "credential.helper",
      "GIT_CONFIG_VALUE_0" => '!f() { echo username=x-access-token; echo "password=$HARNESS_GH_TOKEN"; }; f',
      "GIT_TERMINAL_PROMPT" => "0",
      # A connection that goes quiet fails after a minute, where git would otherwise wait for ever:
      # under 1000 bytes a second for 60 seconds. The scripts that call this set the same for their own clones.
      "GIT_HTTP_LOW_SPEED_LIMIT" => ENV.fetch("GIT_HTTP_LOW_SPEED_LIMIT", "1000"),
      "GIT_HTTP_LOW_SPEED_TIME" => ENV.fetch("GIT_HTTP_LOW_SPEED_TIME", "60")
    }
  end

  def git(env, options, url, destination)
    out, status = Open3.capture2e(env, "git", "clone", "--quiet", *options, url, destination)
    [out, status.success?]
  end
end
