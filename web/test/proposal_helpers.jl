using Test
using Dates, JSON, YAML
using IssueReview
using OrderedCollections: OrderedDict

const fixture_root = mktempdir()
config_dir() = fixture_root
repo_dirs() = [joinpath(fixture_root, "Fixture")]
include(joinpath(@__DIR__, "..", "src", "proposal_helpers.jl"))

function proposal_file(dir, metadata; body="Body ü\n", newline="\n")
    path = joinpath(dir, "proposal.md")
    write(path, "---" * newline * metadata * newline * "---" * newline * body)
    path
end

@testset "Frontmatter boundaries preserve the body" begin
    mktempdir() do dir
        for nl in ("\n", "\r\n")
            body = "# Grüße" * nl * "---" * nl * "尾部"
            path = proposal_file(dir, "status: review"; body, newline=nl)
            parsed = parse_proposal(path)
            @test parsed.yaml["status"] == "review"
            @test parsed.body == body
            update_yaml!(path, "status", "approved")
            @test parse_proposal(path).yaml["status"] == "approved"
            @test parse_proposal(path).body == body
        end
        path = proposal_file(dir, ""; body="")
        @test isempty(parse_proposal(path).yaml)
        update_yaml!(path, "status", "review")
        @test parse_proposal(path).yaml["status"] == "review"

        for content in ("---\n---\n", "---\r\n---", "---\n \n---\n")
            write(path, content)
            @test isempty(parse_proposal(path).yaml)
            @test isempty(parse_proposal(path).body)
            update_yaml!(path, "status", "review")
            @test parse_proposal(path).yaml["status"] == "review"
        end

        write(path, "---\nstatus: review\n---")
        @test parse_proposal(path).body == ""
        @test parse_proposal(path).yaml["status"] == "review"
        write(path, "Plain body\n---\nnot frontmatter")
        original = read(path, String)
        @test isempty(parse_proposal(path).yaml)
        @test parse_proposal(path).body == original
        @test_throws ArgumentError update_yaml!(path, "status", "approved")
        @test read(path, String) == original

        for metadata in ("- a list", "scalar", "42", "null")
            proposal_file(dir, metadata)
            original = read(path, String)
            @test_throws ArgumentError parse_proposal(path)
            @test_throws ArgumentError update_yaml!(path, "status", "approved")
            @test read(path, String) == original
        end
    end
end

@testset "Comments and responses are a single coherent update" begin
    mktempdir() do dir
        for comments in ("null", "", "[]", "\"\"")
            path = proposal_file(dir, "status: review\ncomments: " * comments)
            @test isempty(parse_comments(parse_proposal(path).yaml))
            respond_proposal!(path, "approved", "Grüße <script>")
            parsed = parse_proposal(path)
            @test parsed.yaml["status"] == "approved"
            saved = parse_comments(parsed.yaml)
            @test length(saved) == 1
            @test endswith(only(saved), "Grüße <script>")
            @test parsed.body == "Body ü\n"
        end
        path = proposal_file(dir, "status: review\ncomments: A complete comment")
        @test parse_comments(parse_proposal(path).yaml) == ["A complete comment"]
        add_comment!(path, "Second comment")
        @test first(parse_comments(parse_proposal(path).yaml)) == "A complete comment"
        @test length(parse_comments(parse_proposal(path).yaml)) == 2
        @test parse_comments(Dict("comments" => 123)) == ["123"]
        @test parse_comments(Dict("comments" => "null")) == ["null"]
        @test parse_comments(Dict("comments" => ["first", 42])) == ["first", "42"]

        for invalid in ("{invalid: mapping}", "[{invalid: mapping}]", "[[nested]]")
            path = proposal_file(dir, "status: review\ncomments: $invalid")
            original = read(path, String)
            @test_throws ArgumentError respond_proposal!(path, "approved", "Cannot append")
            @test_throws ArgumentError respond_proposal!(path, "approved", "")
            @test read(path, String) == original
        end

        path = proposal_file(dir, "status: review\ncomments: []")
        respond_proposal!(path, "skipped", "")
        @test parse_proposal(path).yaml["status"] == "skipped"
        @test isempty(parse_comments(parse_proposal(path).yaml))
        @sync for i in 1:20
            @async add_comment!(path, "comment $i")
        end
        saved = parse_comments(parse_proposal(path).yaml)
        @test length(saved) == 20
        @test all(i -> any(c -> endswith(c, "] comment $i"), saved), 1:20)

        # Force overlapping read/modify/write transactions. Without the lock,
        # all tasks read the same old value and later writes discard increments.
        update_yaml!(path, "count", 0)
        @sync for _ in 1:20
            @async _mutate_frontmatter!(path, "concurrent fixture") do yaml
                count = yaml["count"]
                yield()
                yaml["count"] = count + 1
            end
        end
        @test parse_proposal(path).yaml["count"] == 20

        original = read(path, String)
        @test_throws ErrorException _mutate_frontmatter!(path, "failing fixture") do yaml
            yaml["status"] = "approved"
            error("synthetic mutation failure")
        end
        @test read(path, String) == original
    end
end

@testset "File replacement leaves the previous complete file on failure" begin
    mktempdir() do dir
        path = joinpath(dir, "data.json")
        write(path, "old complete content")
        chmod(path, 0o640)
        @test_throws ErrorException _atomic_write(path) do io
            write(io, "partial")
            error("synthetic serialization failure")
        end
        @test read(path, String) == "old complete content"
        @test readdir(dir) == ["data.json"]
        open(path) do original
            _atomic_write(path) do io
                write(io, "new complete content")
            end
            @test read(original, String) == "old complete content"
        end
        @test read(path, String) == "new complete content"
        @test filemode(path) & 0o777 == 0o640
        @test readdir(dir) == ["data.json"]

        link = joinpath(dir, "alias.json")
        symlink(path, link)
        _atomic_write(io -> write(io, "updated through alias"), link)
        @test islink(link)
        @test read(path, String) == "updated through alias"

        target_dir = joinpath(dir, "directory")
        mkdir(target_dir)
        write(joinpath(target_dir, "keep"), "untouched")
        @test_throws Base.IOError _atomic_write(io -> write(io, "replacement"), target_dir)
        @test read(joinpath(target_dir, "keep"), String) == "untouched"
        @test sort(readdir(dir)) == ["alias.json", "data.json", "directory"]

        missing = joinpath(dir, "missing.json")
        @test_throws ErrorException _atomic_write(missing) do io
            write(io, "partial")
            error("synthetic new-file failure")
        end
        @test !ispath(missing)
        @test sort(readdir(dir)) == ["alias.json", "data.json", "directory"]
    end
    cfg = Dict("responses" => [Dict("label" => "Grüße")], "quick_comments" => [])
    _save_config(cfg)
    @test _load_config() == cfg
    @test JSON.parsefile(_config_path()) == cfg
end

@testset "PR titles support Unicode and number-only slugs" begin
    for (slug, expected) in (
        "12-fix-bug" => "Fix #12: Fix bug",
        "éclair" => "Éclair",
        "12-über" => "Fix #12: Über",
        "🦀-bug" => "🦀 bug",
        "123" => "Fix #123",
        "123-" => "Fix #123",
        "漢字" => "漢字",
    )
        p = (; path=joinpath(fixture_root, slug, "proposal.md"), yaml=Dict{String,Any}())
        @test _generate_pr_title(p) == expected
    end
    p = (; path=joinpath(fixture_root, "123", "proposal.md"), yaml=Dict("title" => "Explicit title"))
    @test _generate_pr_title(p) == "Fix #123: Explicit title"
end

rm(fixture_root; recursive=true)
