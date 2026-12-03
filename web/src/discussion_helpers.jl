# Render cached GitHub discussion data without fetching or executing anything.

function _format_gh_time(s)
    isempty(s) && return ""
    m = match(r"(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2})", s)
    isnothing(m) ? s : "$(m.captures[1]) $(m.captures[2])"
end

# Handle legacy cached string format
_render_issue_data(data::AbstractString) = h.div(class="markdown-body")(Markdown.html(Markdown.parse(data)))
_render_issue_data(data) = h.p(; class="u-text-muted")(string(data))
_gh_login(entry) = _gh_author_login(get(entry, "author", nothing))
_gh_author_login(::Nothing) = "unknown"
function _gh_author_login(author::AbstractDict)
    login = get(author, "login", nothing)
    isnothing(login) || isempty(login) ? "unknown" : login
end

# Render one comment / review entry as a `<div class="disc-comment">` with the
# author + (time or state-badge) header and the markdown-rendered body.
function _disc_comment_node(author, header_extra, body)
    h.div(class="disc-comment")(
        h.div(class="disc-comment-header")(h.strong(author), header_extra),
        isempty(body) ? "" : h.div(class="disc-comment-body markdown-body")(Markdown.html(Markdown.parse(body))),
    )
end

# Map a PR-review `state` string to a small inline badge.
function _review_state_badge(state)
    state == "APPROVED" && return h.span(; class="ir-status-approved")(" ✓ approved")
    state == "CHANGES_REQUESTED" && return h.span(; class="ir-status-changes")(" ✎ changes requested")
    state == "COMMENTED" && return h.span(; class="ir-status-comment")(" commented")
    ""
end

const _LIGHT_LABEL_BGS = ("ffffff","f9d0c4","e4e669","fef2c0","d4c5f9","c5def5","bfd4f2","bfdadc","c2e0c6","fbca04")

function _label_node(l)
    bg = get(l, "color", "ddd")
    fg_cls = bg in _LIGHT_LABEL_BGS ? "ir-label-light" : "ir-label-dark"
    h.span(; class="ir-label $fg_cls", style="--ir-label-bg:#$bg")(get(l, "name", ""))
end

function _render_issue_data(data::AbstractDict)
    haskey(data, "error") && return h.p(; class="ir-error-sm")(data["error"])

    title = get(data, "title", "")
    body = get(data, "body", "")
    author = _gh_login(data)
    created = _format_gh_time(get(data, "createdAt", ""))
    label_nodes = [_label_node(l) for l in get(data, "labels", [])]

    nodes = Any[
        # Issue header
        h.div(class="disc-header")(
            h.div(class="disc-title")(title),
            isempty(label_nodes) ? "" : h.div(; class="ir-label-row")(label_nodes...),
        ),
    ]

    # Issue body (OP)
    isempty(body) || push!(nodes, _disc_comment_node(author, h.span(class="disc-time")(created), body))

    # Comments
    for c in get(data, "comments", [])
        push!(nodes, _disc_comment_node(
            _gh_login(c),
            h.span(class="disc-time")(_format_gh_time(get(c, "createdAt", ""))),
            get(c, "body", ""),
        ))
    end

    # PR reviews (if present)
    for r in get(data, "reviews", [])
        rstate = get(r, "state", "")
        rbody = get(r, "body", "")
        isempty(rbody) && isempty(rstate) && continue
        push!(nodes, _disc_comment_node(_gh_login(r), _review_state_badge(rstate), rbody))
    end

    h.div()(nodes...)
end
