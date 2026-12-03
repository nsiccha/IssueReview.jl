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
        @test !occursin(r"(?:href|hx-get|hx-post|hx-push-url)=\"/(?!review(?:/|\?|\"))", body)
        if occursin("Proposal body", body)
            @test occursin("href=\"https://example.org/a?x=1&amp;y=2\"", body)
            @test occursin("&lt;script&gt;&amp;value&lt;/script&gt;", body)
        end
    end

    page = dispatch(:GET, "/review/"; operation_policy=:blocking)
    body = String(page.body)
    @test page.status == 200
    @test !any(p -> lowercase(first(p)) == "x-htmxo-error-id", page.headers)
    markup = replace(body, r"<script\b[^>]*>.*?</script>"is => "")
    @test count(r"<html\b", markup) == 1
    @test count(r"<head\b", markup) == 1
    @test count(r"<body\b", markup) == 1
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
    @test !isdefined(IssueReviewWeb, :Revise)
end

# All execution below uses a synthetic runner and a local bare Git remote.
# No fixture script, GitHub command or real proposal is executed.
const fake_started = Channel{Nothing}(16)
const fake_release = Channel{Nothing}(16)
const fake_calls = Ref(0)
function IssueReviewWeb._run_mwe_safe(script::String, dir::String, label::String)
    fake_calls[] += 1
    put!(fake_started, nothing)
    take!(fake_release)
    (; exit_code=0, output="synthetic $label result")
end

function review_request(method, path; kwargs...)
    response = dispatch(method, "/review/" * path;
        headers=["Content-Type" => "application/x-www-form-urlencoded", "HX-Request" => "true"],
        operation_policy=:blocking, kwargs...)
    @test response.status in (200, 204)
    @test !any(p -> lowercase(first(p)) == "x-htmxo-error-id", response.headers)
    response
end

git_at(dir, args...) = readchomp(Cmd(["git", "-C", dir, args...]))

