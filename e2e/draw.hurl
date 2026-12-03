#
#  draw.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Exclusions, the draw, assignments and reset, in a plain and a secret-names group (spec §5.3, §6).
#
# Variables (e2e/run.sh): base, mailpit, mailpit_user, mailpit_password, run, exchange_date,
# later_date, yesterday (UTC), past_date (3 days ago). Every address includes {{run}}, so runs never collide.

# ---- Olive signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "draw-olive-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:draw-olive-{{run}}@example.com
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
{"email": "draw-olive-{{run}}@example.com", "code": "{{olive_code}}"}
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
{"email": "draw-bob-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:draw-bob-{{run}}@example.com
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
{"email": "draw-bob-{{run}}@example.com", "code": "{{bob_code}}"}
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
{"email": "draw-carol-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:draw-carol-{{run}}@example.com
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
{"email": "draw-carol-{{run}}@example.com", "code": "{{carol_code}}"}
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
{"email": "draw-dan-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:draw-dan-{{run}}@example.com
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
{"email": "draw-dan-{{run}}@example.com", "code": "{{dan_code}}"}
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


# ======================================================================== Exclusions
POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "Draw {{run}}", "exchangeDate": "{{exchange_date}}", "secretNames": false}
HTTP 201
[Captures]
group: jsonpath "$.id"
code: jsonpath "$.inviteCode"

# Alone, the organizer can't be drawn.
GET {{base}}/v1/groups/{{group}}/exclusions
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.exclusions" count == 0
jsonpath "$.drawCheck.drawable" == false
jsonpath "$.drawCheck.problems[0].code" == "not_enough_members"

POST {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{olive}}
HTTP 422
[Asserts]
jsonpath "$.code" == "draw_infeasible"
jsonpath "$.drawProblems[0].code" == "not_enough_members"

POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{bob}}
HTTP 200

POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{carol}}
HTTP 200

POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{dan}}
HTTP 200

# Only the organizer manages exclusions.
GET {{base}}/v1/groups/{{group}}/exclusions
Authorization: Bearer {{bob}}
HTTP 403

# Bad pairs are named by position, and nothing is saved.
PUT {{base}}/v1/groups/{{group}}/exclusions
Authorization: Bearer {{olive}}
{"exclusions": [{"userA": "{{bob_id}}", "userB": "{{bob_id}}"}, {"userA": "{{bob_id}}", "userB": "00000000-0000-7000-8000-000000000000"}]}
HTTP 400
[Asserts]
jsonpath "$.errors[?(@.field=='exclusions[0]')].field" == "exclusions[0]"
jsonpath "$.errors[?(@.field=='exclusions[1]')].field" == "exclusions[1]"

# Pairs are symmetric: repeated and reversed ones are one pair.
PUT {{base}}/v1/groups/{{group}}/exclusions
Authorization: Bearer {{olive}}
{"exclusions": [{"userA": "{{olive_id}}", "userB": "{{bob_id}}"}, {"userA": "{{bob_id}}", "userB": "{{olive_id}}"}]}
HTTP 200
[Asserts]
jsonpath "$.exclusions" count == 1
jsonpath "$.drawCheck.drawable" == true

# Saved even when impossible, with the reason: Olive excluded from everyone.
PUT {{base}}/v1/groups/{{group}}/exclusions
Authorization: Bearer {{olive}}
{"exclusions": [{"userA": "{{olive_id}}", "userB": "{{bob_id}}"}, {"userA": "{{olive_id}}", "userB": "{{carol_id}}"},
                {"userA": "{{olive_id}}", "userB": "{{dan_id}}"}]}
HTTP 200
[Asserts]
jsonpath "$.exclusions" count == 3
jsonpath "$.drawCheck.drawable" == false
jsonpath "$.drawCheck.problems[0].code" == "member_fully_excluded"
jsonpath "$.drawCheck.problems[0].memberIds[0]" == "{{olive_id}}"

POST {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{olive}}
HTTP 422
[Asserts]
jsonpath "$.drawProblems[0].code" == "member_fully_excluded"

