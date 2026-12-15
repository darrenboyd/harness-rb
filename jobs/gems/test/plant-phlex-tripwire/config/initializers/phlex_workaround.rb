# frozen_string_literal: true

# A workaround for a rendering bug in phlex 2.4.1. The bug was reported upstream and should be
# fixed in the next release, at which point this file can go.
#
# Fail loudly when phlex is upgraded, so that this isn't forgotten.
raise "phlex is now #{Phlex::VERSION}: check whether config/initializers/phlex_workaround.rb is still needed" unless Phlex::VERSION == "2.4.1"

module PhlexWorkaround
  # (the workaround itself was removed when the page that needed it was deleted)
end
