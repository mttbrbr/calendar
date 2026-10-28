# Isolated Baïkal laboratory

Run `docker compose -f infra/baikal/compose.yaml up --build -d --wait`.
The bundled official Baïkal 0.13.0 archive is verified against the SHA-256
published in its GitHub release metadata. PHP's base image is pinned by digest.

Endpoint: `http://127.0.0.1:8089/dav.php/`.
Username: `calendar-test`; password: `local-test-only` (public test credentials).
The second independent user is `second-device`, with the same test password.
Each has VEVENT-only, VTODO-only and mixed collections.

The HTTP exception in the Dart transport is restricted to explicit loopback
tests. Production connections require HTTPS. This service must not be exposed
on a public interface. Scheduling email is disabled.

Run `CALENDAR_BAIKAL_URL=http://127.0.0.1:8089/dav.php/ tool/check-baikal.sh`.
Tests use a dedicated resource name and remove only resources they create.
Stop with `docker compose -f infra/baikal/compose.yaml down`.
Reset **only this test database** with `docker compose -f infra/baikal/compose.yaml down -v`.
Never point the integration suite at a production server.
