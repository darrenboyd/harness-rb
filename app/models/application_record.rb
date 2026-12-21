class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class

  # Two databases with the same tables. The harness works in the first. The second holds only
  # the samples, and is read by the same pages under /samples (ApplicationController#in_world).
  connects_to shards: { default: { writing: :primary }, samples: { writing: :samples } }
end
