# Run with --project=web/app. All reads and writes stay in synthetic data.
using Test
using IssueReviewWeb
using IssueReviewWeb.HTMXObjects: @htmx, route!, dispatch

const fixture_root = mktempdir()
@eval IssueReviewWeb.IssueReview issues_root() = $fixture_root

@htmx struct ReviewTestMount
    @include review = IssueReviewWeb.AppContext()
end

@testset "Mounted review routes and structured content" begin
    proposal_dir = joinpath(fixture_root, "Fixture", "proposals", "sample")
    mkpath(proposal_dir)
    write(joinpath(proposal_dir, "proposal.md"), """
    ---
    status: review
    comments:
      - "Grüße <script> https://example.org/a?x=1&y=2."
    ---
    **Proposal body** and `<script>&value</script>`
    """)
    write(joinpath(fixture_root, "CLAUDE.md"), "**Instructions** and `<tag>&value</tag>`")
    route!(ReviewTestMount())
    for (url, expected) in [("/review/", "<strong>Proposal body</strong>"),
                            ("/review/instructions", "<strong>Instructions</strong>"),
                            ("/review/proposal/sample", "<strong>Proposal body</strong>"),
                            ("/review/config", "Response Buttons")]
        response = dispatch(:GET, url; headers=["HX-Request" => "true"], operation_policy=:blocking)
        body = String(response.body)
        @test response.status == 200
        @test !any(p -> lowercase(first(p)) == "x-htmxo-error-id", response.headers)
        @test occursin(expected, body)
        @test !occursin("&lt;strong&gt;", body)
        @test !occursin(r"(?:href|hx-get|hx-post|hx-push-url)=\"/(?!review(?:/|\"))", body)
        if occursin("Proposal body", body)
            @test occursin("href=\"https://example.org/a?x=1&amp;y=2\"", body)
            @test occursin("&lt;script&gt;&amp;value&lt;/script&gt;", body)
        end
    end

    page = dispatch(:GET, "/review/"; operation_policy=:blocking)
    body = String(page.body)
    @test page.status == 200
    @test !any(p -> lowercase(first(p)) == "x-htmxo-error-id", page.headers)
    @test count("<html", body) == 1
    @test occursin("<strong>Proposal body</strong>", body)
    @test occursin("htmx.org@2.0.11", body)
    @test count("prismjs@1.30.0/prism.min.js", body) == 1
    @test !occursin("id=\"htmxo-prism\"", body)

    saved = dispatch(:POST, "/review/save_config";
        headers=["Content-Type" => "application/x-www-form-urlencoded", "HX-Request" => "true"],
        body="config_json=" * IssueReviewWeb.escapeuri("{\"responses\":[],\"quick_comments\":[]}"),
        operation_policy=:blocking)
    @test saved.status == 200
    @test any(p -> lowercase(first(p)) == "hx-redirect" && last(p) == "/review/config", saved.headers)
    @test isempty(IssueReviewWeb.JSON.parsefile(joinpath(fixture_root, "review-config.json"))["responses"])
    @test !any(id -> id.name == "Revise", keys(Base.loaded_modules))
end