PUT {{base}}/v1/groups/{{group}}/exclusions
Authorization: Bearer {{olive}}
{"exclusions": [{"userA": "{{olive_id}}", "userB": "{{bob_id}}"}]}
HTTP 200

# ======================================================================== Drawing
POST {{base}}/v1/groups/{{group}}/wishlist/items
Authorization: Bearer {{olive}}
{"title": "Wish of Olive"}
HTTP 201

POST {{base}}/v1/groups/{{group}}/wishlist/items
Authorization: Bearer {{bob}}
{"title": "Wish of Bob"}
HTTP 201

POST {{base}}/v1/groups/{{group}}/wishlist/items
Authorization: Bearer {{carol}}
{"title": "Wish of Carol"}
HTTP 201

POST {{base}}/v1/groups/{{group}}/wishlist/items
Authorization: Bearer {{dan}}
{"title": "Wish of Dan"}
HTTP 201

GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{bob}}
HTTP 409
[Asserts]
jsonpath "$.code" == "group_not_drawn"

POST {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{bob}}
HTTP 403

POST {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.state" == "drawn"
jsonpath "$.drawnAt" isIsoDate
body not contains "giftee"

POST {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{olive}}
HTTP 409
[Asserts]
jsonpath "$.code" == "group_not_open"

# Each member sees one other person and their wishlist, with nothing that identifies the items.
GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.isSecretName" == false
jsonpath "$.gifteeName" matches /^(Bob|Carol|Dan)$/
jsonpath "$.wishlist" count == 1
jsonpath "$.wishlist[0].title" matches /^Wish of (Bob|Carol|Dan)$/
jsonpath "$.wishlist[0].id" not exists
jsonpath "$.wishlist[0].createdAt" not exists
jsonpath "$.userId" not exists

GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.isSecretName" == false
jsonpath "$.gifteeName" matches /^(Olive|Carol|Dan)$/
jsonpath "$.wishlist" count == 1
jsonpath "$.wishlist[0].title" matches /^Wish of (Olive|Carol|Dan)$/
jsonpath "$.wishlist[0].id" not exists
jsonpath "$.wishlist[0].createdAt" not exists
jsonpath "$.userId" not exists

GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{carol}}
HTTP 200
[Asserts]
jsonpath "$.isSecretName" == false
jsonpath "$.gifteeName" matches /^(Olive|Bob|Dan)$/
jsonpath "$.wishlist" count == 1
jsonpath "$.wishlist[0].title" matches /^Wish of (Olive|Bob|Dan)$/
jsonpath "$.wishlist[0].id" not exists
jsonpath "$.wishlist[0].createdAt" not exists
jsonpath "$.userId" not exists

GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{dan}}
HTTP 200
[Asserts]
jsonpath "$.isSecretName" == false
jsonpath "$.gifteeName" matches /^(Olive|Bob|Carol)$/
jsonpath "$.wishlist" count == 1
jsonpath "$.wishlist[0].title" matches /^Wish of (Olive|Bob|Carol)$/
jsonpath "$.wishlist[0].id" not exists
jsonpath "$.wishlist[0].createdAt" not exists
jsonpath "$.userId" not exists

# Olive and Bob are excluded from each other.
GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.gifteeName" != "Bob"

GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.gifteeName" != "Olive"

# ======================================================================== After the draw
PUT {{base}}/v1/groups/{{group}}/exclusions
Authorization: Bearer {{olive}}
{"exclusions": []}
HTTP 409
[Asserts]
jsonpath "$.code" == "group_not_open"

# ======================================================================== Reset
DELETE {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{bob}}
HTTP 403

DELETE {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.state" == "open"
jsonpath "$.drawnAt" not exists

DELETE {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{olive}}
HTTP 409
[Asserts]
jsonpath "$.code" == "group_not_drawn"

GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{carol}}
HTTP 409

POST {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{olive}}
HTTP 200

# ======================================================================== Leaving
# Leaving a drawn group repairs the draw (requests.hurl covers the other outcomes). Here
# no valid draw is left: three people can only be drawn as one loop through everyone, and
# Olive and Bob are excluded from each other. So the group reopens.
DELETE {{base}}/v1/groups/{{group}}/members/{{dan_id}}
Authorization: Bearer {{dan}}
HTTP 204

