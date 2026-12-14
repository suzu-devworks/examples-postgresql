# examples-postgresql

[![CI](https://github.com/suzu-devworks/examples-postgresql/actions/workflows/sql-ci.yml/badge.svg)](https://github.com/suzu-devworks/examples-postgresql/actions/workflows/sql-ci.yml)

## What is this repository?

This repository is my personal playground and knowledge base for exploring database design with PostgreSQL. It
collects examples and notes from what I learn that may help others facing similar challenges.

The content reflects my personal perspective and may contain inaccuracies.

## What topics are covered?

- [Authorization patterns with Row-Level Security (RLS)](./examples/authorization/README.md)
- Tenant isolation
- Role-based access control (RBAC)
- Cross-tenant sharing
- Relationship-based access control (ReBAC)
- SQL examples and executable tests

## What should I prepare before development?

This repository provides a development container with PostgreSQL.

Before starting the devcontainer, generate a random database password:

```bash
./.devcontainer/scripts/generate-password.sh
```

To rerun all SQL checks locally:

```bash
./scripts/run-ci-checks.sh
```
