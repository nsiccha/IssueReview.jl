# --- Async GitHub issue fetching ---

function _fetch_issue_discussion(url)
    issue_m = match(r"github\.com/([^/]+/[^/]+)/issues/(\d+)", url)
    pr_m = match(r"github\.com/([^/]+/[^/]+)/pull/(\d+)", url)
    m = !isnothing(issue_m) ? issue_m : pr_m
    isnothing(m) && return Dict("error" => "could not parse URL: $url")
    repo_slug, num = m.captures
    is_pr = !isnothing(pr_m) && isnothing(issue_m)
    cmd = is_pr ?
        `gh pr view $num --repo $repo_slug --json title,body,comments,author,createdAt,labels,reviews --comments` :
        `gh issue view $num --repo $repo_slug --json title,body,comments,author,createdAt,labels --comments`
    raw = strip(read(cmd, String))
    data = JSON.parse(raw)
    is_pr && (data["_is_pr"] = true)
    data
end

function _run_mwe_safe(script_path, run_dir, label)
    isfile(script_path) || return (; exit_code=-1, output="(script not found: $script_path)")
    isdir(run_dir) || return (; exit_code=-1, output="(directory not found: $run_dir)")

    mwe_dir = dirname(script_path)
    setup_sh = joinpath(mwe_dir, "setup.sh")
    project_toml = joinpath(mwe_dir, "Project.toml")
    for input in (setup_sh, project_toml)
        ispath(input) && !_mwe_inside(mwe_dir, input) && throw(ArgumentError("MWE setup input is outside its directory"))
    end
    # Use proposal's Project.toml if it exists, with a separate env per label
    # to avoid main/worktree sharing a Manifest.toml
    if isfile(project_toml)
        project_dir = joinpath(mwe_dir, ".env-$label")
        mkpath(project_dir)
        _mwe_inside(mwe_dir, project_dir) || throw(ArgumentError("MWE environment is outside its directory"))
        islink(joinpath(project_dir, "Project.toml")) && throw(ArgumentError("MWE environment Project is a symlink"))
        cp(project_toml, joinpath(project_dir, "Project.toml"); force=true)
    else
        project_dir = run_dir
    end

    # Stream output directly to the stable .out file so the UI can poll it live
    out_path = _mwe_output_path(script_path, run_dir, label)
    mkpath(dirname(out_path))
    islink(out_path) && throw(ArgumentError("MWE output is a symlink"))
    open(out_path, "w") do f
        println(f, "# MWE: $(basename(script_path)) on $label")
        println(f, "# started: $(Dates.format(now(), "yyyy-mm-dd HH:MM:SS"))")
        println(f, "# dir: $run_dir")
        println(f, "# project: $project_dir")
        println(f, "---")
        flush(f)
        # Run setup.sh if present
        if isfile(setup_sh)
            println(f, "==> Running setup.sh")
            flush(f)
            setup_cmd = setenv(`bash $setup_sh $run_dir $label`; dir=run_dir)
            setup_proc = run(pipeline(setup_cmd; stdout=f, stderr=f); wait=false)
            wait(setup_proc)
            flush(f)
            if setup_proc.exitcode != 0
                println(f, "\n# exit_code: $(setup_proc.exitcode)")
                println(f, "# status: FAIL (setup.sh)")
                return (; exit_code=setup_proc.exitcode, output=read(out_path, String))
            end
        end
        # Dev the worktree package into the proposal environment if using proposal's Project.toml
        # Only if the worktree is a Julia package (has Project.toml with a name field)
        run_dir_project = joinpath(run_dir, "Project.toml")
        if project_dir != run_dir && isfile(run_dir_project) && contains(read(run_dir_project, String), r"^name\s*="m)
            println(f, "==> Pkg.develop(path=\"$run_dir\")")
            flush(f)
            dev_program = "using Pkg; Pkg.develop(path=" * repr(run_dir) * ")"
            dev_cmd = setenv(`julia --project=$project_dir -e $dev_program`; dir=run_dir)
            dev_proc = run(pipeline(dev_cmd; stdout=f, stderr=f); wait=false)
            wait(dev_proc)
            flush(f)
            if dev_proc.exitcode != 0
                println(f, "\n# exit_code: $(dev_proc.exitcode)")
                println(f, "# status: FAIL (Pkg.develop)")
                return (; exit_code=dev_proc.exitcode, output=read(out_path, String))
            end
        end
        # Instantiate
        println(f, "==> Pkg.instantiate()")
        flush(f)
        inst = setenv(`julia --project=$project_dir -e "using Pkg; Pkg.instantiate()"`; dir=run_dir)
        inst_proc = run(pipeline(inst; stdout=f, stderr=f); wait=false)
        wait(inst_proc)
        flush(f)
        if inst_proc.exitcode != 0
            println(f, "\n# exit_code: $(inst_proc.exitcode)")
            println(f, "# status: FAIL (instantiate)")
            return (; exit_code=inst_proc.exitcode, output=read(out_path, String))
        end
        # Run script
        println(f, "==> Running $(basename(script_path))")
        flush(f)
        mwe_env = Dict("MWE_LABEL" => label, "MWE_RUN_DIR" => run_dir)
        cmd = setenv(addenv(`julia -tauto --project=$project_dir $script_path`, mwe_env); dir=run_dir)
        proc = run(pipeline(cmd; stdout=f, stderr=f); wait=false)
        wait(proc)
        flush(f)
        println(f, "\n# exit_code: $(proc.exitcode)")
        println(f, "# status: $(proc.exitcode == 0 ? "PASS" : "FAIL")")
        println(f, "# finished: $(Dates.format(now(), "yyyy-mm-dd HH:MM:SS"))")
        (; exit_code=proc.exitcode, output=read(out_path, String))
    end
