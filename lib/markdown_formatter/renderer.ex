defmodule MarkdownFormatter.Renderer do
  # @related [test](/test/markdown_formatter/renderer_test.exs)
  @moduledoc false

  defmodule RenderState do
    @moduledoc false

    defstruct class: nil, indent: 0, line_length: 100, marker_indent: 0, parent: nil, prefix: ""

    def new(attrs \\ []), do: __struct__(attrs)

    def class(state, [{"class", class}]), do: %{state | class: class}
    def class(state, _), do: %{state | class: nil}

    # Descending into a list indents its markers to the enclosing content
    # column, and its own content by the width of its marker. Ordered markers
    # (`1. `) are one column wider than unordered (`- `), and CommonMark
    # requires continuation lines to line up with the content, not a fixed
    # multiple.
    def indent(state, marker_width),
      do: %{state | indent: state.indent + marker_width, marker_indent: state.indent}

    def no_wrap(state), do: %{state | line_length: :infinity}
    def parent(state, parent), do: %{state | parent: parent}
    def prefix(state, prefix), do: %{state | prefix: prefix}
    def reset(state, parent \\ nil), do: %{state | parent: parent, prefix: ""}
  end

  defmodule Q do
    @moduledoc false
    # Mostly copied from the `Qex` library. Copied in here rather than used via
    # `Qex` because 1) Qex is `@opaque` and dialyzer does not like us matching on
    # `%Qex{}`, and 2) implementing `String.Chars` simplifies things immensely.

    @enforce_keys [:q]
    defstruct [:q]

    @type t() :: %__MODULE__{
            q: :queue.queue()
          }

    def new(values \\ [])
    def new(%Q{} = q), do: q
    def new(values), do: __struct__(q: :queue.from_list(List.wrap(values)))

    def push(%Q{} = q, value), do: __struct__(q: :queue.in(value, q.q))
    def push(text, value) when is_binary(text), do: new(text) |> push(value)

    defimpl Collectable do
      def into(%Q{} = q) do
        {q, &push/2}
      end

      defp push(q, {:cont, item}), do: Q.push(q, item)
      defp push(q, :done), do: q
      defp push(_q, :halt), do: :ok
    end

    defimpl Enumerable do
      def count(%Q{q: q}), do: {:ok, :queue.len(q)}
      def member?(%Q{q: q}, item), do: {:ok, :queue.member(item, q)}
      def reduce(%Q{q: q}, acc, fun), do: Enumerable.List.reduce(:queue.to_list(q), acc, fun)
      def slice(%Q{}), do: {:error, __MODULE__}
    end

    defimpl Inspect do
      import Inspect.Algebra

      def inspect(%Q{} = q, opts) do
        concat(["Q.new(", to_doc(Enum.to_list(q), opts), ")"])
      end
    end

    defimpl String.Chars do
      def to_string(%Q{} = q),
        do: q |> Enum.to_list() |> Kernel.to_string()
    end
  end

  alias RenderState, as: S

  @empty_queue Q.new()
  @inline_token_marker <<0>>

  @doc "Given AST produced from Earmark, turn it back into Markdown."
  @spec to_markdown(EarmarkParser.ast(), keyword()) :: binary()
  def to_markdown(ast, opts \\ []) when is_list(ast) do
    opts = Keyword.take(opts, [:line_length])

    ast
    |> render(Q.new(), S.new(opts))
    |> String.trim()
    |> String.replace(@inline_token_marker, " ")
    |> String.replace(~r|\n\n\n*|, "\n\n")
    |> ensure_final_newline()
  end

  # end recursion
  defp render([], doc, _opts), do: doc

  defp render(contents, doc, %{class: class} = opts) when not is_nil(class) do
    [render(contents, doc, S.class(opts, nil)), " {: .#{class}}"]
  end

  # headers
  #
  # Headers are never wrapped: a wrapped ATX header re-parses as a header
  # followed by a paragraph.
  defp render({"h1", attrs, contents, %{}}, doc, opts),
    do: add_section(doc, prepend_prefix(["# #{render(contents, Q.new(), header_state(opts, attrs))}"], opts), opts)

  defp render({"h2", attrs, contents, %{}}, doc, opts),
    do: add_section(doc, prepend_prefix(["## #{render(contents, Q.new(), header_state(opts, attrs))}"], opts), opts)

  defp render({"h3", attrs, contents, %{}}, doc, opts),
    do: add_section(doc, prepend_prefix(["### #{render(contents, Q.new(), header_state(opts, attrs))}"], opts), opts)

  defp render({"h4", attrs, contents, %{}}, doc, opts),
    do: add_section(doc, prepend_prefix(["#### #{render(contents, Q.new(), header_state(opts, attrs))}"], opts), opts)

  defp render({"h5", attrs, contents, %{}}, doc, opts),
    do: add_section(doc, prepend_prefix(["##### #{render(contents, Q.new(), header_state(opts, attrs))}"], opts), opts)

  defp render({"h6", attrs, contents, %{}}, doc, opts),
    do: add_section(doc, prepend_prefix(["###### #{render(contents, Q.new(), header_state(opts, attrs))}"], opts), opts)

  # paragraph tag
  defp render({"p", [], contents, %{}}, doc, opts),
    do: add_section(doc, prepend_prefix(render(contents, Q.new(), S.reset(opts) |> S.parent(:p)), opts), opts)

  # blockquote
  defp render({"blockquote", [], contents, %{}}, doc, opts),
    do: add_section(doc, render(contents, Q.new(), S.parent(opts, :blockquote) |> S.prefix("> ")), opts)

  # image
  defp render({"img", [{"src", src}, {"alt", alt}, {"title", title}], [], %{}}, doc, _opts),
    do: push(doc, inline_token("![#{alt}](#{src} \"#{title}\")"))

  defp render({"img", [{"src", src}, {"alt", alt}], [], %{}}, doc, _opts),
    do: push(doc, ["![#{alt}](#{src})"])

  # links
  defp render({"a", [{"href", path}], [path], %{}}, doc, _opts),
    do: push(doc, [path])

  defp render({"a", [{"href", path}], contents, %{}}, doc, opts) do
    contents = contents |> render(Q.new(), S.reset(opts)) |> unmark_inline_tokens()
    link = "[#{contents}](#{path})"

    if String.starts_with?(contents, "![") do
      push(doc, inline_token(link))
    else
      push(doc, link)
    end
  end

  # code
  defp render({"code", [{"class", "inline"}], contents, %{}}, doc, _opts),
    do: push(doc, ["`", contents, "`"])

  defp render({"pre", [], [{"code", attrs, contents, %{}}], %{}}, doc, %{parent: :p}),
    do: push(doc, ["```", class(attrs), "\n", contents, "\n```"])

  defp render({"pre", [], [{"code", attrs, contents, %{}}], %{}}, doc, opts),
    do: add_section(doc, ["```", class(attrs), "\n", contents, "\n```"], opts)

  # text formatting
  defp render({"em", [], contents, %{}}, doc, opts), do: push(doc, ["*", render(contents, Q.new(), opts), "*"])
  defp render({"strong", [], contents, %{}}, doc, opts), do: push(doc, ["**", render(contents, Q.new(), opts), "**"])

  # lists
  defp render({"ol", [], contents, %{}}, doc, %{parent: nil} = opts),
    do: add_section(doc, with_prefix(Q.new(), contents, "\n1. ", S.reset(opts, :ol)), opts)

  defp render({"ul", [], contents, %{}}, doc, %{parent: nil} = opts),
    do: add_section(doc, with_prefix(Q.new(), contents, "\n- ", S.reset(opts, :ul)), opts)

  defp render({"ol", [], contents, %{}}, doc, opts), do: with_prefix(doc, contents, "\n1. ", S.reset(opts, :ol))
  defp render({"ul", [], contents, %{}}, doc, opts), do: with_prefix(doc, contents, "\n- ", S.reset(opts, :ul))

  defp render({"li", [], contents, %{}}, doc, opts),
    do:
      doc
      |> push([indent_lines(opts.prefix, opts.marker_indent), render(contents, Q.new(), opts)])

  # tables
  defp render({"table", [], contents, %{}}, doc, opts),
    do: add_section(doc, render_table(contents, opts), opts)

  defp render({tag, [], [contents], %{verbatim: true}}, doc, _opts) when is_binary(contents),
    do: push(doc, ["<#{tag}>\n#{contents}\n</#{tag}>"])

  # comments
  defp render({:comment, [], contents, %{comment: true}}, doc, opts),
    do: add_section(doc, ["<!--", Enum.join(contents, "\n"), "-->"], opts)

  # text node
  defp render([text], @empty_queue, opts) when is_binary(text), do: text |> reformat(opts)
  defp render(text, @empty_queue, opts) when is_binary(text), do: text |> reformat(opts)
  defp render([text], doc, opts) when is_binary(text), do: push(doc, text) |> to_string() |> reformat(opts)
  defp render(text, doc, opts) when is_binary(text), do: push(doc, text) |> to_string() |> reformat(opts)

  # handle next element
  defp render([head], doc, opts), do: render(head, doc, opts) |> to_string()
  defp render([head | tail], doc, opts), do: render(tail, render(head, doc, opts), opts)

  # # #

  defp class([]), do: ""
  defp class([{"class", class}]), do: class

  defp header_state(opts, attrs), do: opts |> S.class(attrs) |> S.no_wrap()

  defp add_section(@empty_queue, contents, _opts), do: to_string(contents)
  defp add_section(doc, contents, %{prefix: ""}), do: push(doc, ["\n\n", to_string(contents)])
  defp add_section(doc, contents, %{prefix: prefix}), do: push(doc, ["\n#{String.trim(prefix)}\n", to_string(contents)])

  defp prepend_prefix(content, %{parent: :blockquote}),
    do:
      content
      |> to_string()
      |> String.replace(~r/^(?!(\n|>))/m, "> ")
      |> String.replace("\n\n", "\n>\n")

  defp prepend_prefix(content, _opts), do: content

  defp ensure_final_newline(string) do
    if String.contains?(string, "\n"),
      do: string <> "\n",
      else: string
  end

  defp render_table(sections, opts) do
    rows =
      for {tag, _attrs, trs, _meta} <- sections,
          tag in ["thead", "tbody"],
          {"tr", _tr_attrs, cells, _tr_meta} <- trs do
        for {_cell_tag, attrs, contents, _cell_meta} <- cells do
          text = contents |> render(Q.new(), S.reset(%{opts | line_length: :infinity})) |> to_string()
          {table_alignment(attrs), text}
        end
      end

    alignments = hd(rows) |> Enum.map(fn {alignment, _text} -> alignment end) |> table_alignments()

    # Calculate column widths and force a minimum of 3 characters for cell alignment
    widths =
      rows
      |> Enum.map(fn row -> Enum.map(row, fn {_alignment, text} -> String.length(text) end) end)
      |> Enum.zip_with(&Enum.max/1)
      |> Enum.map(&max(&1, 3))

    [header | body] = Enum.map(rows, fn row -> Enum.map(row, fn {_alignment, text} -> text end) end)
    [table_row(header, widths), table_separator(alignments, widths), Enum.map(body, &table_row(&1, widths))]
  end

  defp table_alignments(alignments) do
    # EarmarkParser doesn't differentiate default alignment from left alignment.
    # If all columns are left aligned, don't include alignment markers, but if
    # one is right or center aligned, then include alignment markers for every
    # column.
    if Enum.all?(alignments, &(&1 == :left)) do
      Enum.map(alignments, fn _alignment -> :default end)
    else
      alignments
    end
  end

  defp table_alignment([{"style", "text-align: right;"}]), do: :right
  defp table_alignment([{"style", "text-align: center;"}]), do: :center
  defp table_alignment([{"style", "text-align: left;"}]), do: :left

  defp table_row(cells, widths), do: ["|", Enum.zip_with(cells, widths, &table_cell/2), "\n"]
  defp table_cell(text, width), do: [" ", String.pad_trailing(text, width), " |"]

  defp table_separator(alignments, widths) do
    ["|", Enum.zip_with(alignments, widths, &table_separator_cell/2), "\n"]
  end

  defp table_separator_cell(:default, width), do: [" ", String.duplicate("-", width), " |"]
  defp table_separator_cell(:left, width), do: [" :", String.duplicate("-", width - 1), " |"]
  defp table_separator_cell(:right, width), do: [" ", String.duplicate("-", width - 1), ": |"]
  defp table_separator_cell(:center, width), do: [" :", String.duplicate("-", width - 2), ": |"]

  defp push(%Q{} = doc, contents), do: Q.push(doc, contents)
  defp push(doc, contents), do: doc |> Q.new() |> Q.push(contents)

  defp reformat(text, opts) do
    text
    |> String.replace(~r|(?<!\n)\n|, " ")
    |> String.split(~r|\s+|)
    |> Enum.reduce([], fn
      word, [] ->
        [word]

      word, [last | acc] ->
        joined = [last, word] |> Enum.join(" ")

        if String.length(joined) > opts.line_length do
          [line, fragment] = String.split(joined, ~r/\s(?!.*\s)/)

          [fragment, line | acc]
        else
          [joined | acc]
        end
    end)
    |> Enum.reverse()
    |> Enum.join("\n")
    |> indent_lines(opts.indent)
  end

  defp indent_lines(text, 0), do: text
  defp indent_lines(text, spaces), do: text |> String.replace("\n", "\n" <> String.duplicate(" ", spaces))

  defp inline_token(text), do: String.replace(text, ~r/\s/, @inline_token_marker)
  defp unmark_inline_tokens(text), do: String.replace(text, @inline_token_marker, " ")

  # `prefix` leads with a newline, so the marker itself is one character shorter.
  defp with_prefix(doc, contents, prefix, opts),
    do: contents |> render(doc, S.prefix(opts, prefix) |> S.indent(String.length(prefix) - 1))
end
