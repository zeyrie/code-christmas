#
#  membership.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Invites, joining, the member list, leaving and removal, and secret names (spec §5.3, §5.5, §5.6).
#
# Variables (e2e/run.sh): base, mailpit, mailpit_user, mailpit_password, run, exchange_date,
# later_date, yesterday (UTC), past_date (3 days ago). Every address includes {{run}}, so runs never collide.

# ---- Olive signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "members-olive-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:members-olive-{{run}}@example.com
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
{"email": "members-olive-{{run}}@example.com", "code": "{{olive_code}}"}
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

# ---- bob signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "members-bob-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:members-bob-{{run}}@example.com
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
{"email": "members-bob-{{run}}@example.com", "code": "{{bob_code}}"}
HTTP 200
[Captures]
bob: jsonpath "$.tokens.accessToken"
bob_id: jsonpath "$.user.id"
bob_terms: jsonpath "$.user.currentTermsVersion"

PATCH {{base}}/v1/me
Authorization: Bearer {{bob}}
{"displayName": "bob", "acceptedTermsVersion": {{bob_terms}}}
HTTP 200
[Asserts]
jsonpath "$.needsOnboarding" == false

# ---- Carol signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "members-carol-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:members-carol-{{run}}@example.com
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
{"email": "members-carol-{{run}}@example.com", "code": "{{carol_code}}"}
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


# ======================================================================== A plain group
POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "Plain {{run}}", "exchangeDate": "{{exchange_date}}", "secretNames": false}
HTTP 201
[Captures]
plain: jsonpath "$.id"
plain_code: jsonpath "$.inviteCode"
plain_code_start: jsonpath "$.inviteCode" regex /^(.{4})/
plain_code_end: jsonpath "$.inviteCode" regex /(.{4})$/

# ======================================================================== Previewing an invite
# Codes are read as typed: hyphens and spaces are ignored.
GET {{base}}/v1/invites/{{plain_code_start}}-{{plain_code_end}}
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.groupName" == "Plain {{run}}"
jsonpath "$.organizerName" == "Olive"
jsonpath "$.memberCount" == 1
jsonpath "$.exchangeDate" == "{{exchange_date}}"
jsonpath "$.state" == "open"
jsonpath "$.secretNames" == false
jsonpath "$.myStatus" == "none"

GET {{base}}/v1/invites/ZZZZZZZZ
Authorization: Bearer {{bob}}
HTTP 404
[Asserts]
jsonpath "$.code" == "not_found"

# Signing in is required.
GET {{base}}/v1/invites/{{plain_code}}
HTTP 401

# ======================================================================== Joining
# A plain group refuses a secret name.
POST {{base}}/v1/invites/{{plain_code}}/join
Authorization: Bearer {{bob}}
{"secretName": "Comet"}
HTTP 400
[Asserts]
jsonpath "$.errors[?(@.field=='secretName')].field" == "secretName"

# No body at all is how a plain group is joined.
POST {{base}}/v1/invites/{{plain_code_start}}%20{{plain_code_end}}/join
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.id" == "{{plain}}"
jsonpath "$.myRole" == "member"
jsonpath "$.memberCount" == 2
jsonpath "$.organizer.userId" == "{{olive_id}}"

POST {{base}}/v1/invites/{{plain_code}}/join
Authorization: Bearer {{bob}}
HTTP 409
[Asserts]
jsonpath "$.code" == "already_member"

GET {{base}}/v1/invites/{{plain_code}}
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.myStatus" == "member"

# An empty JSON object works too.
POST {{base}}/v1/invites/{{plain_code}}/join
Authorization: Bearer {{carol}}
{}
HTTP 200
[Asserts]
jsonpath "$.memberCount" == 3

GET {{base}}/v1/groups
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.groups" count == 1
jsonpath "$.groups[0].id" == "{{plain}}"

# ======================================================================== The member list
# Sorted by name ignoring case ("bob" before "Carol" before "Olive"), with wishlist status
# and nothing about when anyone joined (spec §5.6).
GET {{base}}/v1/groups/{{plain}}/members
Authorization: Bearer {{carol}}
HTTP 200
[Asserts]
jsonpath "$.members" count == 3
jsonpath "$.members[0].displayName" == "bob"
jsonpath "$.members[1].displayName" == "Carol"
jsonpath "$.members[2].displayName" == "Olive"
jsonpath "$.members[2].role" == "organizer"
jsonpath "$.members[0].role" == "member"
jsonpath "$.members[0].hasWishlist" == false
body not contains "joinedAt"
body not contains "secretName"

# ======================================================================== Who may do what
# Members get 403 for organizer actions...
PATCH {{base}}/v1/groups/{{plain}}
Authorization: Bearer {{bob}}
{"name": "Taken over"}
HTTP 403
[Asserts]
jsonpath "$.code" == "forbidden"

POST {{base}}/v1/groups/{{plain}}/invite-code
Authorization: Bearer {{bob}}
HTTP 403

DELETE {{base}}/v1/groups/{{plain}}
Authorization: Bearer {{bob}}
HTTP 403

DELETE {{base}}/v1/groups/{{plain}}/members/{{carol_id}}
Authorization: Bearer {{bob}}
HTTP 403

# ... and the setting can't change once anyone has joined.
PATCH {{base}}/v1/groups/{{plain}}
Authorization: Bearer {{olive}}
{"secretNames": true}
HTTP 409
[Asserts]
jsonpath "$.code" == "setting_locked"

# Sending the current value is always fine.
PATCH {{base}}/v1/groups/{{plain}}
Authorization: Bearer {{olive}}
{"secretNames": false}
HTTP 200

