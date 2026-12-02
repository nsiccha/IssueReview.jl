# Read-only Git queries, kept separate from the asynchronous service layer.

function _fetch_worktree_diff(worktree_path)
    isdir(worktree_path) || return "(worktree not found: $worktree_path)"
    # symbolic-ref emits no ref when origin/HEAD is absent. rev-parse can
    # echo the unresolved argument even when it fails, defeating this fallback.
    head_out = read(pipeline(ignorestatus(setenv(`git symbolic-ref --quiet refs/remotes/origin/HEAD`; dir=worktree_path)); stderr=devnull), String)
    main_branch = strip(head_out)
    isempty(main_branch) && (main_branch = "origin/main")
    base = strip(read(setenv(`git merge-base $main_branch HEAD`; dir=worktree_path), String))
    diff = read(setenv(`git diff $base`; dir=worktree_path), String)
    isempty(diff) && return "(no changes vs main)"
    diff
end

# Find the main checkout from either a normal checkout or a linked worktree.
function _repo_main_dir(worktree_path)
    isdir(worktree_path) || return nothing
    isdir(joinpath(worktree_path, ".git")) || isfile(joinpath(worktree_path, ".git")) || return nothing
    root = strip(read(setenv(`git rev-parse --git-common-dir`; dir=worktree_path), String))
    # Git's relative output is relative to the queried checkout, not this
    # process's working directory (a normal checkout commonly returns .git).
    main = dirname(abspath(worktree_path, root))
    isdir(main) ? main : nothing
end

function _worktree_branch(worktree)
    isempty(worktree) && return ""
    isdir(worktree) || return ""
    ispath(joinpath(worktree, ".git")) || return ""
    strip(read(setenv(`git rev-parse --abbrev-ref HEAD`; dir=worktree), String))
end
