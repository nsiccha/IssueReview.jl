# Changelog

## 0.1.1

- Identify proposals by repository and slug. Legacy slug links resolve when unique.
- Run MWE scripts only through explicit Run actions tied to the selected proposal.
  Repeated clicks share an active run; execution serializes shared MWE resources.
- Publish committed branches without removing MWE files or changing the index.
- Repair atomic proposal/config writes, null values, Unicode titles, structured
  Markdown, mounted URLs, Git filenames, diff polling and update notifications.
  An unavailable Git comparison stays local to its diff panel.
- Refresh application dependencies and remove Revise from the production entrypoint.
