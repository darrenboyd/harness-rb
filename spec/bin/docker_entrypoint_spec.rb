require "rails_helper"
require "open3"

RSpec.describe "bin/docker-entrypoint" do
  # Runs it with a home directory of its own, and reports what the command it starts can see.
  def start(env)
    Dir.mktmpdir do |home|
      out, status = Open3.capture2e({ "HOME" => home, "HARNESS_WORKER_SSH_KEY_BASE64" => nil, "HARNESS_WORKER_KNOWN_HOSTS" => nil }.merge(env),
                                    Rails.root.join("bin/docker-entrypoint").to_s, "sh", "-c", 'echo "key in environment: ${HARNESS_WORKER_SSH_KEY_BASE64:-none}"')
      files = %w[id_ed25519 known_hosts].to_h { |name| [ name, (File.read("#{home}/.ssh/#{name}") if File.exist?("#{home}/.ssh/#{name}")) ] }
      mode = File.stat("#{home}/.ssh/id_ed25519").mode & 0o777 if files["id_ed25519"]
      [ out, status.success?, files, mode ]
    end
  end

  it "gives the job role its key and the worker machine's, and hides the key from what it starts" do
    out, ok, files, mode = start("HARNESS_WORKER_SSH_KEY_BASE64" => Base64.strict_encode64("THE KEY\n"), "HARNESS_WORKER_KNOWN_HOSTS" => "worker ssh-ed25519 ABC")

    expect(ok).to be(true)
    expect(files).to eq("id_ed25519" => "THE KEY\n", "known_hosts" => "worker ssh-ed25519 ABC\n")
    expect(mode).to eq(0o600)
    expect(out).to include("key in environment: none")
  end

  it "doesn't start with a key and no machine to expect" do
    out, ok, files, = start("HARNESS_WORKER_SSH_KEY_BASE64" => Base64.strict_encode64("THE KEY\n"))

    expect(ok).to be(false)
    expect(out).to include("HARNESS_WORKER_KNOWN_HOSTS", "ssh-keyscan")
    expect(files.values).to all(be_nil)
  end

  it "asks nothing of the web role, which has no key" do
    _, ok, files, = start({})

    expect(ok).to be(true)
    expect(files.values).to all(be_nil)
  end
end
