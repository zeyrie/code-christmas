#
#  auth.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Magic-link sign-in, onboarding, refresh rotation and reuse, logout (spec §3.2, §4.1, §4.4).
#
# Variables (e2e/run.sh): base, mailpit, mailpit_user, mailpit_password, run, exchange_date,
# later_date, yesterday (UTC), past_date (3 days ago). Every address includes {{run}}, so runs never collide.

# ======================================================================== Health
GET {{base}}/v1/health
HTTP 204

# ======================================================================== Starting a sign-in
# A malformed address is refused, as a problem document listing the field.
POST {{base}}/v1/auth/email/start
{"email": "not an address"}
HTTP 400
[Asserts]
header "Content-Type" contains "application/problem+json"
jsonpath "$.code" == "validation_failed"
jsonpath "$.status" == 400
jsonpath "$.errors[?(@.field=='email')].field" == "email"

# Addresses are trimmed and lowercased: the email goes to the normalized address.
POST {{base}}/v1/auth/email/start
{"email": "  AUTH-Ann-{{run}}@Example.COM "}
HTTP 202
[Asserts]
bytes count == 0

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:auth-ann-{{run}}@example.com
HTTP 200
[Captures]
first_message: jsonpath "$.messages[0].ID"

GET {{mailpit}}/api/v1/message/{{first_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Captures]
first_code: jsonpath "$.Text" regex /instead:\s+(\d{6})/
first_link_token: jsonpath "$.Text" regex /auth\/email\?t=([A-Za-z0-9_-]+)/

# The email links to the public landing page, and carries a 6-digit code.
GET {{mailpit}}/api/v1/message/{{first_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Asserts]
jsonpath "$.Subject" == "Your Secret Santa sign-in link"
jsonpath "$.To[0].Address" == "auth-ann-{{run}}@example.com"
jsonpath "$.Text" contains "{{base}}/auth/email?t="

# ======================================================================== Redeeming
# A wrong code is refused.
POST {{base}}/v1/auth/email/verify
{"email": "auth-ann-{{run}}@example.com", "code": "000000"}
HTTP 401
[Asserts]
jsonpath "$.code" == "unauthenticated"

# Starting again makes only the newest email work (spec §4.4 step 2).
POST {{base}}/v1/auth/email/start
{"email": "auth-ann-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:auth-ann-{{run}}@example.com
HTTP 200
[Captures]
second_message: jsonpath "$.messages[0].ID"

GET {{mailpit}}/api/v1/message/{{second_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Captures]
second_code: jsonpath "$.Text" regex /instead:\s+(\d{6})/
second_link_token: jsonpath "$.Text" regex /auth\/email\?t=([A-Za-z0-9_-]+)/

POST {{base}}/v1/auth/email/verify
{"email": "auth-ann-{{run}}@example.com", "code": "{{first_code}}"}
HTTP 401
[Asserts]
jsonpath "$.code" == "unauthenticated"

# Opening the link in a browser shows a page and never uses the token (spec §4.4 step 5).
GET {{base}}/auth/email?t={{second_link_token}}
HTTP 200
[Asserts]
header "Content-Type" contains "text/html"
header "Cache-Control" contains "no-store"
header "Referrer-Policy" == "no-referrer"
header "Content-Security-Policy" contains "default-src 'none'"
body not contains "{{second_link_token}}"

# The link's token signs in: a new user, still to onboard.
POST {{base}}/v1/auth/email/verify
{"token": "{{second_link_token}}"}
HTTP 200
[Asserts]
jsonpath "$.tokens.accessToken" exists
jsonpath "$.tokens.refreshToken" exists
jsonpath "$.tokens.accessTokenExpiresIn" == 900
jsonpath "$.user.needsOnboarding" == true
jsonpath "$.user.email" == "auth-ann-{{run}}@example.com"
jsonpath "$.user.providers" count == 1
jsonpath "$.user.providers[0]" == "email"
jsonpath "$.user.displayName" not exists
[Captures]
access: jsonpath "$.tokens.accessToken"
refresh: jsonpath "$.tokens.refreshToken"
ann_id: jsonpath "$.user.id"
terms: jsonpath "$.user.currentTermsVersion"

# The token and the code of that email are now both used up.
POST {{base}}/v1/auth/email/verify
{"token": "{{second_link_token}}"}
HTTP 401

POST {{base}}/v1/auth/email/verify
{"email": "auth-ann-{{run}}@example.com", "code": "{{second_code}}"}
HTTP 401

# ======================================================================== Onboarding
GET {{base}}/v1/me
Authorization: Bearer {{access}}
HTTP 200
[Asserts]
jsonpath "$.id" == "{{ann_id}}"
jsonpath "$.needsOnboarding" == true

# Group endpoints wait for onboarding.
GET {{base}}/v1/groups
Authorization: Bearer {{access}}
HTTP 403
[Asserts]
jsonpath "$.code" == "onboarding_required"

# All-or-nothing validation: both bad fields are listed and nothing is saved.
PATCH {{base}}/v1/me
Authorization: Bearer {{access}}
{"displayName": "   ", "acceptedTermsVersion": 999999}
HTTP 400
[Asserts]
jsonpath "$.code" == "validation_failed"
jsonpath "$.errors[?(@.field=='displayName')].field" == "displayName"
jsonpath "$.errors[?(@.field=='acceptedTermsVersion')].field" == "acceptedTermsVersion"

GET {{base}}/v1/me
Authorization: Bearer {{access}}
HTTP 200
[Asserts]
jsonpath "$.displayName" not exists

PATCH {{base}}/v1/me
Authorization: Bearer {{access}}
{"displayName": "  Ann Auth  ", "acceptedTermsVersion": {{terms}}}
HTTP 200
[Asserts]
jsonpath "$.displayName" == "Ann Auth"
jsonpath "$.acceptedTermsVersion" == {{terms}}
jsonpath "$.needsOnboarding" == false

GET {{base}}/v1/groups
Authorization: Bearer {{access}}
HTTP 200
[Asserts]
jsonpath "$.groups" count == 0

# ======================================================================== Signing in again
# The same address signs in to the same user, already onboarded.
POST {{base}}/v1/auth/email/start
{"email": "auth-ann-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:auth-ann-{{run}}@example.com
HTTP 200
[Captures]
third_message: jsonpath "$.messages[0].ID"

GET {{mailpit}}/api/v1/message/{{third_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Captures]
third_code: jsonpath "$.Text" regex /instead:\s+(\d{6})/
third_link_token: jsonpath "$.Text" regex /auth\/email\?t=([A-Za-z0-9_-]+)/

POST {{base}}/v1/auth/email/verify
{"email": "auth-ann-{{run}}@example.com", "code": "{{third_code}}"}
HTTP 200
[Asserts]
jsonpath "$.user.id" == "{{ann_id}}"
jsonpath "$.user.needsOnboarding" == false
[Captures]
other_access: jsonpath "$.tokens.accessToken"
other_refresh: jsonpath "$.tokens.refreshToken"

# ======================================================================== Refresh rotation
POST {{base}}/v1/auth/refresh
{"refreshToken": "{{refresh}}"}
HTTP 200
[Asserts]
jsonpath "$.refreshToken" != "{{refresh}}"
jsonpath "$.accessTokenExpiresIn" == 900
[Captures]
access2: jsonpath "$.accessToken"
refresh2: jsonpath "$.refreshToken"

GET {{base}}/v1/me
Authorization: Bearer {{access2}}
HTTP 200

# Using the rotated-out token again is reuse: the whole session is revoked (spec §4.1).
POST {{base}}/v1/auth/refresh
{"refreshToken": "{{refresh}}"}
HTTP 401
[Asserts]
jsonpath "$.code" == "unauthenticated"

# ... at once, for its access tokens and its newest refresh token too.
GET {{base}}/v1/me
Authorization: Bearer {{access2}}
HTTP 401
[Asserts]
jsonpath "$.code" == "unauthenticated"

POST {{base}}/v1/auth/refresh
{"refreshToken": "{{refresh2}}"}
HTTP 401

# The other session, on another device, is untouched.
GET {{base}}/v1/me
Authorization: Bearer {{other_access}}
HTTP 200

# ======================================================================== Logout
POST {{base}}/v1/auth/logout
Authorization: Bearer {{other_access}}
HTTP 204

GET {{base}}/v1/me
Authorization: Bearer {{other_access}}
HTTP 401

POST {{base}}/v1/auth/refresh
{"refreshToken": "{{other_refresh}}"}
HTTP 401

POST {{base}}/v1/auth/logout
HTTP 401
[Asserts]
jsonpath "$.code" == "unauthenticated"

# ======================================================================== Credentials
GET {{base}}/v1/me
HTTP 401
[Asserts]
header "Content-Type" contains "application/problem+json"
jsonpath "$.code" == "unauthenticated"

GET {{base}}/v1/me
Authorization: Bearer not-a-token
HTTP 401
[Asserts]
jsonpath "$.code" == "unauthenticated"

GET {{base}}/v1/me
Authorization: Basic YW5uOnBhc3N3b3Jk
HTTP 401

POST {{base}}/v1/auth/refresh
{"refreshToken": "never-issued"}
HTTP 401

# ======================================================================== Providers
# Apple and Google aren't configured on the sandbox (spec §4.3.1).
POST {{base}}/v1/auth/google
{"idToken": "x"}
HTTP 501
[Asserts]
jsonpath "$.code" == "not_implemented"

POST {{base}}/v1/auth/apple
{"identityToken": "x", "authorizationCode": "y", "nonce": "z"}
HTTP 501
[Asserts]
jsonpath "$.code" == "not_implemented"
