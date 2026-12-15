# One flag that stops the harness: no run starts and nothing is pushed while it is on.
#
# It is a file, state/stop, holding the reason. A file because two different programs must obey
# it: this app, before it starts a run, and control/propose, the script that holds the credential
# that can push, just before it pushes. Work already running in a container is left to finish;
# what it produces can't go anywhere.
#
#   bin/rails "harness:stop[the reason]"    bin/rails harness:resume
module KillSwitch
  module_function

  def path = Rails.env.test? ? Rails.root.join("state/stop.test") : DataDir.path.join("state/stop")
  def on? = path.exist?
  def reason = on? ? path.read.strip : nil

  def engage(reason)
    path.dirname.mkpath
    path.write("#{reason.presence || "no reason given"} (#{Time.current.utc.iso8601})\n")
  end

  def release = FileUtils.rm_f(path)
end
