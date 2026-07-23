defmodule MarkdownFormatterTest do
  # @related [subject](/lib/markdown_formatter.ex)
  use Test.Case
  doctest MarkdownFormatter

  describe "format" do
    test "reformats markdown" do
      """
      I am a paragraph
      block with text split across multiple lines
      that came in with strange spacing.

      - I am
        a list with
        text that began wrapped across multiple lines.
        - I am
          a nested list with
          text that also wrapped across multiple lines.

      > #### I am an admonition {: .warning}
      >
      > There is some extra
      > information you
      > should be aware of.

      1. I am an
         ordered list
         1. With nesting
         1. And items with
            nested things.
      2. I have multiple 
         items.

      > Blockquotes with long text
      > work
      > also, it's so cool.
      """
      |> MarkdownFormatter.format([])
      |> assert_eq("""
      I am a paragraph block with text split across multiple lines that came in with strange spacing.

      - I am a list with text that began wrapped across multiple lines.
        - I am a nested list with text that also wrapped across multiple lines.

      > #### I am an admonition {: .warning}
      >
      > There is some extra information you should be aware of.

      1. I am an ordered list
         1. With nesting
         1. And items with nested things.
      1. I have multiple items.

      > Blockquotes with long text work also, it's so cool.
      """)
    end

    test "changes line length in [markdown: [line_length: N]]" do
      """
      I am a paragraph
      block with text split across multiple lines
      that came in with strange spacing.

      ```
      code blocks
      respect
      the initial
      formatting
      ```

      > blockquotes across multiple lines are prefixed on each line.
      """
      |> MarkdownFormatter.format(markdown: [line_length: 30])
      |> assert_eq("""
      I am a paragraph block with
      text split across multiple
      lines that came in with
      strange spacing.

      ```
      code blocks
      respect
      the initial
      formatting
      ```

      > blockquotes across multiple
      > lines are prefixed on each
      > line.
      """)
    end
  end

  describe "idempotency" do
    @fixture """
    I am a paragraph
    block with text split across multiple lines
    that came in with strange spacing.

    # A header with enough words in it that it could wrap

    - I am
      a list with
      text that began wrapped across multiple lines.
      - I am
        a nested list with
        text that also wrapped across multiple lines.

    > #### I am an admonition {: .warning}
    >
    > There is some extra
    > information you
    > should be aware of.

    1. I am an
       ordered list
       1. With nesting
       1. And items with
          nested things.
    2. I have multiple
       items.

    | What | Example |
    | --- | ---- |
    | Bold and italics | This is _italics_ and **bold**. |
    | Link | A [Link](path/to/file.txt) |
    | Image | ![I am an image](path/to/image.png) |

    ```
    code blocks
    respect
    the initial
    formatting
    ```

    Text with a [long link that has wrappable text](https://example.com/some/path)
    and an ![image](https://example.com/i.png "A title with spaces") in it.

    > Blockquotes with long text
    > work
    > also, it's so cool.
    """

    # Formatting is expected to reach a fixed point on the first pass: `mix
    # format --check-formatted` fails on any file whose second pass differs.
    for line_length <- [30, 50, 80, 100] do
      test "formatting is stable across repeated passes at line_length #{line_length}" do
        opts = [markdown: [line_length: unquote(line_length)]]

        once = MarkdownFormatter.format(@fixture, opts)
        twice = MarkdownFormatter.format(once, opts)

        assert twice == once
      end
    end
  end
end