@testset "Proposal identity and passive MWE routes" begin
    rm(joinpath(fixture_root, "review-config.json"))
    one = joinpath(fixture_root, "Fixture", "proposals", "sample", "proposal.md")
    two = joinpath(fixture_root, "Other ü", "proposals", "sample", "proposal.md")
    mkpath(dirname(two))
    write(two, "---\nstatus: review\ncomments: null\n---\nSecond proposal\n")
    key1, key2 = IssueReviewWeb.proposal_key(one), IssueReviewWeb.proposal_key(two)
    @test key1 != key2
    @test IssueReviewWeb.find_proposal(key1) == one
    @test IssueReviewWeb.find_proposal(key2) == two
    @test isnothing(IssueReviewWeb.find_proposal("sample"))
    @test isnothing(IssueReviewWeb.find_proposal("../sample"))
    hidden = joinpath(fixture_root, "Fixture", "proposals", "_triage", "proposal.md")
    mkpath(dirname(hidden))
    write(hidden, "---\nstatus: review\n---\nTriage proposal\n")
    @test IssueReviewWeb.find_proposal("_triage") == hidden
    @test IssueReviewWeb.find_proposal(IssueReviewWeb.proposal_key(hidden)) == hidden
    @test all(p -> p.path != hidden, IssueReviewWeb.list_proposals())
    # One proposal without a Git comparison must not break another's response.
    unavailable = mktempdir()
    IssueReviewWeb.update_yaml!(one, "worktree", unavailable)
    IssueReviewWeb._async_issues.diff(unavailable)
    before = read(one, String)
    review_request(:POST, "respond/$key2/changes-requested"; body="msg=Second-only")
    @test read(one, String) == before
    @test IssueReviewWeb.parse_proposal(two).yaml["status"] == "changes-requested"
    @test occursin("Second-only", read(two, String))
    before_two = read(two, String)
    review_request(:POST, "respond/sample/rejected"; body="msg=ambiguous")
    @test read(one, String) == before
    @test read(two, String) == before_two
    listing = String(review_request(:GET, "").body)
    @test occursin("id=\"proposal-$key1\"", listing)
    @test occursin("id=\"proposal-$key2\"", listing)
    @test occursin("/review/pr_form/$key2", listing)
    @test occursin("Diff unavailable", listing)
    unavailable_poll = review_request(:GET, "worktree_diff?path=" * IssueReviewWeb.escapeuri(unavailable) * "&current_hash=old")
    @test occursin("Diff unavailable", String(unavailable_poll.body))

    worktree = mktempdir() # Deliberately no "worktree" substring.
    git_at(worktree, "init", "-b", "review-fixture")
    git_at(worktree, "config", "user.name", "Synthetic test")
    git_at(worktree, "config", "user.email", "fixture@example.invalid")
    mkpath(joinpath(worktree, "mwe"))
    script = joinpath(worktree, "mwe", "trap.jl")
    write(script, "error(\"must never execute this fixture\")\n")
    write(joinpath(worktree, "unchanged.txt"), "base\n")
    git_at(worktree, "add", ".")
    git_at(worktree, "commit", "-m", "fixture")
    git_at(worktree, "update-ref", "refs/remotes/origin/main", "HEAD")
    IssueReviewWeb.update_yaml!(two, "worktree", worktree)
    # Cached empty diffs must retain their polling wrapper, and stable polling
    # must return no replacement instead of repeatedly forcing the cache.
    IssueReviewWeb._async_issues.diff(worktree)
    # The detail route intentionally refreshes its diff; the list reuses it.
    page = String(review_request(:GET, "").body)
    @test occursin("diff-poll-wrapper", page)
    @test occursin("worktree — not run", page)
    @test fake_calls[] == 0
    @test !isfile(joinpath(worktree, "mwe", "trap.worktree.out"))
    review_request(:GET, "mwe_stream?slug=$key2&script=trap.jl&target=worktree")
    @test fake_calls[] == 0
    p = IssueReviewWeb.parse_proposal(two)
    @test_throws ArgumentError IssueReviewWeb._proposal_mwe(p, "../trap.jl", "worktree")
    @test_throws ArgumentError IssueReviewWeb._proposal_mwe(p, script, "worktree")
    @test_throws ArgumentError IssueReviewWeb._proposal_mwe(p, "trap.jl", worktree)
    outside = tempname() * ".jl"
    write(outside, "error(\"outside\")")
    symlink(outside, joinpath(worktree, "mwe", "outside.jl"))
    @test_throws ArgumentError IssueReviewWeb._proposal_mwe(p, "outside.jl", "worktree")
    rm(joinpath(worktree, "mwe", "outside.jl"))
    rm(outside)

    body = "slug=$key2&script=trap.jl&target=worktree"
    try
        review_request(:POST, "run_mwe"; body)
        @test timedwait(() -> isready(fake_started), 15) == :ok
        take!(fake_started)
        @test fake_calls[] == 1
        review_request(:POST, "run_mwe"; body)
        review_request(:GET, "proposal/$key2")
        @test fake_calls[] == 1
    finally
        put!(fake_release, nothing)
    end
    @test timedwait(() -> !IssueReviewWeb._mwe_running(realpath(script), realpath(worktree), "worktree"), 15) == :ok
    @test occursin("synthetic worktree result", String(review_request(:GET, "proposal/$key2").body))
    try
        review_request(:POST, "run_mwe"; body)
        @test timedwait(() -> isready(fake_started), 15) == :ok
        take!(fake_started)
        @test fake_calls[] == 2
    finally
        put!(fake_release, nothing)
    end
    @test timedwait(() -> !IssueReviewWeb._mwe_running(realpath(script), realpath(worktree), "worktree"), 15) == :ok

    diff = IssueReviewWeb._fetch_worktree_diff(worktree)
    response = review_request(:GET, "worktree_diff?path=" * IssueReviewWeb.escapeuri(worktree) * "&current_hash=" * string(hash(diff)))
    @test response.status == 204
    banner = String(review_request(:GET, "proposals_hash?current_hash=old").body)
    @test occursin("Proposals updated", banner)
    current = match(r"data-hash=\"([^\"]+)\"", banner).captures[1]
    @test review_request(:GET, "proposals_hash?current_hash=$current").status == 204

    # These hand-shaped polls retain their current content even when ordinary
    # HTMX routes are forced through the asynchronous operation transport.
    for path in ("worktree_diff?path=" * IssueReviewWeb.escapeuri(worktree) * "&current_hash=" * string(hash(diff)),
                 "proposals_hash?current_hash=$current")
        @test dispatch(:GET, "/review/" * path;
            headers=["HX-Request" => "true", "HTMXO-Swap" => "outerHTML"],
            operation_policy=:polling).status == 204
    end

    # Publishing must leave committed MWE files and unrelated staged edits intact.
    remote = mktempdir()
    run(`git init --bare $remote`)
    git_at(worktree, "remote", "add", "origin", remote)
    write(joinpath(worktree, "unrelated.txt"), "staged only\n")
    git_at(worktree, "add", "unrelated.txt")
    head = git_at(worktree, "rev-parse", "HEAD")
    index = git_at(worktree, "diff", "--cached", "--binary")
    review_request(:POST, "push_branch/$key2")
    @test git_at(remote, "rev-parse", "refs/heads/review-fixture") == head
    @test git_at(worktree, "rev-parse", "HEAD") == head
    @test git_at(worktree, "diff", "--cached", "--binary") == index
    @test isfile(script)
    @test git_at(remote, "show", "refs/heads/review-fixture:mwe/trap.jl") == strip(read(script, String))
    @test fake_calls[] == 2
end
