-- Kamailio database schema (PostgreSQL)
-- Executed once by the postgres container on first start (empty data volume).
-- Standard tables are taken from kamailio 6.1.6 utils/kamctl/postgres/*-create.sql

-- realm used for digest authentication, must match SIP_REALM of kamailio
\getenv sip_realm SIP_REALM
-- LAN address of kamailio, used as registration contact for LAN trunks
\getenv public_ip PUBLIC_IP

-- ----- standard kamailio tables -----

CREATE TABLE version (
    id SERIAL PRIMARY KEY NOT NULL,
    table_name VARCHAR(32) NOT NULL,
    table_version INTEGER DEFAULT 0 NOT NULL,
    CONSTRAINT version_table_name_idx UNIQUE (table_name)
);

INSERT INTO version (table_name, table_version) values ('version','1');

CREATE TABLE subscribers (
    id SERIAL PRIMARY KEY NOT NULL,
    -- simplified: no domain (use_domain 0), plain text password (calculate_ha1 1)
    username VARCHAR(64) NOT NULL UNIQUE,
    password VARCHAR(64) DEFAULT '' NOT NULL,
    -- custom: phone number of the user (sent as P-Asserted-Identity on trunks)
    number VARCHAR(64) DEFAULT '' NOT NULL,
    -- custom: max. parallel registrations of the user, NULL = setting max_contacts
    max_contacts INTEGER CHECK (max_contacts >= 1),
    -- custom: device type of the last registration, set by kamailio
    -- ('Unify' when the User-Agent contains Desk_Phone_IP)
    device_type VARCHAR(16) NOT NULL DEFAULT 'Generic' CHECK (device_type IN ('Generic', 'Unify')),
    -- custom: PIN of the voicemail box, asked when dialling setting voicemail_number
    vm_pin VARCHAR(16) NOT NULL DEFAULT '0000' CHECK (vm_pin ~ '^[0-9]+$'),
    -- custom: ids of the groups the user belongs to (groups.id), checked by trigger
    groups INTEGER[] NOT NULL DEFAULT '{}',
    -- custom, set by kamailio (unix time, NULL = never): last successful REGISTER
    -- of any device, and when the last of its registrations expires
    -- (updated on unregistration, NULL when no registration is left)
    reg_last BIGINT,
    reg_expires BIGINT,
    -- custom: keepalive towards every registered device of the user, sent by
    -- kamailio every keepalive_interval seconds (applied at the next REGISTER):
    --   auto     SIP OPTIONS on UDP, TCP keepalive (SO_KEEPALIVE) on TCP/TLS
    --   options  SIP OPTIONS on every transport
    --   crlf     double-CRLF ping (RFC 5626) on TCP/TLS, SIP OPTIONS on UDP
    --   off      none (TCP keepalive switched off on the connection)
    -- 3 unanswered OPTIONS or a lost TCP/TLS connection unregister the device
    keepalive_mode VARCHAR(8) NOT NULL DEFAULT 'auto'
        CHECK (keepalive_mode IN ('auto', 'options', 'crlf', 'off')),
    keepalive_interval INTEGER NOT NULL DEFAULT 60
        CHECK (keepalive_interval BETWEEN 10 AND 3600)
);

INSERT INTO version (table_name, table_version) values ('subscribers','7');

-- ----- custom tables: groups and trunks -----

-- system settings, one row per setting. format describes value:
--   text, number (integer), boolean (true/false), pem (PEM text),
--   base64 (binary data, base64 encoded), pkcs12 (base64 of a DER PKCS#12, empty password)
-- keys:
--   realm              digest realm (copied from SIP_REALM), CN of the generated TLS certificate
--   lan_contact        contact address (host:port) for registrations at LAN trunks
--   max_contacts       max. parallel registrations per user (1 = last registration wins),
--                      overridden by subscribers.max_contacts
--   voicemail_number   number every user dials to reach the own voicemail box (service media)
--   voicemail_timeout  ring time in seconds of internal calls before they go to voicemail
--   tls_certificate    TLS certificate and private key of kamailio, created by admin
--                      (self-signed) when missing, a change needs a kamailio restart
--   tls_pqc            post-quantum (hybrid ML-KEM) key exchange of SIP over TLS: off, prefer
--                      or require, a change needs a kamailio restart
--   dtls_pqc           the same for DTLS-SRTP of rtpengine and media, used by the next call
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
    ('realm', 'text', coalesce(nullif(:'sip_realm', ''), 'kamailio')),
    ('lan_contact', 'text', CASE WHEN :'public_ip' = '' THEN '' ELSE :'public_ip' || ':5060' END),
    ('max_contacts', 'number', '1'),
    ('voicemail_number', 'text', '*86'),
    ('voicemail_timeout', 'number', '20'),
    ('tls_pqc', 'text', 'prefer'),
    ('dtls_pqc', 'text', 'prefer');

-- user groups: members are listed in subscribers.groups, incoming calls of
-- groups.trunk_id (added after table trunks) ring all members of the group
CREATE TABLE groups (
    id SERIAL PRIMARY KEY NOT NULL,
    name VARCHAR(64) NOT NULL UNIQUE
);

-- subscribers.groups has no foreign key (not possible on array elements):
-- the trigger drops NULLs and duplicates, sorts the ids and rejects unknown ones.
-- The trigger functions pin search_path: pg_dump output runs with an empty
-- search_path, a restore of subscribers would not find table groups otherwise.
CREATE FUNCTION subscribers_groups_check() RETURNS trigger LANGUAGE plpgsql
SET search_path = public AS $$
DECLARE
    v_unknown INTEGER;
BEGIN
    NEW.groups := coalesce((SELECT array_agg(DISTINCT g ORDER BY g)
                            FROM unnest(NEW.groups) g WHERE g IS NOT NULL), '{}');
    SELECT g INTO v_unknown FROM unnest(NEW.groups) g
    WHERE NOT EXISTS (SELECT 1 FROM groups WHERE id = g) LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'unknown group id %', v_unknown;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER subscribers_groups_check BEFORE INSERT OR UPDATE OF groups ON subscribers
FOR EACH ROW EXECUTE FUNCTION subscribers_groups_check();

-- a deleted group is removed from all subscribers
CREATE FUNCTION groups_delete() RETURNS trigger LANGUAGE plpgsql
SET search_path = public AS $$
BEGIN
    UPDATE subscribers SET groups = array_remove(groups, OLD.id) WHERE groups @> ARRAY[OLD.id];
    RETURN OLD;
END;
$$;

CREATE TRIGGER groups_delete AFTER DELETE ON groups
FOR EACH ROW EXECUTE FUNCTION groups_delete();

-- members of a group: WHERE groups @> ARRAY[<group id>]
CREATE INDEX subscribers_groups_idx ON subscribers USING gin (groups);

CREATE TABLE trunks (
    id SERIAL PRIMARY KEY NOT NULL,
    name VARCHAR(64) NOT NULL UNIQUE,
    -- SIP domain of the provider, used in Request-URI, From and PAI
    domain VARCHAR(64) NOT NULL,
    -- optional outbound proxy as SIP URI, e.g. 'sip:sip.provider.net:5060;transport=udp'
    proxy VARCHAR(255),
    -- digest credentials, NULL for IP based trunks
    auth_username VARCHAR(64),
    auth_password VARCHAR(64),
    -- NULL = answer challenges for any realm
    realm VARCHAR(64),
    -- user part of From, defaults to auth_username
    from_user VARCHAR(64),
    -- true = kamailio registers at the provider (via uac module)
    register BOOLEAN NOT NULL DEFAULT false,
    expires INTEGER NOT NULL DEFAULT 300,
    -- number normalization: strip N leading digits, then prepend prefix
    strip INTEGER NOT NULL DEFAULT 0,
    prefix VARCHAR(16) NOT NULL DEFAULT '',
    -- send P-Asserted-Identity with the number of the user
    send_pai BOOLEAN NOT NULL DEFAULT true,
    -- trunk is on the LAN: use the LAN address of kamailio instead of EXTERNAL_IP
    lan BOOLEAN NOT NULL DEFAULT false,
    -- false: the trunk always gets plain RTP/AVP, rtpengine does SRTP towards
    -- the phone; true: the SRTP offer of the phone is passed on to the trunk
    srtp BOOLEAN NOT NULL DEFAULT false,
    -- incoming calls: accepted from these source networks, ring all members of
    -- the groups with groups.trunk_id = id in parallel for ring_timeout seconds
    inbound_src CIDR[] NOT NULL DEFAULT '{}',
    ring_timeout INTEGER NOT NULL DEFAULT 60,
    enabled BOOLEAN NOT NULL DEFAULT true,
    -- set by admin from kamailio's uac.reg_dump (unix time, NULL = never):
    -- last successful registration at the provider and when it expires
    reg_last BIGINT,
    reg_expires BIGINT,
    -- keepalive towards the provider (outbound proxy, else domain), modes as
    -- subscribers.keepalive_mode; read by kamailio from view keepalive_trunks
    -- (reload: kamcmd htable.reload katrunk, admin does it after a save)
    keepalive_mode VARCHAR(8) NOT NULL DEFAULT 'auto'
        CHECK (keepalive_mode IN ('auto', 'options', 'crlf', 'off')),
    keepalive_interval INTEGER NOT NULL DEFAULT 60
        CHECK (keepalive_interval BETWEEN 10 AND 3600),
    -- set by kamailio when the state changes: false after 3 unanswered
    -- keepalives (outgoing calls get the announcement "unreachable" at once),
    -- true after the next reply, NULL = unknown (kamailio started) or off.
    -- keepalive_changed: unix time of the last change
    keepalive_up BOOLEAN,
    keepalive_changed BIGINT,
    CHECK (NOT register OR (auth_username IS NOT NULL AND auth_password IS NOT NULL))
);

-- the trunk of a user for outgoing calls (no trunk = no outgoing calls)
ALTER TABLE subscribers ADD COLUMN trunk_id INTEGER REFERENCES trunks(id) ON DELETE SET NULL;

-- incoming calls of this trunk ring all members of the group; several groups may
-- share a trunk, then the members of all of them ring
ALTER TABLE groups ADD COLUMN trunk_id INTEGER REFERENCES trunks(id) ON DELETE SET NULL;
CREATE INDEX groups_trunk_id_idx ON groups (trunk_id);

-- uac module reads trunk registrations from this view (reload: kamcmd uac.reg_reload)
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
FROM trunks
WHERE register AND enabled;

INSERT INTO version (table_name, table_version) values ('uacreg','5');

-- htable katrunk of kamailio (keepalives of the trunks) is loaded from this view,
-- key = trunk id, value = interval|mode|lan|request uri|destination|from user|name
CREATE VIEW keepalive_trunks AS
SELECT
    id::text::VARCHAR(64) AS key_name,
    0 AS key_type,
    0 AS value_type,
    (keepalive_interval || '|' || keepalive_mode || '|' || (CASE WHEN lan THEN 1 ELSE 0 END)
        || '|sip:' || domain || '|' || coalesce(proxy, 'sip:' || domain)
        || '|' || coalesce(from_user, auth_username, 'keepalive') || '|' || name)::VARCHAR(512) AS key_value,
    0 AS expires
FROM trunks
WHERE enabled AND keepalive_mode <> 'off';

-- ----- media server (asterisk, service media) -----
-- Read by asterisk through res_config_pgsql (realtime), every user has a voicemail box.

-- voicemail boxes (app_voicemail realtime), PIN = subscribers.vm_pin
CREATE OR REPLACE VIEW vm_mailbox AS
SELECT
    id AS uniqueid,
    'default'::VARCHAR(80) AS context,
    username::VARCHAR(80) AS mailbox,
    vm_pin::VARCHAR(80) AS password,
    number::VARCHAR(80) AS fullname
FROM subscribers;

-- PIN changed in the voicemail menu
CREATE OR REPLACE FUNCTION vm_mailbox_update() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    UPDATE subscribers SET vm_pin = NEW.password WHERE id = OLD.uniqueid;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS vm_mailbox_update ON vm_mailbox;
CREATE TRIGGER vm_mailbox_update INSTEAD OF UPDATE ON vm_mailbox
    FOR EACH ROW EXECUTE FUNCTION vm_mailbox_update();

-- PJSIP endpoint and AoR per user (sorcery realtime), only used for MWI:
-- asterisk sends unsolicited NOTIFY message-summary to sip:<user>@127.0.0.1:5060
-- (kamailio), kamailio forwards it to the registered devices of the user
CREATE OR REPLACE VIEW ps_endpoints AS
SELECT
    username::VARCHAR(40) AS id,
    'transport-kamailio'::VARCHAR(40) AS transport,
    username::VARCHAR(2048) AS aors,
    'from-kamailio'::VARCHAR(40) AS context,
    'all'::VARCHAR(200) AS disallow,
    'alaw,ulaw'::VARCHAR(200) AS allow,
    (username || '@default')::VARCHAR(40) AS mailboxes
FROM subscribers;

CREATE OR REPLACE VIEW ps_aors AS
SELECT
    username::VARCHAR(40) AS id,
    ('sip:' || username || '@127.0.0.1:5060')::VARCHAR(255) AS contact,
    1 AS max_contacts,
    (username || '@default')::VARCHAR(80) AS mailboxes
FROM subscribers;

-- ----- provisioning helpers -----

-- add or update a user: SELECT kam_add_user('1001', '+4930123456', 'secret');
CREATE FUNCTION kam_add_user(p_username VARCHAR, p_number VARCHAR, p_password VARCHAR)
RETURNS INTEGER LANGUAGE sql AS $$
    INSERT INTO subscribers (username, number, password)
    VALUES (p_username, p_number, p_password)
    ON CONFLICT (username) DO UPDATE
        SET number = EXCLUDED.number, password = EXCLUDED.password
    RETURNING id;
$$;

-- assign the dedicated trunk of a user: SELECT kam_user_trunk('1001', 'provider-a');
-- NULL as trunk removes the assignment
CREATE FUNCTION kam_user_trunk(p_username VARCHAR, p_trunk VARCHAR)
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    UPDATE subscribers
    SET trunk_id = (SELECT id FROM trunks WHERE name = p_trunk)
    WHERE username = p_username;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'unknown user %', p_username;
    END IF;
    IF p_trunk IS NOT NULL AND NOT EXISTS (SELECT 1 FROM trunks WHERE name = p_trunk) THEN
        RAISE EXCEPTION 'unknown trunk %', p_trunk;
    END IF;
END;
$$;

-- assign a user to a group (group is created if missing): SELECT kam_user_to_group('1001', 'office');
CREATE FUNCTION kam_user_to_group(p_username VARCHAR, p_group VARCHAR)
RETURNS VOID LANGUAGE sql AS $$
    INSERT INTO groups (name) VALUES (p_group) ON CONFLICT (name) DO NOTHING;
    -- duplicates are removed by trigger subscribers_groups_check
    UPDATE subscribers
    SET groups = groups || (SELECT id FROM groups WHERE name = p_group)
    WHERE username = p_username;
$$;

-- incoming calls of a trunk ring all members of the group (group is created if missing):
-- SELECT kam_group_trunk('office', 'provider-a');
-- NULL as trunk removes the assignment
CREATE FUNCTION kam_group_trunk(p_group VARCHAR, p_trunk VARCHAR)
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    IF p_trunk IS NOT NULL AND NOT EXISTS (SELECT 1 FROM trunks WHERE name = p_trunk) THEN
        RAISE EXCEPTION 'unknown trunk %', p_trunk;
    END IF;
    INSERT INTO groups (name) VALUES (p_group) ON CONFLICT (name) DO NOTHING;
    UPDATE groups
    SET trunk_id = (SELECT id FROM trunks WHERE name = p_trunk)
    WHERE name = p_group;
END;
$$;

-- source networks from which incoming calls of a trunk are accepted:
-- SELECT kam_trunk_inbound('provider-a', '{192.168.0.1/32}');
CREATE FUNCTION kam_trunk_inbound(p_trunk VARCHAR, p_src CIDR[])
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    UPDATE trunks
    SET inbound_src = p_src
    WHERE name = p_trunk;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'unknown trunk %', p_trunk;
    END IF;
END;
$$;
