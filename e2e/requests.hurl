#
#  requests.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Changes after the draw: join requests, approval by insert or redraw, decline, and leaving with repair (spec §5.4, §5.5, §6.4).
#
# Variables (e2e/run.sh): base, mailpit, mailpit_user, mailpit_password, run, exchange_date,
# later_date, yesterday (UTC), past_date (3 days ago). Every address includes {{run}}, so runs never collide.

# ---- Olive signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "requests-olive-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:requests-olive-{{run}}@example.com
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
{"email": "requests-olive-{{run}}@example.com", "code": "{{olive_code}}"}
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
{"email": "requests-bob-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:requests-bob-{{run}}@example.com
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
{"email": "requests-bob-{{run}}@example.com", "code": "{{bob_code}}"}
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
{"email": "requests-carol-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:requests-carol-{{run}}@example.com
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
{"email": "requests-carol-{{run}}@example.com", "code": "{{carol_code}}"}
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
{"email": "requests-dan-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:requests-dan-{{run}}@example.com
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
{"email": "requests-dan-{{run}}@example.com", "code": "{{dan_code}}"}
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
{"email": "requests-erin-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:requests-erin-{{run}}@example.com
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
{"email": "requests-erin-{{run}}@example.com", "code": "{{erin_code}}"}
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


# ======================================================================== A drawn group of three
POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "Changes {{run}}", "exchangeDate": "{{exchange_date}}", "secretNames": false}
HTTP 201
[Captures]
group: jsonpath "$.id"
code: jsonpath "$.inviteCode"

POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{bob}}
HTTP 200

POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{carol}}
HTTP 200

POST {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{olive}}
HTTP 200

# Three is the minimum: nobody can leave or be removed.
DELETE {{base}}/v1/groups/{{group}}/members/{{bob_id}}
Authorization: Bearer {{bob}}
HTTP 409
[Asserts]
jsonpath "$.code" == "would_drop_below_minimum"

DELETE {{base}}/v1/groups/{{group}}/members/{{bob_id}}
Authorization: Bearer {{olive}}
HTTP 409

# ======================================================================== Asking to join
POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{dan}}
HTTP 202
[Asserts]
jsonpath "$.status" == "pending"

# Asking again changes nothing.
POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{dan}}
HTTP 202

GET {{base}}/v1/invites/{{code}}
Authorization: Bearer {{dan}}
HTTP 200
[Asserts]
jsonpath "$.myStatus" == "pending"
jsonpath "$.state" == "drawn"
jsonpath "$.memberCount" == 3

# A requester isn't a member yet.
GET {{base}}/v1/groups/{{group}}
Authorization: Bearer {{dan}}
HTTP 404

GET {{base}}/v1/groups/{{group}}/join-requests
Authorization: Bearer {{bob}}
HTTP 403

GET {{base}}/v1/groups/{{group}}/join-requests
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.requests" count == 1
jsonpath "$.requests[0].userId" == "{{dan_id}}"
jsonpath "$.requests[0].displayName" == "Dan"
jsonpath "$.requests[0].requestedAt" isIsoDate

# ======================================================================== Approving
# A drawn group needs a mode; excluded people must be members.
POST {{base}}/v1/groups/{{group}}/join-requests/{{dan_id}}/approve
Authorization: Bearer {{olive}}
{}
HTTP 400
[Asserts]
jsonpath "$.errors[?(@.field=='mode')].field" == "mode"

POST {{base}}/v1/groups/{{group}}/join-requests/{{dan_id}}/approve
Authorization: Bearer {{olive}}
{"mode": "insert", "excludedUserIds": ["{{erin_id}}"]}
HTTP 400
[Asserts]
jsonpath "$.errors[?(@.field=='excludedUserIds[0]')].field" == "excludedUserIds[0]"

# Excluded from everyone, the newcomer can't be placed; nothing changes.
POST {{base}}/v1/groups/{{group}}/join-requests/{{dan_id}}/approve
Authorization: Bearer {{olive}}
{"mode": "insert", "excludedUserIds": ["{{olive_id}}", "{{bob_id}}", "{{carol_id}}"]}
HTTP 422
[Asserts]
jsonpath "$.code" == "insertion_infeasible"

POST {{base}}/v1/groups/{{group}}/join-requests/{{dan_id}}/approve
Authorization: Bearer {{olive}}
{"mode": "redraw", "excludedUserIds": ["{{olive_id}}", "{{bob_id}}", "{{carol_id}}"]}
HTTP 422
[Asserts]
jsonpath "$.code" == "draw_infeasible"
jsonpath "$.drawProblems[0].code" == "member_fully_excluded"
jsonpath "$.drawProblems[0].memberIds[0]" == "{{dan_id}}"

GET {{base}}/v1/groups/{{group}}/join-requests
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.requests" count == 1

GET {{base}}/v1/groups/{{group}}/exclusions
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.exclusions" count == 0

# Insert: Dan takes one Santa's place, never next to Bob.
POST {{base}}/v1/groups/{{group}}/join-requests/{{dan_id}}/approve
Authorization: Bearer {{olive}}
{"mode": "insert", "excludedUserIds": ["{{bob_id}}"]}
HTTP 200
[Asserts]
jsonpath "$.memberCount" == 4
jsonpath "$.state" == "drawn"

GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{dan}}
HTTP 200
[Asserts]
jsonpath "$.gifteeName" matches /^(Olive|Carol)$/

GET {{base}}/v1/groups/{{group}}/join-requests
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.requests" count == 0

# ======================================================================== Declining, then redraw
POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{erin}}
HTTP 202

DELETE {{base}}/v1/groups/{{group}}/join-requests/{{erin_id}}
Authorization: Bearer {{olive}}
HTTP 204

DELETE {{base}}/v1/groups/{{group}}/join-requests/{{erin_id}}
Authorization: Bearer {{olive}}
HTTP 404

GET {{base}}/v1/invites/{{code}}
Authorization: Bearer {{erin}}
HTTP 200
[Asserts]
jsonpath "$.myStatus" == "none"

# No blocking: Erin asks again, and is drawn in with everyone.
POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{erin}}
HTTP 202

POST {{base}}/v1/groups/{{group}}/join-requests/{{erin_id}}/approve
Authorization: Bearer {{olive}}
{"mode": "redraw"}
HTTP 200
[Asserts]
jsonpath "$.memberCount" == 5

GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{erin}}
HTTP 200
[Asserts]
jsonpath "$.gifteeName" matches /^(Olive|Bob|Carol|Dan)$/

# ======================================================================== Leaving with repair
DELETE {{base}}/v1/groups/{{group}}/members/{{dan_id}}
Authorization: Bearer {{dan}}
HTTP 204

DELETE {{base}}/v1/groups/{{group}}/members/{{erin_id}}
Authorization: Bearer {{olive}}
HTTP 204

GET {{base}}/v1/groups/{{group}}
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.state" == "drawn"
jsonpath "$.memberCount" == 3

# The three left still each have someone else.
GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.gifteeName" matches /^(Bob|Carol)$/

GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.gifteeName" matches /^(Olive|Carol)$/

GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{carol}}
HTTP 200
[Asserts]
jsonpath "$.gifteeName" matches /^(Olive|Bob)$/

# ======================================================================== Reset converts requests
POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{dan}}
HTTP 202

DELETE {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.state" == "open"
jsonpath "$.memberCount" == 4

GET {{base}}/v1/groups/{{group}}
Authorization: Bearer {{dan}}
HTTP 200
[Asserts]
jsonpath "$.myRole" == "member"

DELETE {{base}}/v1/groups/{{group}}
Authorization: Bearer {{olive}}
HTTP 204
