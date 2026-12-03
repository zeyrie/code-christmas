#
#  groups.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Creating, listing, editing, rotating the code of and deleting groups (spec §5.1–5.3).
#
# Variables (e2e/run.sh): base, mailpit, mailpit_user, mailpit_password, run, exchange_date,
# later_date, yesterday (UTC), past_date (3 days ago). Every address includes {{run}}, so runs never collide.

# ---- Olive Organizer signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "groups-olive-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:groups-olive-{{run}}@example.com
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
{"email": "groups-olive-{{run}}@example.com", "code": "{{olive_code}}"}
HTTP 200
[Captures]
olive: jsonpath "$.tokens.accessToken"
olive_id: jsonpath "$.user.id"
olive_terms: jsonpath "$.user.currentTermsVersion"

PATCH {{base}}/v1/me
Authorization: Bearer {{olive}}
{"displayName": "Olive Organizer", "acceptedTermsVersion": {{olive_terms}}}
HTTP 200
[Asserts]
jsonpath "$.needsOnboarding" == false


# ======================================================================== Creating
# Every bad field is reported at once, and nothing is created (spec §5.3, §10).
POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "  ", "exchangeDate": "{{past_date}}", "secretNames": false,
 "budget": {"amountMinor": 2500, "currency": "XYZ"}, "description": "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}
HTTP 400
[Asserts]
header "Content-Type" contains "application/problem+json"
jsonpath "$.code" == "validation_failed"
jsonpath "$.errors[?(@.field=='name')].field" == "name"
jsonpath "$.errors[?(@.field=='exchangeDate')].field" == "exchangeDate"
jsonpath "$.errors[?(@.field=='budget.currency')].field" == "budget.currency"
jsonpath "$.errors[?(@.field=='description')].field" == "description"

GET {{base}}/v1/groups
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.groups" count == 0

# A secret-names group without the organizer's secret name gives them a generated one
# ("Adjective Noun"); a plain group refuses one.
POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "Secret {{run}}", "exchangeDate": "{{exchange_date}}", "secretNames": true}
HTTP 201
[Asserts]
jsonpath "$.mySecretName" matches /^[A-Z][a-z]+ [A-Z][a-z]+( [A-Z][a-z]+)?$/
[Captures]
generated_group: jsonpath "$.id"

DELETE {{base}}/v1/groups/{{generated_group}}
Authorization: Bearer {{olive}}
HTTP 204

POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "Plain", "exchangeDate": "{{exchange_date}}", "secretNames": false, "mySecretName": "Rudolph"}
HTTP 400
[Asserts]
jsonpath "$.errors[?(@.field=='mySecretName')].field" == "mySecretName"

# Name and description are trimmed; the caller is the organizer and only member.
POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "  Office Party {{run}}  ", "description": " Bring a gift ", "exchangeDate": "{{exchange_date}}",
 "secretNames": false, "budget": {"amountMinor": 2500, "currency": "EUR"}}
HTTP 201
[Asserts]
jsonpath "$.id" matches /^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
jsonpath "$.name" == "Office Party {{run}}"
jsonpath "$.description" == "Bring a gift"
jsonpath "$.budget.amountMinor" == 2500
jsonpath "$.budget.currency" == "EUR"
jsonpath "$.exchangeDate" == "{{exchange_date}}"
jsonpath "$.secretNames" == false
jsonpath "$.mySecretName" not exists
jsonpath "$.state" == "open"
jsonpath "$.myRole" == "organizer"
jsonpath "$.organizer.userId" == "{{olive_id}}"
jsonpath "$.organizer.displayName" == "Olive Organizer"
jsonpath "$.memberCount" == 1
jsonpath "$.inviteCode" matches /^[0-9A-HJKMNP-TV-Z]{8}$/
jsonpath "$.createdAt" isIsoDate
jsonpath "$.drawnAt" not exists
[Captures]
office: jsonpath "$.id"
office_code: jsonpath "$.inviteCode"

# Yesterday (UTC) is still allowed, to allow for time zones; without a budget, there's none.
POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "Second {{run}}", "exchangeDate": "{{yesterday}}", "secretNames": true, "mySecretName": "  Dasher "}
HTTP 201
[Asserts]
jsonpath "$.exchangeDate" == "{{yesterday}}"
jsonpath "$.mySecretName" == "Dasher"
jsonpath "$.budget" not exists
jsonpath "$.description" not exists
[Captures]
second: jsonpath "$.id"

