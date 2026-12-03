# Serialize this app's read/modify/write operations, including config creation.
# This lock does not coordinate with external editors or other app processes.
const _proposal_write_lock = ReentrantLock()

# Readers see the previous file or the complete replacement. Keep symlinks and
# existing permissions; do not use mv(force=true), which removes the destination
# first. This provides atomic visibility, not crash durability (no fsync).
function _atomic_write(f, path)
    lock(_proposal_write_lock) do
        target = ispath(path) || islink(path) ? realpath(path) : abspath(path)
        mode = isfile(target) ? filemode(target) & 0o7777 : nothing
        mktemp(dirname(target)) do tmp, io
            f(io)
            flush(io)
            isnothing(mode) || chmod(tmp, mode)
            close(io)
            # Use Julia's rename primitive directly: Filesystem.rename falls
            # back to a non-atomic copy on errors, which must instead propagate.
            err = ccall(:jl_fs_rename, Int32, (Cstring, Cstring), tmp, target)
            Base.uv_error("rename $tmp to $target", err)
        end
    end
end

# --- Responses config (editable via web UI) ---

_default_responses() = [
    Dict("label"=>"Open PR", "status"=>"", "comment"=>"", "style"=>"approve", "confirm"=>false, "prompt"=>false, "action"=>"pr_preview"),
    Dict("label"=>"Revise", "status"=>"changes-requested", "comment"=>"", "style"=>"changes", "confirm"=>false, "prompt"=>true),
    Dict("label"=>"Reject", "status"=>"rejected", "comment"=>"REJECTED. Do not pursue this issue. Do not open a PR.", "style"=>"reject", "confirm"=>true, "prompt"=>false),
    Dict("label"=>"Skip", "status"=>"skipped", "comment"=>"SKIPPED. Move on to the next issue. Do not spend more time on this.", "style"=>"skip", "confirm"=>false, "prompt"=>false),
    Dict("label"=>"Reset", "status"=>"review", "comment"=>"", "style"=>"", "confirm"=>true, "prompt"=>false),
]

_default_quick_comments() = [
    Dict("msg"=>"Looks good but needs tests.", "status"=>"changes-requested"),
    Dict("msg"=>"Simplify — this can be a one-liner.", "status"=>"changes-requested"),
    Dict("msg"=>"Check PR comments and address feedback.", "status"=>"changes-requested"),
    Dict("msg"=>"Check if there's an existing PR for this.", "status"=>""),
    Dict("msg"=>"Not urgent, deprioritize.", "status"=>"skipped"),
    Dict("msg"=>"Add a docstring for the new export.", "status"=>"changes-requested"),
    Dict("msg"=>"Missing MWE. Add a minimal example that fails on main but passes with your changes.", "status"=>"changes-requested"),
]

function _config_path()
    joinpath(config_dir(), "review-config.json")
end

function _load_config()
    lock(_proposal_write_lock) do
        path = _config_path()
        isfile(path) && return JSON.parsefile(path)
        cfg = Dict("responses" => _default_responses(), "quick_comments" => _default_quick_comments())
        _save_config(cfg)
        cfg
    end
end

function _save_config(cfg)
    path = _config_path()
    mkpath(dirname(path))
    _atomic_write(path) do io
        JSON.print(io, cfg, 2)
    end
end

function _responses()
    get(_load_config(), "responses", _default_responses())
end

function _quick_comments()
    get(_load_config(), "quick_comments", _default_quick_comments())
end

# --- Proposal parsing ---

function _split_frontmatter(content)
    m = match(r"\A---\r?\n(.*?)^---(?:\r?\n|\z)(.*)\z"ms, content)
    isnothing(m) && return (nothing, content)
    m.captures
end

function _proposal_yaml(yaml_str, path)
    isempty(strip(yaml_str)) && return OrderedDict{String,Any}()
    yaml = YAML.load(yaml_str; dicttype=OrderedDict{String,Any})
    yaml isa AbstractDict || throw(ArgumentError("proposal frontmatter must be a YAML mapping: $path"))
    yaml
end

function parse_proposal(path)
    content = read(path, String)
    yaml_str, body = _split_frontmatter(content)
    if isnothing(yaml_str)
        return (; yaml=OrderedDict{String,Any}(), body=content, raw=content, path)
    end
    yaml = _proposal_yaml(yaml_str, path)
    # Normalize scalar nothings (YAML null) to "" for compatibility
    for (k, v) in yaml
        isnothing(v) && (yaml[k] = "")
    end
    (; yaml, body, raw=content, path)
end

