---
description: |-
    Keep Markdown files consistently formatted and lint-free. Run the formatter and markdown lint after creating or editing Markdown files.
    Use when creating a new Markdown file, editing an existing Markdown file, or checking Markdown quality.
metadata:
    github-path: skills/markdown-quality
    github-ref: refs/heads/main
    github-repo: https://github.com/suzu-devworks/examples-github-copilot
    github-repo-id: "1246389641"
    github-tree-sha: 960033d89d18a27c76b0da84c0365bbed102ff3a
name: markdown-quality
---
# Markdown Quality

Apply this workflow whenever you create or modify Markdown files.

## Workflow

If the repository provides a separate Markdown formatter, run it before linting. Do not run it twice if the lint task
already includes formatting.

1. Run the repository's Markdown lint task if one is available, using automatic fixes if supported.
2. If no lint task is available, run the bundled script from the repository root, passing the Markdown files or
   quoted globs to check:

   ```bash
   sh /path/to/markdown-quality/scripts/format-md.sh --fix "path/to/file.md"
   ```

   Replace `/path/to/markdown-quality` with the skill's actual directory. Invoke the script with `sh` because
   installation may remove its executable permission. The script runs `markdownlint-cli2` and may download it
   if necessary.
3. Fix remaining issues when possible and rerun the relevant formatter or linter to verify the changes.
   Report any issues that cannot be fixed and any command failures.

For MD013 line-length warnings, prefer breaking lines at punctuation or between words while preserving the rendered
meaning. Do not break Markdown syntax, links, or other content where a line break would change the result.

Limit formatting and linting to the relevant files when supported, and review automatic changes to ensure consistent
formatting and avoid unrelated modifications. Do not use `markdownlint-cli`.

## Preserve Meaning

Formatting and linting must not change the meaning of the document.

Avoid unnecessary modifications to:

- front matter
- headings
- tables
- links
- code blocks
- reference definitions
