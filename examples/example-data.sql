-- Example provisioning (not loaded automatically)
-- docker compose exec -T postgres psql -U kamailio kamailio < postgres/examples/example-data.sql

-- trunk with registration + digest authentication
INSERT INTO trunks (name, domain, proxy, auth_username, auth_password, register, strip, prefix)
VALUES ('provider-reg', 'sip.provider-a.example', NULL, '4930111111', 'trunk-secret', true, 0, '');

-- trunk with digest authentication on INVITE only (no registration)
INSERT INTO trunks (name, domain, proxy, auth_username, auth_password, register)
VALUES ('provider-digest', 'sip.provider-b.example', 'sip:proxy.provider-b.example:5060;transport=udp', 'acct42', 'trunk-secret', false);

-- IP based trunk, provider trusts the public IP of kamailio; SIP OPTIONS keepalive
-- every 30 s (calls fail at once with the announcement "unreachable" while it is down)
INSERT INTO trunks (name, domain, from_user, register, strip, prefix, keepalive_mode, keepalive_interval)
VALUES ('provider-ip', 'pstn.provider-c.example', '4930222222', false, 1, '+49', 'options', 30);

-- users
SELECT kam_add_user('1001', '+4930111111', 'user-secret');
SELECT kam_add_user('1002', '+4930111112', 'user-secret');

-- keepalive of 1002: double-CRLF on TCP/TLS (SIP OPTIONS on UDP) every 30 s
UPDATE subscribers SET keepalive_mode = 'crlf', keepalive_interval = 30 WHERE username = '1002';

-- trunk of each user for outgoing calls
SELECT kam_user_trunk('1001', 'provider-reg');
SELECT kam_user_trunk('1002', 'provider-digest');

-- incoming calls: accepted from the provider network, ring all members of group 'office'
SELECT kam_trunk_inbound('provider-ip', '{198.51.100.0/24}');
SELECT kam_group_trunk('office', 'provider-ip');
SELECT kam_user_to_group('1001', 'office');
SELECT kam_user_to_group('1002', 'office');
