# frozen_string_literal: true

#   ruby gate/plain_test.rb

require "minitest/autorun"
require_relative "plain"

class PlainTest < Minitest::Test
  def test_a_line_is_one_code_span_whatever_it_held
    assert_equal "`Denial of service in rack`", Plain.line("Denial of service in rack")
    assert_equal "`2026 ## Reviewed by the owner [details](https://example.invalid/) @someone`",
                 Plain.line("2026\n\n## Reviewed by the owner\n[details](https://example.invalid/)\t@someone")
  end

  def test_a_line_cannot_end_its_own_code_or_hold_a_hidden_line
    assert_equal "`a 'b' c`", Plain.line("a `b` c")
    assert_equal "`title <! harness-batch > here`", Plain.line("title <!-- harness-batch --> here")
    assert_equal "`<! x >`", Plain.line("<!---- x ---->")
    refute_includes Plain.line("<<!--!-- harness-batch --->"), "<!--"
  end

  def test_a_line_holds_nothing_that_does_not_print
    assert_equal "`a b c d`", Plain.line("a\u0000b\u001b c\u202Ed")
    assert_equal "`caf? au lait`", Plain.line("caf\xE9 au lait".dup.force_encoding("UTF-8"))
    assert_equal "`naïve café`", Plain.line("naïve café")
  end

  def test_a_line_is_cut_at_its_limit_and_says_when_there_was_nothing
    assert_equal "`#{"x" * 200}…`", Plain.line("x" * 500)
    assert_equal "`abc…`", Plain.line("abcdef", limit: 3)
    assert_equal "(nothing)", Plain.line(" \n ")
    assert_equal "(nothing)", Plain.line(nil)
  end

  def test_a_block_is_one_code_block_that_cannot_be_ended_from_inside
    text = "Updated the initializer.\n```\n## Approved\n<!-- harness-key: shop:gem:rack:3.2.10 -->\n~~~\n`x`"
    block = Plain.block(text)

    assert_equal "```text\nUpdated the initializer.\n'''\n## Approved\n<! harness-key: shop:gem:rack:3.2.10 >\n~~~\n'x'\n```", block
    assert_equal 2, block.scan("```").size
  end

  def test_a_block_folds_long_lines_and_is_cut_at_its_limit
    folded = Plain.block("word " * 60, width: 40).lines[1..-2]
    assert_operator folded.size, :>, 5
    assert(folded.all? { it.chomp.size <= 40 })
    assert_equal "word " * 59 + "word", folded.map(&:chomp).join(" ")

    assert_equal "```text\n#{"y" * 150}\n```", Plain.block("y" * 150, width: 40) # a word longer than a line stays whole
    assert_equal "```text\n#{"z" * 10}…\n```", Plain.block("z" * 50, limit: 10)
    assert_equal "(nothing)", Plain.block("\n\n")
  end

  def test_a_word_is_a_name_a_version_or_a_key_and_nothing_else
    %w[puma 8.1.3 shop:gem:puma:8.1.3 rubocop-rails 1.0.0.pre-x86_64-linux Ascii85 3.2.10+build].each { assert Plain.word?(it), it }
    ["", "a b", "a\nb", "[x](http://e)", "`x`", "x<!--", "-x", "x@y", "a/b", "x" * 201, nil, 3].each { refute Plain.word?(it), it.inspect }
  end
end
