#
#  devices.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Push devices: registering a session's token, and its going with the session (spec §9).
#
# Variables (e2e/run.sh): base, mailpit, mailpit_user, mailpit_password, run, exchange_date,
# later_date, yesterday (UTC), past_date (3 days ago). Every address includes {{run}}, so runs never collide.

# A device can be registered as soon as someone is signed in, before onboarding.
POST {{base}}/v1/auth/email/start
{"email": "devices-ann-{{run}}@example.com"}
HTTP 202

GET {{mailpit}}/api/v1/search
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
[Query]
query: to:devices-ann-{{run}}@example.com
HTTP 200
[Captures]
ann_message: jsonpath "$.messages[0].ID"

GET {{mailpit}}/api/v1/message/{{ann_message}}
[BasicAuth]
{{mailpit_user}}: {{mailpit_password}}
HTTP 200
[Captures]
ann_code: jsonpath "$.Text" regex /instead:\s+(\d{6})/
ann_link_token: jsonpath "$.Text" regex /auth\/email\?t=([A-Za-z0-9_-]+)/

POST {{base}}/v1/auth/email/verify
{"email": "devices-ann-{{run}}@example.com", "code": "{{ann_code}}"}
HTTP 200
[Captures]
access: jsonpath "$.tokens.accessToken"

PUT {{base}}/v1/devices
Authorization: Bearer {{access}}
{"platform": "ios", "token": "e2e-{{run}}-token", "appVersion": "1.0"}
HTTP 204

# Registering again replaces this session's token.
PUT {{base}}/v1/devices
Authorization: Bearer {{access}}
{"platform": "android", "token": "e2e-{{run}}-token-2"}
HTTP 204

PUT {{base}}/v1/devices
Authorization: Bearer {{access}}
{"platform": "ios", "token": "", "appVersion": "999999999999999999999999999999999"}
HTTP 400
[Asserts]
jsonpath "$.errors[?(@.field=='token')].field" == "token"
jsonpath "$.errors[?(@.field=='appVersion')].field" == "appVersion"

PUT {{base}}/v1/devices
Authorization: Bearer {{access}}
{"platform": "windows", "token": "x"}
HTTP 400

PUT {{base}}/v1/devices
{"platform": "ios", "token": "x"}
HTTP 401

# Logging out ends the session, and the token with it; the access token stops working.
POST {{base}}/v1/auth/logout
Authorization: Bearer {{access}}
HTTP 204

PUT {{base}}/v1/devices
Authorization: Bearer {{access}}
{"platform": "ios", "token": "e2e-{{run}}-token"}
HTTP 401
