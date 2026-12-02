using Test
using HTMX: h
using Markdown
include(joinpath(@__DIR__, "..", "src", "render_helpers.jl"))

html(node) = sprint(show, MIME"text/html"(), node)

@testset "Structured Markdown and comment links" begin
    body = html(h.div(Markdown.parse("**bold** and `<script>&value</script>`")))
    @test occursin("<strong>bold</strong>", body)
    @test occursin("&lt;script&gt;&amp;value&lt;/script&gt;", body)
    @test !occursin("&lt;strong&gt;", body)

    text = "Grüße <script> https://example.org/a?x=1&y=2. Ende"
    linked = html(_linkify(text))
    @test occursin("Grüße &lt;script&gt;", linked)
    @test occursin("href=\"https://example.org/a?x=1&amp;y=2\"", linked)
    @test occursin("https://example.org/a?x=1&amp;y=2</a>. Ende", linked)
    @test !occursin("&amp;amp;", linked)
    @test occursin("https://example.org</a>", html(_linkify("https://example.org")))
    @test occursin("plain &amp; text", html(_linkify("plain & text")))
    @test html(_linkify("")) == "<span></span>"
end

@testset "Diff content and line references" begin
    diff = """
    diff --git a/example.jl b/example.jl
    index 1111111..2222222 100644
    --- a/example.jl
    +++ b/example.jl
    @@ -1,3 +1,3 @@
    ---old
    +++new
     unchanged
    -last_old
    \\ No newline at end of file
    +last_new
    \\ No newline at end of file
    """
    rendered = html(render_diff_html(diff))
    rows = [m.match for m in eachmatch(r"<tr\b.*?</tr>"s, rendered)]
    code_rows = filter(r -> occursin("data-line=", r), rows)
    @test length(code_rows) == 5
    @test occursin("--old", code_rows[1])
    @test occursin("++new", code_rows[2])
    @test occursin("unchanged", code_rows[3])
    @test occursin("last_old", code_rows[4])
    @test occursin("last_new", code_rows[5])
    @test [match(r"data-line=\"(\d+)\"", r).captures[1] for r in code_rows] ==
        ["1", "1", "2", "3", "3"]
    notes = filter(r -> occursin("No newline at end of file", r), rows)
    @test length(notes) == 2
    @test all(r -> !occursin("data-line=", r), notes)
    @test count(r -> occursin("diff-ctx", r), rows) == 1

    # File headers remain hidden, and the final separator is not a source row.
    @test !occursin("1111111", rendered)
    @test !occursin("+++ b/example.jl", rendered)
    @test length(rows) == 8

    # An empty source line is a prefixed line, unlike a trailing split item.
    blank = "diff --git a/x.jl b/x.jl\n--- a/x.jl\n+++ b/x.jl\n@@ -0,0 +1 @@\n+\n"
    @test count("class=\"diff-add\"", html(render_diff_html(blank))) == 1
    @test !occursin("diff-ctx", html(render_diff_html(blank)))

    unsafe = replace(blank, "\n+\n" => "\n+<script>&hello</script>\n")
    safe_html = html(render_diff_html(unsafe))
    @test occursin("&lt;script&gt;&amp;hello&lt;/script&gt;", safe_html)
    @test !occursin("<script>", safe_html)
    @test occursin("(empty diff)", html(render_diff_html("")))
    @test occursin("(no changes vs main)", html(render_diff_html("(no changes vs main)")))

    # Multiple proposal cards must not re-use document-wide source IDs.
    two = html(h.div(render_diff_html(diff), render_diff_html(diff)))
    @test count("diff-hidden-source", two) == 2
    @test !occursin("id=\"diff-file-", two)
    @test !occursin("data-source-id=", two)
end
