# frozen_string_literal: true

# Text from outside, marked off for a model to read as data: a check's output, a changelog.
#
#   <changelog gem="puma" source="https://…">
#   …the text…
#   </changelog>
#
# The markers mean something only if the text can't write them. So anything in the text that
# looks like the opening or closing marker is taken out, and what is said about the text (which
# gem, where it came from) is cut down to characters that can't end the marker.
module Fence
  module_function

  def wrap(tag, text, **about)
    said = about.map { |key, value| " #{key}=\"#{value.to_s.gsub(/[^\w.:\/~%#?&=+@-]/, "")[0, 300]}\"" }.join
    "<#{tag}#{said}>\n#{inside(tag, text).chomp}\n</#{tag}>"
  end

  # Taken out until nothing is left to take: removing one marker mustn't leave another behind.
  def inside(tag, text)
    marker = %r{<\s*/?\s*#{Regexp.escape(tag)}\b[^>]*>?}i
    text = text.to_s.scrub("?")
    text = text.gsub(marker, "") while text.match?(marker)
    text
  end
end
