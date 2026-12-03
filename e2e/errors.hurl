#
#  errors.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# The error format, and requests that aren't what the API expects (spec §10).
#
# Variables (e2e/run.sh): base, mailpit, mailpit_user, mailpit_password, run, exchange_date,
# later_date, yesterday (UTC), past_date (3 days ago). Every address includes {{run}}, so runs never collide.

# ---- Erin signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "errors-erin-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:errors-erin-{{run}}@example.com
HTTP 200
[Captures]
erin_message: jsonpath "$.messages[0].ID"

GET {{mailpit}}/api/v1/message/{{erin_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Captures]
erin_code: jsonpath "$.Text" regex /instead:\s+(\d{6})/
erin_link_token: jsonpath "$.Text" regex /auth\/email\?t=([A-Za-z0-9_-]+)/

POST {{base}}/v1/auth/email/verify
{"email": "errors-erin-{{run}}@example.com", "code": "{{erin_code}}"}
HTTP 200
[Captures]
erin: jsonpath "$.tokens.accessToken"
erin_id: jsonpath "$.user.id"
erin_terms: jsonpath "$.user.currentTermsVersion"

PATCH {{base}}/v1/me
Authorization: Bearer {{erin}}
{"displayName": "Erin", "acceptedTermsVersion": {{erin_terms}}}
HTTP 200
[Asserts]
jsonpath "$.needsOnboarding" == false


# ======================================================================== Unknown routes
GET {{base}}/v1/no-such-thing
HTTP 404
[Asserts]
header "Content-Type" contains "application/problem+json"
jsonpath "$.code" == "not_found"
jsonpath "$.status" == 404
jsonpath "$.title" exists
jsonpath "$.type" exists

GET {{base}}/no-such-page
HTTP 404

# A wrong method is answered like an unknown route, revealing nothing about which routes exist.
DELETE {{base}}/v1/health
HTTP 404
[Asserts]
jsonpath "$.code" == "not_found"

PUT {{base}}/v1/auth/email/start
{"email": "x@example.com"}
HTTP 404

# ======================================================================== HEAD
# Answered like GET, without the body.
HEAD {{base}}/v1/health
HTTP 204

HEAD {{base}}/auth/email?t=abc
HTTP 200
[Asserts]
header "Content-Type" contains "text/html"
header "Cache-Control" contains "no-store"
bytes count == 0

HEAD {{base}}/v1/me
HTTP 401
[Asserts]
bytes count == 0

# ======================================================================== Bodies the API can't use
# Malformed JSON.
POST {{base}}/v1/groups
Authorization: Bearer {{erin}}
Content-Type: application/json
```
{"name": "Broken",
```
HTTP 400
[Asserts]
header "Content-Type" contains "application/problem+json"
jsonpath "$.code" == "validation_failed"
jsonpath "$.detail" == "The request couldn't be read: check that its JSON body and parameters match the API."

# Not JSON.
POST {{base}}/v1/groups
Authorization: Bearer {{erin}}
Content-Type: text/plain
```
name=Plain
```
HTTP 400
[Asserts]
jsonpath "$.code" == "validation_failed"
jsonpath "$.detail" == "The request body must be JSON, sent with Content-Type: application/json."

# A body over 64 KiB is refused before it's read.
POST {{base}}/v1/auth/email/start
Content-Type: application/json
file,big-body.json;
HTTP 400
[Asserts]
jsonpath "$.code" == "validation_failed"
jsonpath "$.detail" == "The request body is larger than this server accepts."

# A required body that's missing.
POST {{base}}/v1/groups
Authorization: Bearer {{erin}}
HTTP 400
[Asserts]
jsonpath "$.code" == "validation_failed"

# The right JSON with the wrong types.
POST {{base}}/v1/groups
Authorization: Bearer {{erin}}
{"name": 42, "exchangeDate": "{{exchange_date}}", "secretNames": "yes"}
HTTP 400
[Asserts]
jsonpath "$.code" == "validation_failed"
jsonpath "$.detail" == "The request couldn't be read: check that its JSON body and parameters match the API."

# A date that isn't a date.
POST {{base}}/v1/groups
Authorization: Bearer {{erin}}
{"name": "Dates", "exchangeDate": "31/12/2026", "secretNames": false}
HTTP 400
[Asserts]
jsonpath "$.code" == "validation_failed"

# A value outside an enum.
PATCH {{base}}/v1/groups/00000000-0000-7000-8000-000000000000
Authorization: Bearer {{erin}}
{"clear": ["name"]}
HTTP 400
[Asserts]
jsonpath "$.code" == "validation_failed"

# Failures never leak how the server is built.
POST {{base}}/v1/groups
Authorization: Bearer {{erin}}
Content-Type: application/json
```
[1, 2
```
HTTP 400
[Asserts]
body not contains "Swift"
body not contains "Decoding"
body not contains "codingPath"
body not contains "underlying"

# ======================================================================== Not built yet
# Push notifications arrive in S8; until then registering a device answers 501.
PUT {{base}}/v1/devices
Authorization: Bearer {{erin}}
{"platform": "ios", "token": "abc"}
HTTP 501
[Asserts]
jsonpath "$.code" == "not_implemented"
