# Locality metadata

`localityVerified` is a **client-side routing-eligibility signal only**.
It is never authoritative anti-geospoofing: a modified client can spoof
coordinates, accuracy, timestamps, mock flags and this boolean. Firestore
rules only reject internally contradictory or malformed claims
(verified requires `gps-reverse-geocode` source, coordinates,
accuracy <= 100 m, capture timestamp, `gpsMocked == false`, no GPS flags).
Officers must treat locality as citizen-claimed unless independently checked.
