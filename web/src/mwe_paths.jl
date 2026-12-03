# Labels are explicit roles from a proposal, never inferred from directory names.
_mwe_output_path(script_path, ::Nothing, label) = nothing
function _mwe_output_path(script_path, run_dir, label)
    label in ("main", "worktree") || throw(ArgumentError("unknown MWE target: $label"))
    stem = splitext(basename(script_path))[1]
    joinpath(dirname(script_path), "$stem.$label.out")
end
