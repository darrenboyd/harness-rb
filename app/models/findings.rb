# What the detector found the last time it looked at each project: the detector's page.
#
# The detector's findings are kept on the work they became (WorkItem#facts), so this reads them
# back from there. Only what the latest look found is listed: work it found earlier and no longer
# finds is the dispatcher's business, not the detector's.
class Findings
  # One project: when the detector last found anything, what went wrong in the latest job's turn
  # there (if it did), and what that last look found.
  Looked = Data.define(:project, :at, :error, :items)

  def self.all
    items = WorkItem.open.where.not(last_seen_at: nil).order(:tier, :key).group_by(&:project)
    Project.order(:name).map do |project|
      found = items.fetch(project.name, [])
      at = found.filter_map(&:last_seen_at).max
      Looked.new(project: project.name, at:, error: last_error(project.name), items: found.select { it.last_seen_at == at })
    end
  end

  # The error of the latest job's turn at a project, if that turn failed. Detection is a turn's
  # first step, and a turn that fails there says so.
  def self.last_error(project)
    record = JobRecord.where(dry: false).where("projects @> ?", [ { name: project } ].to_json).recent.first or return
    record.projects.find { it["name"] == project }["error"]
  end
end