# Walk all proposal.md files across all repo dirs. When `include_meta` is true,
# directories whose names start with `_` (triage dirs etc.) are included; the
# list-page renderer filters them out, the hash sentinel does not.
function _proposal_paths(; include_meta=false)
    files = String[]
    for rd in repo_dirs()
        pdir = joinpath(rd, "proposals")
        isdir(pdir) || continue
        for d in readdir(pdir; join=true)
            isdir(d) || continue
            (!include_meta && startswith(basename(d), "_")) && continue
            pf = joinpath(d, "proposal.md")
            isfile(pf) && push!(files, pf)
        end
    end
    files
end

function list_proposals()
    files = _proposal_paths()
    sort!(files; by=mtime, rev=true)
    [parse_proposal(f) for f in files]
end

function _write_frontmatter!(path, yaml, body)
    _atomic_write(path) do io
        write(io, "---\n")
        YAML.write(io, yaml)
        write(io, "---\n", body)
    end
end

# Load frontmatter+body from a proposal path, apply `f(yaml)` in place, then
# write back. `caller` is used in the error message when the file has no
# frontmatter to mutate.
function _mutate_frontmatter!(f, path, caller)
    lock(_proposal_write_lock) do
        content = read(path, String)
        yaml_str, body = _split_frontmatter(content)
        isnothing(yaml_str) && throw(ArgumentError("$caller: no YAML frontmatter in $path"))
        yaml = _proposal_yaml(yaml_str, path)
        f(yaml)
        _write_frontmatter!(path, yaml, body)
    end
end

update_yaml!(path, key, value) = _mutate_frontmatter!(path, "update_yaml!") do yaml
    yaml[key] = value
end

add_comment!(path, comment) = _mutate_frontmatter!(path, "add_comment!") do yaml
    _append_comment!(yaml, comment)
end

function _append_comment!(yaml, comment)
    comments = parse_comments(yaml)
    timestamp = Dates.format(now(), "yyyy-mm-dd HH:MM")
    push!(comments, "[$timestamp] $comment")
    yaml["comments"] = comments
end

respond_proposal!(path, status, comment) = _mutate_frontmatter!(path, "respond_proposal!") do yaml
    # Validate before saving either part, even for a status-only response.
    parse_comments(yaml)
    yaml["status"] = status
    isempty(comment) || _append_comment!(yaml, comment)
end

_comment_text(value) = string(value)
_comment_text(::Union{AbstractDict,AbstractArray}) = throw(ArgumentError("comments must contain scalar values"))
_comment_entries(::Nothing) = String[]
_comment_entries(value::AbstractString) = isempty(value) ? String[] : [String(value)]
_comment_entries(value::AbstractVector) = [_comment_text(c) for c in value]
_comment_entries(value) = [_comment_text(value)]
parse_comments(yaml) = _comment_entries(get(yaml, "comments", nothing))

# YAML null / empty-string scalars come back from YAML.jl in a few shapes
# (`nothing`, the literal string `"null"`, or `""`). Normalize to either the
# stripped string or `nothing`.
function _parse_pr_val(v)
    isnothing(v) && return nothing
    v in ("null", "") ? nothing : v
end
_yaml_pr(yaml) = _parse_pr_val(get(yaml, "pr", ""))

# Encode both repository location and slug as a CSS/URL-safe identity. The
# repository is relative to the configured issues root, so moving that root
# does not break links, including the legacy flat layout.
function proposal_key(path)
    repo = relpath(dirname(dirname(dirname(path))), config_dir())
    "p-" * bytes2hex(codeunits(repo)) * "-" * bytes2hex(codeunits(basename(dirname(path))))
end

function find_proposal(key)
    # Explicit links also reach triage proposals hidden from the list page.
    files = _proposal_paths(; include_meta=true)
    exact = filter(path -> proposal_key(path) == key, files)
    length(exact) == 1 && return only(exact)
    # Old bookmarks still work when their slug is unambiguous. Never choose
    # the first repository for an ambiguous legacy link or mutation.
    legacy = filter(path -> basename(dirname(path)) == key, files)
    length(legacy) == 1 ? only(legacy) : nothing
end

function load_proposal(key)
    path = find_proposal(key)
    isnothing(path) ? nothing : parse_proposal(path)
end

# Construct an editable PR title from proposal metadata or its directory name.
_generate_pr_title(p) = begin
    slug = basename(dirname(p.path))
    issue_num = match(r"^(\d+)", slug)
    # Prefer title from YAML front matter
    title = _parse_pr_val(get(p.yaml, "title", nothing))
    if isnothing(title)
        # Fallback: humanize slug
        name_part = isnothing(issue_num) ? slug : replace(slug, r"^\d+-?" => "")
        title = uppercasefirst(strip(replace(name_part, "-" => " ", "_" => " ")))
    end
    isnothing(issue_num) && return title
    prefix = "Fix #$(issue_num.captures[1])"
    isempty(title) ? prefix : "$prefix: $title"
end
