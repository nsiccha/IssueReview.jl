using Test, Markdown
using HTMX: h
include(joinpath(@__DIR__, "..", "src", "discussion_helpers.jl"))

html(node) = sprint(show, MIME"text/html"(), node)

@testset "GitHub discussions retain deleted-author content" begin
    @test _gh_login(Dict("author" => Dict("login" => "alice"))) == "alice"
    @test _gh_login(Dict("author" => nothing)) == "unknown"
    @test _gh_login(Dict()) == "unknown"
    @test _gh_login(Dict("author" => Dict())) == "unknown"
    @test _gh_login(Dict("author" => Dict("login" => nothing))) == "unknown"
    @test _gh_login(Dict("author" => Dict("login" => ""))) == "unknown"
    data = Dict(
        "title" => "A discussion",
        "body" => "Original body",
        "author" => nothing,
        "createdAt" => "2026-12-03T04:00:00Z",
        "comments" => [Dict("author" => nothing, "body" => "Deleted author's comment")],
        "reviews" => [Dict("author" => nothing, "state" => "APPROVED", "body" => "Review body")],
    )
    rendered = html(_render_issue_data(data))
    @test occursin("Original body", rendered)
    @test occursin("Deleted author", rendered)
    @test occursin("Review body", rendered)
    @test count("unknown", rendered) == 3
end
