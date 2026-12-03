#
#  web.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Security headers, the pages links open, and the app-link files (spec §8, §10). The sandbox
# has no apps configured, so the association files aren't served.

GET {{base}}/v1/health
HTTP 204
[Asserts]
header "Strict-Transport-Security" == "max-age=31536000"
header "X-Content-Type-Options" == "nosniff"
header "X-Frame-Options" == "DENY"
header "Referrer-Policy" == "no-referrer"
header "Content-Security-Policy" == "default-src 'none'; frame-ancestors 'none'"
header "Santa-Version" exists

GET {{base}}/v1/me
HTTP 401
[Asserts]
header "Strict-Transport-Security" exists
header "X-Frame-Options" == "DENY"

# The invite page shows the code as typed, and nothing about any group.
GET {{base}}/join/abcd%20efgh
HTTP 200
[Asserts]
header "Content-Type" contains "text/html"
header "Cache-Control" contains "no-store"
header "Content-Security-Policy" contains "style-src 'unsafe-inline'"
body contains "ABCD-EFGH"

GET {{base}}/join/%3Cscript%3E
HTTP 200
[Asserts]
body not contains "<script>"

GET {{base}}/.well-known/apple-app-site-association
HTTP 404

GET {{base}}/.well-known/assetlinks.json
HTTP 404
