#
#  wishlists.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Own wishlists: add, replace, delete, limits, visibility, and reminders (spec §5.3).
#
# Variables (e2e/run.sh): base, mailpit, mailpit_user, mailpit_password, run, exchange_date,
# later_date, yesterday (UTC), past_date (3 days ago). Every address includes {{run}}, so runs never collide.

# ---- Olive signs in: start, read the code in the test mailbox, redeem it, onboard
POST {{base}}/v1/auth/email/start
{"email": "wish-olive-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:wish-olive-{{run}}@example.com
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
{"email": "wish-olive-{{run}}@example.com", "code": "{{olive_code}}"}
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
{"email": "wish-bob-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:wish-bob-{{run}}@example.com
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
{"email": "wish-bob-{{run}}@example.com", "code": "{{bob_code}}"}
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


POST {{base}}/v1/groups
Authorization: Bearer {{olive}}
{"name": "Wishes {{run}}", "exchangeDate": "{{exchange_date}}", "secretNames": false}
HTTP 201
[Captures]
group: jsonpath "$.id"
code: jsonpath "$.inviteCode"

POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{bob}}
HTTP 200

# ======================================================================== An empty wishlist
GET {{base}}/v1/groups/{{group}}/wishlist
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.userId" == "{{bob_id}}"
jsonpath "$.items" count == 0

# ======================================================================== Adding
# Every bad field at once: a blank title, a link that isn't http(s), a long note.
POST {{base}}/v1/groups/{{group}}/wishlist/items
Authorization: Bearer {{bob}}
{"title": "  ", "url": "ftp://example.com/gift", "note": "nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn"}
HTTP 400
[Asserts]
jsonpath "$.code" == "validation_failed"
jsonpath "$.errors[?(@.field=='title')].field" == "title"
jsonpath "$.errors[?(@.field=='url')].field" == "url"
jsonpath "$.errors[?(@.field=='note')].field" == "note"

POST {{base}}/v1/groups/{{group}}/wishlist/items
Authorization: Bearer {{bob}}
{"title": "Socks", "url": "javascript:alert(1)"}
HTTP 400
[Asserts]
jsonpath "$.errors[?(@.field=='url')].field" == "url"

POST {{base}}/v1/groups/{{group}}/wishlist/items
Authorization: Bearer {{bob}}
{"title": "  Warm socks ", "url": "https://example.com/socks", "note": "Size 42"}
HTTP 201
[Asserts]
jsonpath "$.title" == "Warm socks"
jsonpath "$.url" == "https://example.com/socks"
jsonpath "$.note" == "Size 42"
jsonpath "$.createdAt" isIsoDate
jsonpath "$.updatedAt" isIsoDate
[Captures]
socks: jsonpath "$.id"

POST {{base}}/v1/groups/{{group}}/wishlist/items
Authorization: Bearer {{bob}}
{"title": "A book"}
HTTP 201
[Asserts]
jsonpath "$.url" not exists
jsonpath "$.note" not exists
[Captures]
book: jsonpath "$.id"

# Listed in the order added.
GET {{base}}/v1/groups/{{group}}/wishlist
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.items" count == 2
jsonpath "$.items[0].id" == "{{socks}}"
jsonpath "$.items[1].id" == "{{book}}"

# The member list shows who has one, yes or no.
GET {{base}}/v1/groups/{{group}}/members
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.members[?(@.displayName=='Bob')].hasWishlist" == true
jsonpath "$.members[?(@.displayName=='Olive')].hasWishlist" == false
body not contains "Warm socks"

# ======================================================================== Only my own
# The organizer has no special access: GET is always the caller's own list...
GET {{base}}/v1/groups/{{group}}/wishlist
Authorization: Bearer {{olive}}
HTTP 200
[Asserts]
jsonpath "$.userId" == "{{olive_id}}"
jsonpath "$.items" count == 0

# ... and someone else's item isn't found.
PUT {{base}}/v1/groups/{{group}}/wishlist/items/{{socks}}
Authorization: Bearer {{olive}}
{"title": "Coal"}
HTTP 404

DELETE {{base}}/v1/groups/{{group}}/wishlist/items/{{socks}}
Authorization: Bearer {{olive}}
HTTP 404

# ======================================================================== Replacing and deleting
# A full replacement: leaving out url and note clears them.
PUT {{base}}/v1/groups/{{group}}/wishlist/items/{{socks}}
Authorization: Bearer {{bob}}
{"title": "Wool socks"}
HTTP 200
[Asserts]
jsonpath "$.id" == "{{socks}}"
jsonpath "$.title" == "Wool socks"
jsonpath "$.url" not exists
jsonpath "$.note" not exists

DELETE {{base}}/v1/groups/{{group}}/wishlist/items/{{book}}
Authorization: Bearer {{bob}}
HTTP 204

DELETE {{base}}/v1/groups/{{group}}/wishlist/items/{{book}}
Authorization: Bearer {{bob}}
HTTP 404

GET {{base}}/v1/groups/{{group}}/wishlist
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.items" count == 1
jsonpath "$.items[0].title" == "Wool socks"

# ======================================================================== 50 items at most
# Bob has 1; 49 more fill the list, and the 51st is refused.
POST {{base}}/v1/groups/{{group}}/wishlist/items
Authorization: Bearer {{bob}}
[Options]
repeat: 49
{"title": "Filler"}
HTTP 201

POST {{base}}/v1/groups/{{group}}/wishlist/items
Authorization: Bearer {{bob}}
{"title": "One too many"}
HTTP 409
[Asserts]
jsonpath "$.code" == "wishlist_full"

GET {{base}}/v1/groups/{{group}}/wishlist
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.items" count == 50

# ======================================================================== Reminders
POST {{base}}/v1/groups/{{group}}/wishlist-reminders
Authorization: Bearer {{bob}}
HTTP 403

# They reveal nothing, not even how many, and go out at most once a day.
POST {{base}}/v1/groups/{{group}}/wishlist-reminders
Authorization: Bearer {{olive}}
HTTP 202
[Asserts]
bytes count == 0

POST {{base}}/v1/groups/{{group}}/wishlist-reminders
Authorization: Bearer {{olive}}
HTTP 429
[Asserts]
jsonpath "$.code" == "rate_limited"
header "Retry-After" toInt > 86000

# ======================================================================== Leaving deletes it
DELETE {{base}}/v1/groups/{{group}}/members/{{bob_id}}
Authorization: Bearer {{bob}}
HTTP 204

POST {{base}}/v1/invites/{{code}}/join
Authorization: Bearer {{bob}}
HTTP 200

GET {{base}}/v1/groups/{{group}}/wishlist
Authorization: Bearer {{bob}}
HTTP 200
[Asserts]
jsonpath "$.items" count == 0

DELETE {{base}}/v1/groups/{{group}}
Authorization: Bearer {{olive}}
HTTP 204
