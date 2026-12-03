#
#  limits.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Rate limits: magic-link starts per address, and unknown invite codes per user (spec §4.4, §5.3).
# The per-client sign-in limit is raised on the sandbox, since every test request comes from
# one address; the per-address and invite limits are the spec's defaults.
#
# Variables (e2e/run.sh): base, mailpit, mailpit_user, mailpit_password, run, exchange_date,
# later_date, yesterday (UTC), past_date (3 days ago). Every address includes {{run}}, so runs never collide.

# ======================================================================== Starts per address
# 5 an hour per address, then 429 with Retry-After until the oldest is an hour old.
POST {{base}}/v1/auth/email/start
[Options]
repeat: 5
{"email": "limits-lou-{{run}}@example.com"}
HTTP 202

POST {{base}}/v1/auth/email/start
{"email": "limits-lou-{{run}}@example.com"}
HTTP 429
[Asserts]
header "Content-Type" contains "application/problem+json"
jsonpath "$.code" == "rate_limited"
jsonpath "$.status" == 429
header "Retry-After" toInt >= 3500
header "Retry-After" toInt <= 3600

# The limit is per address, after normalizing it: the same address in capitals is still limited...
POST {{base}}/v1/auth/email/start
{"email": "LIMITS-LOU-{{run}}@EXAMPLE.COM"}
HTTP 429

# ... and other addresses are not.
POST {{base}}/v1/auth/email/start
{"email": "limits-other-{{run}}@example.com"}
HTTP 202

# The latest email that did go out still works.
GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:limits-lou-{{run}}@example.com
HTTP 200
[Captures]
lou_message: jsonpath "$.messages[0].ID"

GET {{mailpit}}/api/v1/message/{{lou_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Captures]
lou_code: jsonpath "$.Text" regex /instead:\s+(\d{6})/
lou_link_token: jsonpath "$.Text" regex /auth\/email\?t=([A-Za-z0-9_-]+)/

POST {{base}}/v1/auth/email/verify
{"email": "limits-lou-{{run}}@example.com", "code": "{{lou_code}}"}
HTTP 200
[Captures]
lou: jsonpath "$.tokens.accessToken"
lou_id: jsonpath "$.user.id"
lou_terms: jsonpath "$.user.currentTermsVersion"

PATCH {{base}}/v1/me
Authorization: Bearer {{lou}}
{"displayName": "Lou", "acceptedTermsVersion": {{lou_terms}}}
HTTP 200
[Asserts]
jsonpath "$.needsOnboarding" == false


# ======================================================================== Unknown invite codes
# 10 unknown codes an hour per user; then 429.
GET {{base}}/v1/invites/ZZZZZZZZ
Authorization: Bearer {{lou}}
[Options]
repeat: 10
HTTP 404

GET {{base}}/v1/invites/ZZZZZZZZ
Authorization: Bearer {{lou}}
HTTP 429
[Asserts]
jsonpath "$.code" == "rate_limited"
header "Retry-After" toInt >= 3500

POST {{base}}/v1/invites/ZZZZZZZZ/join
Authorization: Bearer {{lou}}
HTTP 429

# ---- Max signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "limits-max-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:limits-max-{{run}}@example.com
HTTP 200
[Captures]
max_message: jsonpath "$.messages[0].ID"

GET {{mailpit}}/api/v1/message/{{max_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Captures]
max_code: jsonpath "$.Text" regex /instead:\s+(\d{6})/
max_link_token: jsonpath "$.Text" regex /auth\/email\?t=([A-Za-z0-9_-]+)/

POST {{base}}/v1/auth/email/verify
{"email": "limits-max-{{run}}@example.com", "code": "{{max_code}}"}
HTTP 200
[Captures]
max: jsonpath "$.tokens.accessToken"
max_id: jsonpath "$.user.id"
max_terms: jsonpath "$.user.currentTermsVersion"

PATCH {{base}}/v1/me
Authorization: Bearer {{max}}
{"displayName": "Max", "acceptedTermsVersion": {{max_terms}}}
HTTP 200
[Asserts]
jsonpath "$.needsOnboarding" == false

# Counted per user: someone else can still look codes up.
GET {{base}}/v1/invites/ZZZZZZZZ
Authorization: Bearer {{max}}
HTTP 404
