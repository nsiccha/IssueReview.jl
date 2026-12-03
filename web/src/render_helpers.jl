# Extract `owner/repo` from a github issue/PR URL. Used to look up `gh` args.
function _repo_slug_from_url(url)
    isempty(url) && return ""
    m = match(r"github\.com/([^/]+/[^/]+)", url)
    isnothing(m) ? "" : replace(m.captures[1], r"\.git$" => "")
end

function status_badge(status)
    h.span(; class="u-badge ir-status-$status")(status)
end

function _linkify(s)
    parts = Any[]
    cursor = firstindex(s)
    for m in eachmatch(r"https?://[^\s<>\"')]*[^\s<>\"').,:;!?]", s)
        push!(parts, SubString(s, cursor, prevind(s, m.offset)))
        push!(parts, h.a(; href=m.match, target="_blank", rel="noopener noreferrer")(m.match))
        cursor = nextind(s, m.offset, length(m.match))
    end
    push!(parts, SubString(s, cursor))
    h.span(parts...)
end

function _prism_lang(filename)
    ext = splitext(filename)[2]
    ext == ".jl" ? "julia" :
    ext == ".toml" ? "toml" :
    ext == ".md" ? "markdown" :
    ext == ".yml" || ext == ".yaml" ? "yaml" :
    ext == ".json" ? "json" :
    ext == ".sh" ? "bash" :
    ext == ".py" ? "python" :
    ext == ".js" ? "javascript" :
    ext == ".ts" ? "typescript" :
    ext == ".html" ? "html" :
    ext == ".css" ? "css" :
    "none"
end

# Git quotes unusual paths using C escapes (including UTF-8 bytes in octal).
# Use Julia's decoder; extended rename/copy headers omit the a/ and b/ prefix.
function _git_patch_path(value; prefixed=false)
    value = first(split(value, '\t'; limit=2))
    path = startswith(value, '"') && endswith(value, '"') ?
        unescape_string(chop(value; head=1, tail=1)) : String(value)
    prefixed && (startswith(path, "a/") || startswith(path, "b/")) ?
        chop(path; head=2, tail=0) : path
end

function _diff_header_path(header)
    payload = chopprefix(header, "diff --git ")
    # Unquoted spaces are legal, including " b/" inside a filename. For
    # unchanged names the two path lengths are equal, so no separator guess is
    # needed. Rename/copy targets are taken from extended headers below.
    n = length(payload)
    if isodd(n) && n >= 5
        old, new = first(payload, n ÷ 2), last(payload, n ÷ 2)
        if startswith(old, "a/") && startswith(new, "b/") && old[3:end] == new[3:end]
            return String(new[3:end])
        end
    end
    m = match(r"^diff --git (?:\"(?:\\.|[^\"\\])*\"|a/.*?) (\"(?:\\.|[^\"\\])*\"|b/.*)$", header)
    isnothing(m) ? String(header) : _git_patch_path(m.captures[1]; prefixed=true)
end

function _diff_file_name(lines, first_line)
    source = nothing
    # Only scan this file's metadata, never its source lines. Across the whole
    # patch every metadata line is visited at most twice.
    for i in (first_line + 1):length(lines)
        line = lines[i]
        (startswith(line, "diff --git ") || startswith(line, "@@")) && break
        if startswith(line, "rename to ") || startswith(line, "copy to ")
            prefix = startswith(line, "rename to ") ? "rename to " : "copy to "
            return _git_patch_path(chopprefix(line, prefix))
        elseif startswith(line, "--- ")
            source = _git_patch_path(line[5:end]; prefixed=true)
        elseif startswith(line, "+++ ")
            target = _git_patch_path(line[5:end]; prefixed=true)
            target != "/dev/null" && return target
        end
    end
    isnothing(source) || source == "/dev/null" ? _diff_header_path(lines[first_line]) : source
end

