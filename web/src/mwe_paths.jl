# Output locations only; these helpers never execute a proposal script.
_mwe_output_path(script_path, ::Nothing) = nothing

function _mwe_output_path(script_path, run_dir)
    slug = replace(basename(script_path), ".jl" => "")
    label = _is_main_dir(run_dir) ? "main" : "worktree"
    joinpath(dirname(script_path), "$slug.$label.out")
end

function _is_main_dir(run_dir)
    # Existing label convention; execution ownership is a separate contract.
    !contains(run_dir, "worktree")
end
