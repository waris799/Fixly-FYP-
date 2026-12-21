# Locality rules tests
```sh
java -jar cloud-firestore-emulator-v1.19.8.jar --host ::1 --port 18085 --project_id fixly-locality-test
NO_PROXY=localhost FIRESTORE_EMULATOR_HOST=localhost:18085 npm test
```
Expected: `RESULT: 15 passed, 0 failed, 15 total`.
Covers locality metadata allowlist/consistency; full matrix on phase2-security-rules.
