-- Schema
CREATE TABLE users (
    id VARCHAR(36) PRIMARY KEY,
    email VARCHAR(255) UNIQUE NOT NULL
);

CREATE TABLE groups (
    id VARCHAR(36) PRIMARY KEY,
    name VARCHAR(100) NOT NULL
);

CREATE TABLE memberships (
    user_id VARCHAR(36) REFERENCES users(id),
    group_id VARCHAR(36) REFERENCES groups(id),
    PRIMARY KEY (user_id, group_id)
);

CREATE TABLE group_permissions (
    group_id VARCHAR(36) REFERENCES groups(id),
    permission VARCHAR(100) NOT NULL
);

-- Which users each calling service may request tokens for: the members of the
-- groups it is granted. client_id is the JWT's client id (azp). No row, no
-- access; delete the row to revoke. Tokens carry only the granted groups' permissions.
CREATE TABLE client_grants (
    client_id VARCHAR(63) NOT NULL,
    group_id VARCHAR(36) NOT NULL REFERENCES groups(id),
    PRIMARY KEY (client_id, group_id)
);

-- Seed data
INSERT INTO groups VALUES ('grp-1', 'researchers'), ('grp-2', 'admins');

INSERT INTO group_permissions VALUES
    ('grp-1', 'read:data'), ('grp-1', 'write:data'),
    ('grp-2', 'read:data'), ('grp-2', 'admin:users');

INSERT INTO users VALUES
    ('user-1', 'alice@example.com'),
    ('user-2', 'bob@example.com');

INSERT INTO memberships VALUES
    ('user-1', 'grp-1'),  -- alice is a researcher
    ('user-2', 'grp-2');  -- bob is an admin

INSERT INTO client_grants VALUES
    ('login-service',   'grp-1'),  -- the login service signs in everyone
    ('login-service',   'grp-2'),
    ('admin-console',   'grp-2'),  -- admins only
    ('research-portal', 'grp-1');  -- researchers only
