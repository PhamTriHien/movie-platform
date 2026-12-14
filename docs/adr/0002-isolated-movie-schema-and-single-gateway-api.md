---
status: accepted
---

# Isolated Movie Schema and Single Gateway API

All Movie Platform tables, search functions, and triggers live inside a dedicated `movie` PostgreSQL schema on Supabase Cloud, with Row Level Security blocking direct `anon` and `authenticated` table access so every business operation flows exclusively through `apps/api`.

## Considered Options

- **Direct client-to-Supabase PostgREST queries**: Faster initial CRUD, but scatters entitlement, concurrency lease, and payment verification rules across Flutter and Next.js clients.
- **Dedicated `movie` schema behind `apps/api` gateway**: Keeps existing `public.*` tables untouched on the shared database while centralizing authorization, Redis/PG leases, and billing idempotency in one server boundary.

## Consequences

- `apps/api` and `workers/media-sync` set `search_path TO movie, extensions, public` on PostgreSQL pool connections and authenticate via `service_role` database credentials.
- Clients authenticate with Supabase Auth JWTs (or HttpOnly BFF cookies on Web) and never query `movie.*` tables directly.
