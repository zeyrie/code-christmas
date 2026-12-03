#
#  account.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Deleting an account: ownership moves, a drawn group is repaired, a last member's group goes, and the account is gone at once (spec §3.3).
#
# Variables (e2e/run.sh): base, mailpit, mailpit_user, mailpit_password, run, exchange_date,
# later_date, yesterday (UTC), past_date (3 days ago). Every address includes {{run}}, so runs never collide.

# ---- Olive signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "account-olive-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:account-olive-{{run}}@example.com
HTTP 200
[Captures]
olive_message: jsonpath "$.messages[0].ID"

GET {{mailpit}}/api/v1/message/{{olive_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Captures]
olive_code: jsonpath "$.Text" regex /instead:\s+(\d{6})/
olive_link_token: jsonpath "$.Text" regex /auth\/email\?t=([A-Za-z0-9_-]+)/

POST {{base}}/v1/auth/email/verify
{"email": "account-olive-{{run}}@example.com", "code": "{{olive_code}}"}
HTTP 200
[Captures]
olive: jsonpath "$.tokens.accessToken"
olive_id: jsonpath "$.user.id"
olive_terms: jsonpath "$.user.currentTermsVersion"

PATCH {{base}}/v1/me
Authorization: Bearer {{olive}}
{"displayName": "Olive", "acceptedTermsVersion": {{olive_terms}}}
HTTP 200
[Asserts]
jsonpath "$.needsOnboarding" == false

# ---- Bob signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "account-bob-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:account-bob-{{run}}@example.com
HTTP 200
[Captures]
bob_message: jsonpath "$.messages[0].ID"

GET {{mailpit}}/api/v1/message/{{bob_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Captures]
bob_code: jsonpath "$.Text" regex /instead:\s+(\d{6})/
bob_link_token: jsonpath "$.Text" regex /auth\/email\?t=([A-Za-z0-9_-]+)/

POST {{base}}/v1/auth/email/verify
{"email": "account-bob-{{run}}@example.com", "code": "{{bob_code}}"}
HTTP 200
[Captures]
bob: jsonpath "$.tokens.accessToken"
bob_id: jsonpath "$.user.id"
bob_terms: jsonpath "$.user.currentTermsVersion"

PATCH {{base}}/v1/me
Authorization: Bearer {{bob}}
{"displayName": "Bob", "acceptedTermsVersion": {{bob_terms}}}
HTTP 200
[Asserts]
jsonpath "$.needsOnboarding" == false

# ---- Carol signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "account-carol-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:account-carol-{{run}}@example.com
HTTP 200
[Captures]
carol_message: jsonpath "$.messages[0].ID"

GET {{mailpit}}/api/v1/message/{{carol_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Captures]
carol_code: jsonpath "$.Text" regex /instead:\s+(\d{6})/
carol_link_token: jsonpath "$.Text" regex /auth\/email\?t=([A-Za-z0-9_-]+)/

POST {{base}}/v1/auth/email/verify
{"email": "account-carol-{{run}}@example.com", "code": "{{carol_code}}"}
HTTP 200
[Captures]
carol: jsonpath "$.tokens.accessToken"
carol_id: jsonpath "$.user.id"
carol_terms: jsonpath "$.user.currentTermsVersion"

PATCH {{base}}/v1/me
Authorization: Bearer {{carol}}
{"displayName": "Carol", "acceptedTermsVersion": {{carol_terms}}}
HTTP 200
[Asserts]
jsonpath "$.needsOnboarding" == false

# ---- Dan signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "account-dan-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:account-dan-{{run}}@example.com
HTTP 200
[Captures]
dan_message: jsonpath "$.messages[0].ID"

GET {{mailpit}}/api/v1/message/{{dan_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Captures]
dan_code: jsonpath "$.Text" regex /instead:\s+(\d{6})/
dan_link_token: jsonpath "$.Text" regex /auth\/email\?t=([A-Za-z0-9_-]+)/

POST {{base}}/v1/auth/email/verify
{"email": "account-dan-{{run}}@example.com", "code": "{{dan_code}}"}
HTTP 200
[Captures]
dan: jsonpath "$.tokens.accessToken"
dan_id: jsonpath "$.user.id"
dan_terms: jsonpath "$.user.currentTermsVersion"

PATCH {{base}}/v1/me
Authorization: Bearer {{dan}}
{"displayName": "Dan", "acceptedTermsVersion": {{dan_terms}}}
HTTP 200
[Asserts]
jsonpath "$.needsOnboarding" == false

# ---- Erin signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "account-erin-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:account-erin-{{run}}@example.com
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
{"email": "account-erin-{{run}}@example.com", "code": "{{erin_code}}"}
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


# ======================================================================== A group Olive organizes
POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "Handover {{run}}", "exchangeDate": "{{exchange_date}}", "secretNames": false}
HTTP 201
[Captures]
handover: jsonpath "$.id"
handover_code: jsonpath "$.inviteCode"

POST {{base}}/v1/invites/{{handover_code}}/join
Authorization: Bearer {{bob}}
HTTP 200

POST {{base}}/v1/invites/{{handover_code}}/join
Authorization: Bearer {{carol}}
HTTP 200

# A group only Olive is in.
POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "Solo {{run}}", "exchangeDate": "{{exchange_date}}", "secretNames": false}
HTTP 201
[Captures]
solo_code: jsonpath "$.inviteCode"

# ======================================================================== A drawn group of five, Dan among them
POST {{base}}/v1/groups
Authorization: Bearer {{erin}}
{"name": "Drawn {{run}}", "exchangeDate": "{{exchange_date}}", "secretNames": false}
HTTP 201
[Captures]
drawn: jsonpath "$.id"
drawn_code: jsonpath "$.inviteCode"

POST {{base}}/v1/invites/{{drawn_code}}/join
Authorization: Bearer {{olive}}
HTTP 200

POST {{base}}/v1/invites/{{drawn_code}}/join
Authorization: Bearer {{bob}}
HTTP 200

POST {{base}}/v1/invites/{{drawn_code}}/join
Authorization: Bearer {{carol}}
HTTP 200

POST {{base}}/v1/invites/{{drawn_code}}/join
Authorization: Bearer {{dan}}
HTTP 200

POST {{base}}/v1/groups/{{drawn}}/draw
Authorization: Bearer {{erin}}
HTTP 200

# ======================================================================== Olive deletes her account
DELETE {{base}}/v1/me
Authorization: Bearer {{olive}}
HTTP 204

# Gone at once.
GET {{base}}/v1/me
Authorization: Bearer {{olive}}
HTTP 401

# Bob joined first, so the group is his now.
GET {{base}}/v1/groups/{{handover}}
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.myRole" == "organizer"
jsonpath "$.organizer.userId" == "{{bob_id}}"
jsonpath "$.memberCount" == 2

# Her solo group is gone with her.
GET {{base}}/v1/invites/{{solo_code}}
Authorization: Bearer {{bob}}
HTTP 404

# The drawn group was repaired around her: still drawn, four left, each with someone else.
GET {{base}}/v1/groups/{{drawn}}
Authorization: Bearer {{erin}}
HTTP 200
[Asserts]
jsonpath "$.state" == "drawn"
jsonpath "$.memberCount" == 4

GET {{base}}/v1/groups/{{drawn}}/assignment
Authorization: Bearer {{dan}}
HTTP 200
[Asserts]
jsonpath "$.gifteeName" matches /^(Bob|Carol|Erin)$/

# ======================================================================== Below three, the group reopens
DELETE {{base}}/v1/me
Authorization: Bearer {{dan}}
HTTP 204

DELETE {{base}}/v1/me
Authorization: Bearer {{carol}}
HTTP 204

GET {{base}}/v1/groups/{{drawn}}
Authorization: Bearer {{erin}}
HTTP 200
[Asserts]
jsonpath "$.state" == "open"
jsonpath "$.memberCount" == 2

DELETE {{base}}/v1/me
Authorization: Bearer {{bob}}
HTTP 204

DELETE {{base}}/v1/me
Authorization: Bearer {{erin}}
HTTP 204