function render_diff_html(diff_text)
    startswith(diff_text, "(") && return h.p(; class="ir-muted-sm")(diff_text)
    lines = split(diff_text, '\n')
    # Each file collects: (filename, lang, rows, code_lines)
    # code_lines: the raw text per code row (parallel to rows), or nothing for hunk rows
    files = []
    current_file = ""
    current_lang = "none"
    current_rows = []
    current_code = String[]  # raw code text per row (for highlighting)
    old_ln = 0
    new_ln = 0
    in_hunk = false

    for (line_index, line) in enumerate(lines)
        if startswith(line, "diff --git")
            if !isempty(current_file)
                push!(files, (current_file, current_lang, copy(current_rows), copy(current_code)))
            end
            current_file = _diff_file_name(lines, line_index)
            current_lang = _prism_lang(current_file)
            current_rows = []
            current_code = String[]
            old_ln = 0; new_ln = 0
            in_hunk = false
        elseif startswith(line, "@@")
            in_hunk = true
            m = match(r"@@ -(\d+)", line)
            if !isnothing(m)
                old_ln = parse(Int, m.captures[1]) - 1
                nm = match(r"\+(\d+)", line)
                new_ln = isnothing(nm) ? old_ln : parse(Int, nm.captures[1]) - 1
            end
            push!(current_rows, h.tr(class="diff-hunk", data_file=current_file)(
                h.td(; class="diff-ln", colspan="2")("..."),
                h.td(; class="diff-sign")(),
                h.td(class="diff-code")(line),
            ))
            push!(current_code, "")
        elseif !in_hunk && (startswith(line, "---") || startswith(line, "+++") ||
               startswith(line, "index ") || startswith(line, "new file") ||
               startswith(line, "old mode") || startswith(line, "new mode") ||
               startswith(line, "deleted file"))
            # File headers are metadata only before a hunk. Inside a hunk,
            # +++ and --- can be the prefix plus real source text.
        elseif in_hunk && startswith(line, "+")
            new_ln += 1
            text = line[2:end]
            push!(current_rows, h.tr(class="diff-add", data_file=current_file, data_line="$new_ln")(
                h.td(class="diff-ln")(""),
                h.td(class="diff-ln")("$new_ln"),
                h.td(class="diff-sign")("+"),
                h.td(class="diff-code")(text),
            ))
            push!(current_code, text)
        elseif in_hunk && startswith(line, "-")
            old_ln += 1
            text = line[2:end]
            push!(current_rows, h.tr(class="diff-del", data_file=current_file, data_line="$old_ln")(
                h.td(class="diff-ln")("$old_ln"),
                h.td(class="diff-ln")(""),
                h.td(class="diff-sign")("-"),
                h.td(class="diff-code")(text),
            ))
            push!(current_code, text)
        elseif in_hunk && startswith(line, " ")
            old_ln += 1; new_ln += 1
            text = line[2:end]
            push!(current_rows, h.tr(class="diff-ctx", data_file=current_file, data_line="$new_ln")(
                h.td(class="diff-ln")("$old_ln"),
                h.td(class="diff-ln")("$new_ln"),
                h.td(class="diff-sign")(),
                h.td(class="diff-code")(text),
            ))
            push!(current_code, text)
        elseif !isempty(current_file) && !isempty(line)
            # Notes (notably "No newline at end of file" and binary/rename
            # metadata) are visible but consume neither old nor new lines.
            push!(current_rows, h.tr(class="diff-hunk", data_file=current_file)(
                h.td(; class="diff-ln", colspan="2")(""),
                h.td(; class="diff-sign")(),
                h.td(class="diff-code")(line),
            ))
            push!(current_code, "")
        end
    end
    !isempty(current_file) && push!(files, (current_file, current_lang, current_rows, current_code))

    isempty(files) && return h.p(; class="ir-muted-sm")("(empty diff)")

    h.div()(
        [begin
            # Hidden source block: Prism highlights the full code, then JS distributes to rows
            source_block = lang == "none" ? "" :
                h.pre(class="diff-hidden-source")(
                    h.code(; class="language-$lang")(
                        join(code_lines, '\n')
                    )
                )
            h.details(; class="diff-file", open="")(
                h.summary(class="diff-file-header")(fname),
                source_block,
                h.table(; class="diff-table")(h.tbody(rows...)),
            )
        end for (fname, lang, rows, code_lines) in files]...
    )
end

_pr_state_cache = Dict{String, Tuple{Float64, String}}()  # url => (timestamp, state)
