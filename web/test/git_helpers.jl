using Test
include(joinpath(@__DIR__, "..", "src", "git_helpers.jl"))

@testset "Read-only Git helpers" begin
    mktempdir() do dir
        repo = joinpath(dir, "repo with spaces")
        linked = joinpath(dir, "linked checkout")
        git(args...) = read(`git -C $repo $args`, String)
        run(`git init --quiet --initial-branch=main $repo`)
        write(joinpath(repo, "example.txt"), "original\n")
        git("add", "example.txt")
        git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
            "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "Fixture")
        git("update-ref", "refs/remotes/origin/main", "HEAD")

        # A normal checkout emits a relative common directory. The caller's
        # current directory must not affect its resolution.
        @test _repo_main_dir(repo) == repo
        cd(dir) do
            @test _repo_main_dir(basename(repo)) == repo
        end
        @test _worktree_branch(repo) == "main"
        @test _repo_main_dir(dir) === nothing
        @test _repo_main_dir(joinpath(dir, "missing")) === nothing
        @test _worktree_branch("") == ""
        @test _worktree_branch(dir) == ""

        # No origin/HEAD: still compare against origin/main, including staged
        # and unstaged tracked changes, without contacting any remote.
        @test _fetch_worktree_diff(repo) == "(no changes vs main)"
        write(joinpath(repo, "example.txt"), "changed\n")
        expected = git("diff", "origin/main")
        @test _fetch_worktree_diff(repo) == expected
        git("add", "example.txt")
        @test _fetch_worktree_diff(repo) == expected

        # An explicit symbolic remote HEAD must take precedence over main.
        git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
            "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "Change")
        git("update-ref", "refs/remotes/origin/trunk", "HEAD")
        git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
        @test _fetch_worktree_diff(repo) == "(no changes vs main)"

        git("worktree", "add", "--quiet", "-b", "fixture", linked)
        @test _repo_main_dir(linked) == repo
        @test _worktree_branch(linked) == "fixture"
        @test _fetch_worktree_diff(linked) == "(no changes vs main)"
        @test _fetch_worktree_diff(joinpath(dir, "missing")) ==
            "(worktree not found: $(joinpath(dir, "missing")))"

        # Invalid repositories and missing baselines still raise process errors.
        @test_throws ProcessFailedException _fetch_worktree_diff(dir)
        git("symbolic-ref", "--delete", "refs/remotes/origin/HEAD")
        git("update-ref", "-d", "refs/remotes/origin/main")
        @test_throws ProcessFailedException _fetch_worktree_diff(repo)
    end
end
