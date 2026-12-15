# The projects the harness works on are rows in the database, not names in the code. This enrols
# the ones named in HARNESS_PROJECTS, as owner/name separated by spaces, for a first install:
#
#   HARNESS_PROJECTS="acme/shop acme/blog" bin/rails db:seed
#
# This checks nothing. `bin/rails harness:enrol REPO=owner/name` is the way to add a project to a
# running deployment: it checks the harness can work on the repo first.
#
# Safe to run again: a project that exists is left as it is, so budgets changed since are kept.
# A new database is built from db/schema.rb, not by running the migrations.
ENV.fetch("HARNESS_PROJECTS", "").split.each do |full_name|
  owner, repo = full_name.split("/", 2)
  abort "HARNESS_PROJECTS: #{full_name.inspect} is not owner/name" unless owner.present? && repo.present?
  Project.find_or_create_by!(name: repo) { it.assign_attributes(owner:, repo:) }
end
