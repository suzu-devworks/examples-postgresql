---
description: |-
    Write and review vendor-neutral SQL for consistent formatting, readability, maintainability, and efficient execution.
    Follow project formatter and linter settings before applying common SQL conventions.
    Use when creating, editing, formatting, or reviewing SQL, including joins, type conversions, and set operations.
metadata:
    github-path: skills/sql-coding-rules
    github-ref: refs/heads/main
    github-repo: https://github.com/suzu-devworks/examples-github-copilot
    github-repo-id: "1246389641"
    github-tree-sha: 1fd0c1238c3975d60902033db7e8bafbcf0a93dc
name: sql-coding-rules
---
# SQL Coding Rules

## Precedence

1. Check for project formatter, linter, and database configuration.
2. Follow those settings when they exist, including any established casing, indentation, naming, and dialect rules.
3. When no project rule exists, use common vendor-neutral SQL conventions that prioritize readability, maintainability,
   and efficient execution.
4. Use vendor-specific syntax only when the project or user explicitly identifies that database vendor.

Keep changes focused on the requested SQL. Do not reformat unrelated statements only for stylistic consistency.

## Naming

- Use plural names for tables.
- Name functions and procedures with a verb followed by the object of the action, as in other programming languages.

## Formatting

When the project provides no style rule:

- Use uppercase SQL keywords and place major clauses on separate lines.
- Indent nested clauses and subqueries consistently.
- Keep expressions and predicates easy to scan; do not compress a complex statement into one line.
- Select explicit columns when the result shape is used by application code or another statement.
- Use clear, consistent aliases.
- Preserve established identifier names and casing.

## Joins

- Use `JOIN` syntax instead of comma-separated tables.
- State the join type explicitly: `INNER JOIN`, `LEFT OUTER JOIN`, `RIGHT OUTER JOIN`, `FULL OUTER JOIN`, or
  `CROSS JOIN`.
- Put table relationships in `ON`.
- Put filters in `WHERE` unless an outer-join filter must stay in `ON` to preserve unmatched rows.
- Confirm that the join keys and intended cardinality cannot unintentionally multiply rows.

## Type Conversion

- Do not rely on implicit type conversion.
- Direct comparison is allowed when both operands have compatible types.
- Use an explicit `CAST` or the project's typed parameter mechanism when types differ.

## Performance

- Avoid `UNION` and similarly expensive constructs when they are not required.
- Prefer `UNION ALL` when duplicate elimination is unnecessary; use `UNION` only when it is required.
- For required expensive constructs, consider row volume, indexes, and the execution plan.

## Validation

Run the project's formatter, linter, SQL parser, or focused tests when available. If validation cannot be run, state
that limitation and do not describe the SQL as executed or performance-tested.
