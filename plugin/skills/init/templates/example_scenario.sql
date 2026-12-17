-- Example scenario: extra state on top of the seed for one PR's test.
-- A PR names it in its setup block (`scenarios: [example_scenario]`), and
-- test_env runs it after the database reset. Keep it small, idempotent where
-- you can, and refer to seeded rows by fixed ids or unique columns.
--
-- Rewrite against your own schema. This one assumes a `posts` table and the
-- seeded account alice.

insert into posts (author_id, title, status, created_at)
select id, 'Post waiting in review', 'in_review', now() - interval '2 days'
from auth.users
where email = 'alice@example.test';