GET {{base}}/v1/groups/{{group}}
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.state" == "open"
jsonpath "$.memberCount" == 3

GET {{base}}/v1/groups/{{group}}/assignment
Authorization: Bearer {{carol}}
HTTP 409

POST {{base}}/v1/groups/{{group}}/draw
Authorization: Bearer {{olive}}
HTTP 422
[Asserts]
jsonpath "$.code" == "draw_infeasible"

DELETE {{base}}/v1/groups/{{group}}
Authorization: Bearer {{olive}}
HTTP 204

# ======================================================================== Secret names
# Every member has a secret name (some generated), and the assignment shows only that.
POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "Secret draw {{run}}", "exchangeDate": "{{exchange_date}}", "secretNames": true}
HTTP 201
[Captures]
secret: jsonpath "$.id"
secret_code: jsonpath "$.inviteCode"
olive_secret: jsonpath "$.mySecretName"

POST {{base}}/v1/invites/{{secret_code}}/join
Authorization: Bearer {{bob}}
HTTP 200
[Captures]
bob_secret: jsonpath "$.mySecretName"

POST {{base}}/v1/invites/{{secret_code}}/join
Authorization: Bearer {{carol}}
HTTP 200
[Captures]
carol_secret: jsonpath "$.mySecretName"

POST {{base}}/v1/invites/{{secret_code}}/join
Authorization: Bearer {{dan}}
HTTP 200
[Captures]
dan_secret: jsonpath "$.mySecretName"

POST {{base}}/v1/groups/{{secret}}/draw
Authorization: Bearer {{olive}}
HTTP 200

GET {{base}}/v1/groups/{{secret}}/assignment
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.isSecretName" == true
# Generated names can contain a display name ("Dancing Penguin"), so the check is for
# the name as a JSON string.
jsonpath "$.gifteeName" matches /^[A-Z][a-z]+ [A-Z][a-z]+( [A-Z][a-z]+)?$/
jsonpath "$.gifteeName" != "{{olive_secret}}"
body not contains "\"Olive\""
body not contains "\"Bob\""
body not contains "\"Carol\""
body not contains "\"Dan\""
body not contains "{{olive_id}}"

GET {{base}}/v1/groups/{{secret}}/assignment
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.isSecretName" == true
# Generated names can contain a display name ("Dancing Penguin"), so the check is for
# the name as a JSON string.
jsonpath "$.gifteeName" matches /^[A-Z][a-z]+ [A-Z][a-z]+( [A-Z][a-z]+)?$/
jsonpath "$.gifteeName" != "{{bob_secret}}"
body not contains "\"Olive\""
body not contains "\"Bob\""
body not contains "\"Carol\""
body not contains "\"Dan\""
body not contains "{{olive_id}}"

GET {{base}}/v1/groups/{{secret}}/assignment
Authorization: Bearer {{carol}}
HTTP 200
[Asserts]
jsonpath "$.isSecretName" == true
# Generated names can contain a display name ("Dancing Penguin"), so the check is for
# the name as a JSON string.
jsonpath "$.gifteeName" matches /^[A-Z][a-z]+ [A-Z][a-z]+( [A-Z][a-z]+)?$/
jsonpath "$.gifteeName" != "{{carol_secret}}"
body not contains "\"Olive\""
body not contains "\"Bob\""
body not contains "\"Carol\""
body not contains "\"Dan\""
body not contains "{{olive_id}}"

GET {{base}}/v1/groups/{{secret}}/assignment
Authorization: Bearer {{dan}}
HTTP 200
[Asserts]
jsonpath "$.isSecretName" == true
# Generated names can contain a display name ("Dancing Penguin"), so the check is for
# the name as a JSON string.
jsonpath "$.gifteeName" matches /^[A-Z][a-z]+ [A-Z][a-z]+( [A-Z][a-z]+)?$/
jsonpath "$.gifteeName" != "{{dan_secret}}"
body not contains "\"Olive\""
body not contains "\"Bob\""
body not contains "\"Carol\""
body not contains "\"Dan\""
body not contains "{{olive_id}}"

DELETE {{base}}/v1/groups/{{secret}}
Authorization: Bearer {{olive}}
HTTP 204
