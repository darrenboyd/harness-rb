# Where the harness keeps what must outlive a deploy and be seen by every process: the run
# records (runs/), the detections (detections/) and the stop file (state/).
#
# In development that is the checkout. Deployed, the code lives in an image that is replaced at
# each deploy, and the pages and the jobs are separate containers, so it is a directory named by
# HARNESS_DATA, on a volume both mount. The scripts read the same variable.
module DataDir
  def self.path = Pathname(ENV.fetch("HARNESS_DATA") { Rails.root.to_s })
end
