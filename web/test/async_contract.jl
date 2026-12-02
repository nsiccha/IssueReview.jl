# Run in an environment containing this worktree's IssueReviewWeb package.
# No routes or real proposal data are read; the synthetic diff blocks on a
# channel so the pending state is deterministic.
using Test
using IssueReviewWeb

struct BlockedDiff
    release::Channel{Nothing}
end

function IssueReviewWeb._fetch_worktree_diff(key::BlockedDiff)
    take!(key.release)
    "synthetic diff result"
end

@testset "Async renderer pending contract" begin
    key = BlockedDiff(Channel{Nothing}(1))
    pending = nothing
    try
        @test IssueReviewWeb._worktree_diff(key) === nothing
        pending = IssueReviewWeb.fetchindex((value, _) -> value,
            IssueReviewWeb._async_issues.diff, key)
        @test pending isa IssueReviewWeb.Pending
    finally
        put!(key.release, nothing)
    end
    @test fetch(pending) == "synthetic diff result"
    @test IssueReviewWeb._worktree_diff(key) == "synthetic diff result"
end
