# AGENTS

## Purpose

- Existing implementations are preserved as learning history.
- Improvements may be added when better approaches are discovered.

## Project Structure

- Source code, libraries, and tests are organized under `/examples` by learning category.
- Each example is self-contained and includes its own README, SQL, and test scripts as needed.

## Architecture

- Each example demonstrates one focused PostgreSQL concept without depending on other examples.

## Design Principles

- Use English for all source code, comments, and documentation.
- During design work on `feature/*` branches, newly created documentation files may use Japanese
  for discussion and decision records. This exception does not apply to existing files.
- Japanese-language documentation is not permitted on the `main` or `develop` branches;
  Any newly created content in Japanese must be translated into English before being merged.
- Preserve existing conventions.
- Prefer simple implementations.
- Prefer current language features when they improve readability or maintainability.

## Database Safety

- Keep sample databases and roles separate from production environments.
- Create and delete dedicated databases for tests.
- Do not commit passwords, credentials, or other secrets.

## Workflow

- Keep diffs minimal and reviewable.
- For complex, ambiguous, or high-impact tasks, align on the approach before making substantial changes.
- Do not add or update dependencies without confirmation.
- Ask before breaking changes.
- Validate changes after editing.

## Boundaries

- Do not create pull requests or perform remote repository operations unless instructed.
- Remove temporary files after work is complete.
- Do not leave temporary or generated files in the repository unless they are intended as project artifacts.

## References

Consult the relevant instruction or skill for language-specific rules, documentation, testing, or repository-specific workflows.
