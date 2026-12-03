#
#  proxy.hurl
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Behind the reverse proxy, a client can't pick its own address with X-Forwarded-For to dodge
# the per-client sign-in limit (spec §4.4 step 6).
#
# Runs against {{proxy_base}}: the same server with a per-client limit of 3 and its own database,
# so the other files' sign-ins don't count. Rerunnable within the hour: it first sends starts until
# this client is limited, whatever earlier runs left.

# This client reaches its limit (each start uses a new address, so only the client limit applies).
POST {{proxy_base}}/v1/auth/email/start
X-Forwarded-For: 203.0.113.10
[Options]
retry: 5
retry-interval: 0
{"email": "proxy-{{run}}-{{newUuid}}@example.com"}
HTTP 429
[Asserts]
jsonpath "$.code" == "rate_limited"

# A forged address doesn't make it someone else...
POST {{proxy_base}}/v1/auth/email/start
X-Forwarded-For: 198.51.100.77
{"email": "proxy-{{run}}-forged@example.com"}
HTTP 429

# ... nor does a forged chain of them, or a private address that looks like the proxy's own network.
POST {{proxy_base}}/v1/auth/email/start
X-Forwarded-For: 192.0.2.1, 198.51.100.78
{"email": "proxy-{{run}}-chain@example.com"}
HTTP 429

POST {{proxy_base}}/v1/auth/email/start
X-Forwarded-For: 10.0.0.99
{"email": "proxy-{{run}}-private@example.com"}
HTTP 429
