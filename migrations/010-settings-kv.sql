-- Settings as key/value rows (id, key, format, value) instead of one row with a
-- column per setting. The old table is dropped, its values are NOT migrated:
-- realm and lan_contact are taken from the variables, the rest gets the defaults.
-- The TLS certificate (key tls_certificate) is created by admin on its next start.
-- docker compose exec -T postgres psql -U kamailio kamailio -v realm=kamailio -v lan_contact=192.168.21.12:5060 < migrations/010-settings-kv.sql

\if :{?realm}
\else
\set realm kamailio
\endif
\if :{?lan_contact}
\else
\set lan_contact ''
\endif

BEGIN;

-- uacreg reads lan_contact from settings
DROP VIEW uacreg;
DROP TABLE settings;

-- system settings, one row per setting. format describes value:
--   text, number (integer), boolean (true/false), pem (PEM text),
--   base64 (binary data, base64 encoded), pkcs12 (base64 of a DER PKCS#12, empty password)
CREATE TABLE settings (
    id SERIAL PRIMARY KEY NOT NULL,
    key VARCHAR(64) NOT NULL UNIQUE,
    format VARCHAR(16) NOT NULL DEFAULT 'text'
        CHECK (format IN ('text', 'number', 'boolean', 'pem', 'base64', 'pkcs12')),
    value TEXT NOT NULL DEFAULT '',
    CHECK (format <> 'number' OR value ~ '^-?[0-9]+$'),
    CHECK (format <> 'boolean' OR value IN ('true', 'false'))
);

INSERT INTO settings (key, format, value) VALUES
    ('realm', 'text', :'realm'),
    ('lan_contact', 'text', :'lan_contact'),
    ('max_contacts', 'number', '1'),
    ('voicemail_number', 'text', '*86'),
    ('voicemail_timeout', 'number', '20');

CREATE VIEW uacreg AS
SELECT
    id,
    -- l_uuid is the user part of the Contact, providers expect the account number there
    auth_username::VARCHAR(64) AS l_uuid,
    auth_username::VARCHAR(64) AS l_username,
    domain::VARCHAR(64) AS l_domain,
    auth_username::VARCHAR(64) AS r_username,
    domain::VARCHAR(64) AS r_domain,
    coalesce(realm, '')::VARCHAR(64) AS realm,
    auth_username::VARCHAR(64) AS auth_username,
    auth_password::VARCHAR(64) AS auth_password,
    ''::VARCHAR(128) AS auth_ha1,
    coalesce(proxy, 'sip:' || domain)::VARCHAR(255) AS auth_proxy,
    expires,
    0 AS flags,
    0 AS reg_delay,
    -- '' = reg_contact_addr (EXTERNAL_IP), LAN trunks register with the LAN address
    (CASE WHEN lan THEN (SELECT value FROM settings WHERE key = 'lan_contact') ELSE '' END)::VARCHAR(255) AS contact_addr,
    ''::VARCHAR(128) AS socket
FROM trunk
WHERE register AND enabled;

COMMIT;
