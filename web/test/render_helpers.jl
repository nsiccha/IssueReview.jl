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

@testset "File identities from real Git patch output" begin
    mktempdir() do repo
        git(args...) = read(`git -C $repo -c core.quotePath=true $args`, String)
        git("init", "--quiet", "--initial-branch=main")
        git("config", "core.fileMode", "true")
        names = ["plain.jl", "src/b/file.jl", "a b/space b/file.jl", "über.jl",
                 "tab\tfile.jl", "line\nfile.jl", "quote\"file.jl", "back\\slash.jl",
                 "<script>&.jl", "assets b/payload.bin", "assets b/über.bin"]
        for name in names
            path = joinpath(repo, name)
            mkpath(dirname(path))
            write(path, endswith(name, ".bin") ? "old\0binary" : "old\n")
        end
        git("add", ".")
        git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
            "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "Fixture")
        patch(name) = git("diff", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", "--", name)
        summary(name) = html(h.summary(class="diff-file-header")(name))
        file_attribute(name) = match(r"data-file=\"[^\"]*\"", html(h.div(; data_file=name)())).match

        for name in names
            write(joinpath(repo, name), endswith(name, ".bin") ? "new\0binary" : "new\n")
            rendered = html(render_diff_html(patch(name)))
            @test occursin(summary(name), rendered)
            @test occursin(file_attribute(name), rendered)
            @test !occursin("<script>", rendered)
            if endswith(name, ".jl")
                @test occursin("language-julia", rendered)
            end
        end

        # A deletion names the old path; /dev/null is not its display identity.
        deleted = "src/b/file.jl"
        rm(joinpath(repo, deleted))
        rendered = html(render_diff_html(patch(deleted)))
        @test occursin(summary(deleted), rendered)
        @test occursin(file_attribute(deleted), rendered)
        @test !occursin("/dev/null", rendered)

        # Mode-only changes have no ---/+++ pair or hunk to disambiguate names.
        mode_only = "a b/space b/file.jl"
        write(joinpath(repo, mode_only), "old\n")
        chmod(joinpath(repo, mode_only), 0o755)
        @test !occursin("@@", patch(mode_only))
        @test occursin(summary(mode_only), html(render_diff_html(patch(mode_only))))

        # Rename headers have no a/ or b/ prefix, even if the name starts b/.
        write(joinpath(repo, "plain.jl"), "old\n")
        renamed = "b/new b/name ü.jl"
        mkpath(dirname(joinpath(repo, renamed)))
        git("mv", "plain.jl", renamed)
        diff = git("diff", "--cached", "--find-renames", "--src-prefix=a/", "--dst-prefix=b/")
        @test occursin("rename to ", diff)
        @test !occursin("@@", diff)
        rendered = html(render_diff_html(diff))
        @test occursin(summary(renamed), rendered)
        @test occursin(file_attribute(renamed), rendered)

        # A filename can itself start with an extended-header label.
        renamed_again = "copy to next.jl"
        git("mv", renamed, renamed_again)
        diff = git("diff", "--cached", "--find-renames", "--src-prefix=a/", "--dst-prefix=b/")
        @test occursin("rename to copy to next.jl", diff)
        rendered = html(render_diff_html(diff))
        @test occursin(summary(renamed_again), rendered)
        @test occursin(file_attribute(renamed_again), rendered)
    end
end