# ======================================================================== Listing
# Newest first.
GET {{base}}/v1/groups
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.groups" count == 2
jsonpath "$.groups[0].id" == "{{second}}"
jsonpath "$.groups[1].id" == "{{office}}"

GET {{base}}/v1/groups/{{office}}
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.id" == "{{office}}"
jsonpath "$.inviteCode" == "{{office_code}}"

# Unknown and malformed group IDs: neither names a group the caller can see.
GET {{base}}/v1/groups/00000000-0000-7000-8000-000000000000
Authorization: Bearer {{olive}}
HTTP 404
[Asserts]
jsonpath "$.code" == "not_found"

GET {{base}}/v1/groups/not-a-uuid
Authorization: Bearer {{olive}}
HTTP 404
[Asserts]
jsonpath "$.code" == "not_found"

# ======================================================================== Editing
# Only the fields sent change.
PATCH {{base}}/v1/groups/{{office}}
Authorization: Bearer {{olive}}
{"name": "Office Party (renamed) {{run}}", "exchangeDate": "{{later_date}}"}
HTTP 200
[Asserts]
jsonpath "$.name" == "Office Party (renamed) {{run}}"
jsonpath "$.exchangeDate" == "{{later_date}}"
jsonpath "$.description" == "Bring a gift"
jsonpath "$.budget.currency" == "EUR"

# All or nothing: one bad field stops the good one too.
PATCH {{base}}/v1/groups/{{office}}
Authorization: Bearer {{olive}}
{"name": "Would change", "exchangeDate": "{{past_date}}"}
HTTP 400
[Asserts]
jsonpath "$.errors[?(@.field=='exchangeDate')].field" == "exchangeDate"

# A field can't be cleared and sent together.
PATCH {{base}}/v1/groups/{{office}}
Authorization: Bearer {{olive}}
{"description": "new", "clear": ["description"]}
HTTP 400
[Asserts]
jsonpath "$.code" == "validation_failed"

GET {{base}}/v1/groups/{{office}}
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.name" == "Office Party (renamed) {{run}}"
jsonpath "$.description" == "Bring a gift"

# Clearing removes the optional fields; a blank description means none.
PATCH {{base}}/v1/groups/{{office}}
Authorization: Bearer {{olive}}
{"clear": ["budget"], "description": "   "}
HTTP 200
[Asserts]
jsonpath "$.budget" not exists
jsonpath "$.description" not exists

# While the organizer is alone, the secret-names setting can change both ways: off removes
# their secret name, on gives them a generated one.
PATCH {{base}}/v1/groups/{{second}}
Authorization: Bearer {{olive}}
{"secretNames": false}
HTTP 200
[Asserts]
jsonpath "$.secretNames" == false
jsonpath "$.mySecretName" not exists

PATCH {{base}}/v1/groups/{{second}}
Authorization: Bearer {{olive}}
{"secretNames": true}
HTTP 200
[Asserts]
jsonpath "$.secretNames" == true
jsonpath "$.mySecretName" matches /^[A-Z][a-z]+ [A-Z][a-z]+( [A-Z][a-z]+)?$/

# ======================================================================== Invite codes
POST {{base}}/v1/groups/{{office}}/invite-code
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.inviteCode" != "{{office_code}}"
jsonpath "$.inviteCode" matches /^[0-9A-HJKMNP-TV-Z]{8}$/
[Captures]
office_new_code: jsonpath "$.inviteCode"

# The old code stops working at once.
GET {{base}}/v1/invites/{{office_code}}
Authorization: Bearer {{olive}}
HTTP 404

GET {{base}}/v1/invites/{{office_new_code}}
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.groupName" == "Office Party (renamed) {{run}}"
jsonpath "$.organizerName" == "Olive Organizer"
jsonpath "$.myStatus" == "member"

# ======================================================================== Deleting
DELETE {{base}}/v1/groups/{{second}}
Authorization: Bearer {{olive}}
HTTP 204

GET {{base}}/v1/groups/{{second}}
Authorization: Bearer {{olive}}
HTTP 404

GET {{base}}/v1/groups
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.groups" count == 1
jsonpath "$.groups[0].id" == "{{office}}"

DELETE {{base}}/v1/groups/{{office}}
Authorization: Bearer {{olive}}
HTTP 204
