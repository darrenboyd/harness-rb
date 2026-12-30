# frozen_string_literal: true

# Text that code didn't write, made safe to put in a pull request.
#
# A pull request's body is written by code, and the harness later reads hidden lines in it as
# its own record (gate/pulls.rb). Some of what the body shows came from elsewhere: a model's
# summary, an advisory's title, the output of a check, all of which pass through a container.
# Such text must not be able to pose as the harness's words or as its record. So it is shown
# only as code, where GitHub renders nothing: no heading, link, image or mention. And it can't
# hold a hidden line, a backtick to end the code with, or a character that doesn't print.
module Plain
  module_function

  # What a gem's name, a version or a piece of work's key looks like. These are printed as they
  # are, in titles, branch names and hidden lines, so anything else is refused, not cleaned.
  WORD = /\A[A-Za-z0-9][A-Za-z0-9_.:+-]{0,199}\z/

  def word?(text) = text.is_a?(String) && text.match?(WORD)

  # One line, as a code span.
  def line(text, limit: 200)
    clean = scrub(text.to_s).gsub(/\s+/, " ").strip
    clean.empty? ? "(nothing)" : "`#{shorten(clean, limit)}`"
  end

  # Several lines, as a code block. Long lines are folded, since GitHub doesn't fold code.
  def block(text, limit: 2000, width: 100)
    lines = shorten(scrub(text.to_s), limit).lines.map(&:strip).reject(&:empty?)
    folded = lines.flat_map { |line| line.scan(/\S.{0,#{width - 1}}(?=\s|\z)|\S+/) }.map(&:strip)
    folded.empty? ? "(nothing)" : "```text\n#{folded.join("\n")}\n```"
  end

  # No backtick, so the code can't be ended from inside. No "<!--" or "-->", so no hidden line.
  # Nothing that doesn't print, or that changes how the text around it reads, but a line break.
  def scrub(text)
    text.scrub("?").gsub(/[^\n[:^cntrl:]]|\p{Cf}/, " ").tr("`", "'").gsub(/<!-+/, "<!").gsub(/-+>/, ">")
  end

  def shorten(text, limit) = text.size > limit ? "#{text[0, limit].rstrip}…" : text
end
