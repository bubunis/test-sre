-- For a database created before client grants existed (init.sql only runs
-- when Postgres starts on an empty volume). Safe to run more than once:
--   docker compose exec -T postgres psql -U postgres -d tokendb < database/migrations/001-client-grants.sql
--   kubectl -n token-service exec -i sts/token-service-postgres -- psql -U postgres -d tokendb < database/migrations/001-client-grants.sql
CREATE TABLE IF NOT EXISTS client_grants (
    client_id VARCHAR(63) NOT NULL,
    group_id VARCHAR(36) NOT NULL REFERENCES groups(id),
    PRIMARY KEY (client_id, group_id)
);

INSERT INTO client_grants VALUES
    ('login-service',   'grp-1'),
    ('login-service',   'grp-2'),
    ('admin-console',   'grp-2'),
    ('research-portal', 'grp-1')
ON CONFLICT DO NOTHING;

GRANT SELECT ON client_grants TO token_api;