# ======================================================================== Leaving and removal
DELETE {{base}}/v1/groups/{{plain}}/members/{{olive_id}}
Authorization: Bearer {{olive}}
HTTP 409
[Asserts]
jsonpath "$.code" == "organizer_cannot_leave"

# Bob leaves; the organizer removes Carol.
DELETE {{base}}/v1/groups/{{plain}}/members/{{bob_id}}
Authorization: Bearer {{bob}}
HTTP 204

DELETE {{base}}/v1/groups/{{plain}}/members/{{carol_id}}
Authorization: Bearer {{olive}}
HTTP 204

# Non-members get 404 for anything about the group, not 403.
GET {{base}}/v1/groups/{{plain}}
Authorization: Bearer {{bob}}
HTTP 404
[Asserts]
jsonpath "$.code" == "not_found"

GET {{base}}/v1/groups/{{plain}}/members
Authorization: Bearer {{carol}}
HTTP 404

PATCH {{base}}/v1/groups/{{plain}}
Authorization: Bearer {{carol}}
{"name": "x"}
HTTP 404

GET {{base}}/v1/groups/{{plain}}
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.memberCount" == 1

# No blocking: someone who left can join again with the code.
POST {{base}}/v1/invites/{{plain_code}}/join
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.memberCount" == 2

# ======================================================================== Secret names
POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "Secret {{run}}", "exchangeDate": "{{exchange_date}}", "secretNames": true, "mySecretName": "Rudolph"}
HTTP 201
[Captures]
secret: jsonpath "$.id"
secret_code: jsonpath "$.inviteCode"

GET {{base}}/v1/invites/{{secret_code}}
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.secretNames" == true

# ======================================================================== Suggestions
# Festive names, five by default, up to ten; for a group, never one already taken there.
GET {{base}}/v1/secret-names/suggestions
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.names" count == 5
jsonpath "$.names[0]" matches /^[A-Z][a-z]+ [A-Z][a-z]+( [A-Z][a-z]+)?$/
jsonpath "$.names[4]" matches /^[A-Z][a-z]+ [A-Z][a-z]+( [A-Z][a-z]+)?$/

GET {{base}}/v1/secret-names/suggestions
Authorization: Bearer {{bob}}
[Query]
invite: {{secret_code}}
count: 10
HTTP 200
[Asserts]
jsonpath "$.names" count == 10
body not contains "Rudolph"

GET {{base}}/v1/secret-names/suggestions
Authorization: Bearer {{bob}}
[Query]
count: 11
HTTP 400
[Asserts]
jsonpath "$.errors[?(@.field=='count')].field" == "count"

GET {{base}}/v1/secret-names/suggestions
[Query]
invite: {{secret_code}}
HTTP 401

# ======================================================================== Joining with a secret name
# A name someone types is checked: unique ignoring case, 1 to 30 characters.
POST {{base}}/v1/invites/{{secret_code}}/join
Authorization: Bearer {{bob}}
{"secretName": " rudolph "}
HTTP 409
[Asserts]
jsonpath "$.code" == "secret_name_taken"

POST {{base}}/v1/invites/{{secret_code}}/join
Authorization: Bearer {{bob}}
{"secretName": "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}
HTTP 400
[Asserts]
jsonpath "$.errors[?(@.field=='secretName')].field" == "secretName"

POST {{base}}/v1/invites/{{secret_code}}/join
Authorization: Bearer {{bob}}
{"secretName": "  Comet  "}
HTTP 200
[Asserts]
jsonpath "$.mySecretName" == "Comet"
jsonpath "$.memberCount" == 2

# Leaving it out gives a generated one.
POST {{base}}/v1/invites/{{secret_code}}/join
Authorization: Bearer {{carol}}
HTTP 200
[Asserts]
jsonpath "$.mySecretName" matches /^[A-Z][a-z]+ [A-Z][a-z]+( [A-Z][a-z]+)?$/
jsonpath "$.memberCount" == 3

# Nobody sees anyone else's secret name, the organizer included, and no wishlist status (spec §5.6).
GET {{base}}/v1/groups/{{secret}}/members
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.members" count == 3
body not contains "Comet"
body not contains "hasWishlist"
body not contains "secretName"

GET {{base}}/v1/groups/{{secret}}
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.mySecretName" == "Rudolph"
body not contains "Comet"

GET {{base}}/v1/groups/{{secret}}
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.mySecretName" == "Comet"
body not contains "Rudolph"

# Changing it, still unique.
PUT {{base}}/v1/groups/{{secret}}/secret-name
Authorization: Bearer {{bob}}
{"secretName": "RUDOLPH"}
HTTP 409
[Asserts]
jsonpath "$.code" == "secret_name_taken"

PUT {{base}}/v1/groups/{{secret}}/secret-name
Authorization: Bearer {{bob}}
{"secretName": "Blitzen"}
HTTP 200
[Asserts]
jsonpath "$.mySecretName" == "Blitzen"

# In a plain group, sending a secret name is a 400 (spec §5.6).
PUT {{base}}/v1/groups/{{plain}}/secret-name
Authorization: Bearer {{bob}}
{"secretName": "Blitzen"}
HTTP 400
[Asserts]
jsonpath "$.errors[?(@.field=='secretName')].field" == "secretName"

# ======================================================================== Tidying up
DELETE {{base}}/v1/groups/{{secret}}
Authorization: Bearer {{olive}}
HTTP 204

DELETE {{base}}/v1/groups/{{plain}}
Authorization: Bearer {{olive}}
HTTP 204