end

# Execution serializes shared setup/env/output resources across scripts. The
# submission lock only guards cache observation/invalidation and never waits on work.
const _mwe_execution_lock = ReentrantLock()
const _mwe_submission_lock = ReentrantLock()

# A missing checkout baseline must not prevent reviewing other proposals.
# Keep the low-level Git helper strict; only presentation turns an expected
# Git failure into a visible, periodically retried status.
function _fetch_diff_for_display(worktree_path)
    try
        _fetch_worktree_diff(worktree_path)
    catch err
        err isa ProcessFailedException || rethrow()
        @debug "Proposal Git comparison unavailable" worktree_path exception=(err, catch_backtrace())
        "(diff unavailable: no usable Git comparison for this checkout)"
    end
end

@dynamicstruct struct AsyncIssueData
    discussion(issue_url) = _fetch_issue_discussion(issue_url)
    diff(worktree_path) = _fetch_diff_for_display(worktree_path)
    mwe(script_path, run_dir, label) = lock(_mwe_execution_lock) do
        _run_mwe_safe(script_path, run_dir, label)
    end
end
_async_issues = AsyncIssueData()

# Only materialized results belong in the renderers, not pending computations.
_skip_pending(::Pending, _) = nothing
_skip_pending(rv, _) = rv

# Read a field from a quick-comment entry (Dict) or fall back for non-Dict entries
_qc_msg(qc::AbstractDict) = get(qc, "msg", "")
_qc_msg(qc) = string(qc)
_qc_status(qc::AbstractDict) = get(qc, "status", "")
_qc_status(_) = ""

_issue_discussion(issue_url) = fetchindex(_skip_pending, _async_issues.discussion, issue_url)
_worktree_diff(worktree_path) = fetchindex(_skip_pending, _async_issues.diff, worktree_path)
include("mwe_helpers.jl")

# Tiny 404 widget used by every route that takes a `slug`.
not_found_node(slug) = h.p("Not found: $slug")

# Status buckets used to decide whether MWE/diff `<details>` panels default to open.
const _CLOSED_STATUSES = ("rejected", "skipped", "pr-merged")
should_auto_open(status) = status ∉ _CLOSED_STATUSES

# Standard "loading + poll-this-URL every 2s" placeholder span used by every
# async cache route (issue discussion, worktree diff, MWE stream...).
loading_span(label, poll_url; cls="issue-loading", interval="every 2s") = h.span(;
    class=cls, hx_get=poll_url, hx_trigger=interval, hx_swap="outerHTML",
)(label)

# --- MWE panel helpers ---

# Scan a `.out` file for the `# finished: ...` marker that `_run_mwe_safe` writes
# at the bottom. Returns "" when not present (still running or no file yet).
function _mwe_finished_ts(out_path)
    isfile(out_path) || return ""
    for line in eachline(out_path)
        m = match(r"^# finished: (.+)", line)
        isnothing(m) || return m.captures[1]
    end
    ""
end

# Header label for a completed MWE run, e.g. "main — PASS (2026-05-11 22:14:01)".
function _mwe_done_label(label, result, out_path)
    pass = result.exit_code == 0
    verdict = pass ? "PASS" : "FAIL (exit $(result.exit_code))"
    ts = _mwe_finished_ts(out_path)
    ts_label = isempty(ts) ? "" : " ($ts)"
    (; pass, text="$label — $verdict$ts_label")
end
