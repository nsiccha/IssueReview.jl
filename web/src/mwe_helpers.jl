function _mwe_inside(root, path)
    relative = relpath(realpath(path), realpath(root))
    relative != ".." && !startswith(relative, "../") && !isabspath(relative)
end

function _mwe_scripts(worktree)
    isempty(worktree) && return String[]
    mwe_dir = joinpath(worktree, "mwe")
    isdir(mwe_dir) || return String[]
    _mwe_inside(worktree, mwe_dir) || throw(ArgumentError("MWE directory is outside the proposal worktree"))
    [realpath(f) for f in readdir(mwe_dir; join=true)
        if endswith(f, ".jl") && isfile(f) && _mwe_inside(mwe_dir, f)]
end

function _mwe_targets(p)
    worktree = get(p.yaml, "worktree", "")
    isdir(worktree) || throw(ArgumentError("proposal worktree is unavailable"))
    dirs = Pair{String,String}[]
    main_dir = _repo_main_dir(worktree)
    isnothing(main_dir) || push!(dirs, "main" => realpath(main_dir))
    push!(dirs, "worktree" => realpath(worktree))
    dirs
end

function _proposal_mwe(p, name, target)
    matches = filter(s -> basename(s) == name, _mwe_scripts(get(p.yaml, "worktree", "")))
    length(matches) == 1 || throw(ArgumentError("MWE script does not belong to this proposal"))
    dirs = _mwe_targets(p)
    selected = findfirst(pair -> first(pair) == target, dirs)
    isnothing(selected) && throw(ArgumentError("MWE target is unavailable"))
    (; script=only(matches), dir=last(dirs[selected]))
end

_mwe_running(script, dir, label) = materialization_state(_async_issues, :mwe, script, dir, label) == :pending

function _start_mwe(script, dir, label; force=false)
    lock(_mwe_submission_lock) do
        # A second click observes the current run. Invalidation does not cancel
        # an old process, so never force an entry while it is still pending.
        _mwe_running(script, dir, label) && return nothing
        fetchindex(_skip_pending, _async_issues.mwe, script, dir, label; force)
    end
end

function _mwe_live_output(script, dir, label)
    path = _mwe_output_path(script, dir, label)
    islink(path) && throw(ArgumentError("MWE output is a symlink"))
    isfile(path) ? read(path, String) : ""
end

function _mwe_result(script, dir, label)
    lock(_mwe_submission_lock) do
        state = materialization_state(_async_issues, :mwe, script, dir, label)
        state in (:ready, :stored) && return _async_issues.mwe(script, dir, label)
        state == :pending && return nothing
        output = _mwe_live_output(script, dir, label)
        if state == :failed
            return (; exit_code=-1, output="MWE execution failed. Check the server error log before retrying.\n" * output)
        end
        isempty(output) && return nothing
        codes = collect(eachmatch(r"^# exit_code: (-?\d+)"m, output))
        isempty(codes) ? (; exit_code=-1, output="Previous run did not finish.\n" * output) :
            (; exit_code=parse(Int, last(codes).captures[1]), output)
    end
end
