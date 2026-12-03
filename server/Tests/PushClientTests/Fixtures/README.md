Test-only keys for the push client tests' fake servers: a P-256 key in the shape of an APNs
`.p8`, and a 2048-bit RSA key with a service account file in the shape Firebase gives. They
protect nothing. Regenerate with

    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out apns-test-key.p8
    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out fcm-test-key.pem

and put the RSA key into `fcm-service-account.json` as `private_key`.
