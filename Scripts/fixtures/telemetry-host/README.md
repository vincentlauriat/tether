Fixture tree for the outbound-host check of `Scripts/check-telemetry.sh --sources` (AD-19). `Beacon.swift`
names `metrics.example.com` and an interpolated host; both must fail the gate. The test file and the loopback
URL in `Apps/` must not.
