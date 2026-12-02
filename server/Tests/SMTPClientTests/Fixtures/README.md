A self-signed certificate for `localhost` and its key, valid for 100 years, used only by the
SMTP client tests' fake server. Not a secret: it protects nothing. Regenerate with

    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
      -keyout test-key.pem -out test-cert.pem -days 36500 -subj "/CN=localhost" \
      -addext "subjectAltName=DNS:localhost" -addext "basicConstraints=critical,CA:FALSE" \
      -addext "extendedKeyUsage=serverAuth"
