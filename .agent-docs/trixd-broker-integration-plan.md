# Complete trixd broker integration plan

Status: agreed plan, not implemented. Scope: the complete client API, including Luna forwarding. The broker's purpose is to keep secrets away from AI callers, not to authorize operations. Controller authorization remains separate.

## Baseline and limitations

The client adapter in `src/broker.lisp` calls `clustergeist-integrations:make-trixd-call`, but the referenced `clustergeist-integrations/trixd` system is not supplied. The existing operation table and `request-parts` already describe and validate requests. Configured profiles currently reject Luna forwarding, and safe-data checks reject credential-like request keys.

The broker review used commit `60b2b7ccb49961659a92b03a77c5c8e9b150bf72`. Its v2 response filters use exact, case-sensitive root-to-field JSON paths, with `null` matching one collection level, and exact header names. `requireJson` is global or scoped to exact paths. The broker injects authentication headers, but does not currently inject arbitrary request-body secrets or detect secret values echoed in output. Its `filtered` flag means a header or field was removed.

The local trixd source identifies itself as `1.0.1793702638`, while the client pins `1.0.1795686929`. Luna findings were checked against `f583cc10510a95a9a1f7153eb0b2a7f44441504a`. No live broker/controller tests were performed. Verify against the matching daemon version before treating the inventory as complete.

## 1. Complete the secret inventory

Trace all client operations and their trixd and Luna request and response shapes, including forwarded calls, response headers, errors and authentication. Record each secret's producer or consumer, location, data format and required protection. Inspect directory/LDAP output, replication declaration bodies, task and audit payloads, installed Luna plugins and every credential-accepting request body. Include free-form and non-JSON output.

Known response filter candidates, not a complete definition:

| Data | Exact JSON selector |
| --- | --- |
| trixd or Luna token | `["token"]` |
| Luna BMC password | `["config", "bmcsetup", null, "password"]` |
| Luna Redfish account password | `["config", "redfishsetup", null, "accounts", null, "password"]` |
| Luna node secret content | `["config", "secrets", "node", null, null, "content"]` |
| Luna group secret content | `["config", "secrets", "group", null, null, "content"]` |
| Luna cluster secret content | `["config", "secrets", "cluster", null, "content"]` |
| trixd replication principal password digest | `["documents", null, "password_digest"]` |

Luna secret endpoints can return decrypted content. Authentication debug errors can embed a submitted password in `message`. Plaintext boot and switch command output, plugin exports and replication declarations may contain arbitrary data. Fixed selectors alone do not establish complete protection.

Reference source: `upstream/trixd/trixd/core/replication/tables.py`, [Luna secret handling](https://github.com/clustervision/luna2-daemon/blob/f583cc10510a95a9a1f7153eb0b2a7f44441504a/daemon/base/secret.py), and [Luna Redfish setup](https://github.com/clustervision/luna2-daemon/blob/f583cc10510a95a9a1f7153eb0b2a7f44441504a/daemon/base/redfishsetup.py).

## 2. Implement the client bridge

- Replace the missing integration dependency with a direct `clustergeist-broker` dependency. Implement the broker callback in `src/broker.lisp` using the operation table and `request-parts` rather than duplicating endpoint metadata or validation.
- Support encoded paths and queries, JSON bodies, forwarded operations, 204 responses, broker errors and locked profiles. Share HTTP status handling with direct transport where practical.
- Make the socket path configurable and support peer verification. Preserve no-replay behavior after ambiguous write failures.
- Remove the configured-profile Luna forwarding restriction. Review credential checks rather than simply deleting them: legitimate credential-bearing operations must work without exposing actual secrets in AI arguments.
- Preserve full operation scope, including writes. Broker filtering is not an operation-authorization policy.

## 3. Specify and implement broker-side request secrets

Keep this capability in the broker specification. Broker-managed trixd login already keeps the enrolled username and password and resulting token on the broker side. Other operations need different secrets in request bodies, including BMC and Redfish passwords and user password creation or changes.

Design an operator-controlled secret-reference and body-injection mechanism, or an equivalent broker-side mechanism. The AI supplies references and nonsecret arguments, while the broker resolves and injects values into the verified request shapes. Specify provisioning, reference representation and validation, supported locations, lifecycle and error behavior, and ensure secrets do not enter tool arguments, results, logs or error messages. Cover all secret-bearing request shapes found in the inventory. This requires broker work as well as client integration unless an existing broker facility is verified during implementation.

## 4. Broker definition and response protection

Ship a v2 trixd broker definition with the verified login configuration, response selectors and necessary header filters. Start with the candidate selectors above and revise them from the completed inventory.

Choose JSON coverage based on actual response shapes. Global `requireJson: true` covers dynamically named routes but rejects nonempty plaintext responses. Exact-path coverage permits text, but uncovered and dynamically named paths can pass unfiltered. Resolve that tradeoff explicitly for every supported route and format.

Implement and test broker-side or upstream sanitization for secrets embedded in errors, free text and arbitrary plugin or replication data. Preserve useful output where possible. Do not claim complete protection for any response format that can still return uninspected secrets.

Expose the broker `filtered` signal as partial data when the operation can safely use the result. Do not silently present a redacted replication document or secret record as complete, and avoid a blanket failure for every removed header or field when sanitized results are usable.

## 5. Verification and completion

- Unit-test operation conversion, path and query encoding, status handling, bounds and broker errors.
- Test the actual broker against a controlled HTTPS upstream with fixtures for every inventoried secret shape, nested collections, token issuance, errors and headers.
- Exercise secret-bearing writes and verify AI-facing arguments and results contain references or sanitized values, never injected secrets.
- Exercise Luna forwarding, partial results, non-JSON responses, profile lock and renewal, and interrupted writes.
- Exercise the integration through actual Autolith Lode pipelines, in addition to library tests.
- Document enrollment, broker definition, secret provisioning and any unresolved behavior.

Completion requires all supported operations to work through the broker, with an exercised protection path for every known secret input and output. Resolve response formats that cannot be safely inspected explicitly rather than claiming JSON selectors are comprehensive.
