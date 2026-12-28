# Complete trixd broker integration plan

Status: planning. Full implementation is blocked on broker-side request-body secret injection. Scope: the complete client API, including Luna forwarding. The broker keeps configured secrets away from AI callers, not authorizes operations. Controller authorization remains separate.

## Baseline and limitations

The client adapter in `src/broker.lisp` calls `clustergeist-integrations:make-trixd-call`, but the referenced `clustergeist-integrations/trixd` system is not supplied. The existing operation table and `request-parts` already describe and validate requests. Configured profiles currently reject Luna forwarding, and safe-data checks reject credential-like request keys.

The broker was inspected at commit `8dfe1861666bbbd03bfbfb2f4295e45f195a5111`. Its v2 response filters use exact, case-sensitive root-to-field JSON paths, with `null` matching one collection level, and exact header names. `requireJson` is global or scoped to exact paths. The broker injects authentication headers, but does not currently inject arbitrary request-body secrets or detect secret values echoed in output. It replaces configured JSON values of any type with `[REDACTED BY CLUSTERGEIST BROKER]`. Its `filtered` flag also indicates removed headers.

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
- Remove the configured-profile Luna forwarding restriction and adjust credential checks so API requests are not blocked by client-side operation or field policy. Legitimate secret-bearing requests must use broker-side injection rather than exposing actual secrets in AI arguments.
- Preserve full operation scope, including writes. Broker filtering is not an operation-authorization policy. Preserve known upstream status and distinguish pre-dispatch failures from ambiguous write outcomes where possible. Never retry an ambiguous write automatically.

### Authentication mapping

The inspected local trixd issues user tokens from ini or local/PAM/LDAP credentials. Generic broker password login supports the two-field user login and retains the token, but does not verify the expected principal or establish node identity. Test `/auth/whoami` against the configured identity and authorization. Trixd node authentication separately requires a known Luna node and, when enforced, a matching TPM measurement, or otherwise an appropriate credential. The generic login cannot express that exchange. Determine whether node-scoped use is required and, if so, design broker-managed node authentication rather than exposing tokens. Luna's own TPM endpoint is a separate protocol and must not be assumed interchangeable.

For Luna, a verified non-root trixd user may be mapped to a person. The server can obtain that person's Luna token from its home/cache, a same-name Luna configuration or a configured delegate. If those paths are unavailable, explicit personal Luna sign-in is needed. Broker user login alone does not guarantee Luna access; test each profile with the intended identity and authorization, without silently substituting root. The existing client's broker path blocks the explicit sign-in exchange, so determine how to support it with broker-held credentials if required. Validate all of this against the pinned daemon version and a live controlled system.

## 3. Specify and implement broker-side request secrets

Broker-managed trixd login keeps the enrolled username and password and resulting token on the broker side. Other operations need different secrets in request bodies, including BMC and Redfish passwords and user password creation or changes.

This is a new broker requirement. Request a broker-side plan for provisioning and selecting secrets, injecting them into outbound bodies, failure handling and preventing disclosure in AI-facing arguments, responses and logs. For example, create a BMC configuration with a separately provisioned password the AI never sees. The representation and mechanism are to be designed in the broker project. Do not assume route/method/field authorization requirements. Consider destination and echo risks explicitly.

The broker team proposes named profile-scoped encrypted secrets and explicit JSON-pointer injection metadata, with pre-dispatch validation. This is a proposal, not an available protocol. An unrestricted caller can direct a secret into an upstream operation that echoes, stores or forwards it. Configured response filters cannot guarantee secrecy against that behavior. A hard non-disclosure guarantee against an adversarial caller requires upstream output and destination constraints, which conflict with unrestricted API behavior. Resolve that security/product tradeoff explicitly before claiming such a guarantee.

Hold full client integration until the broker capability is created. Then integrate its actual protocol and test representative secret-bearing writes end to end.

## 4. Broker definition and response protection

Ship a v2 trixd broker definition with the verified login configuration, response selectors and necessary header filters. Start with the candidate selectors above and revise them from the completed inventory.

Choose JSON coverage according to actual response shapes. Global `requireJson: true` rejects nonempty plaintext responses; exact-path coverage allows pass-through of uncovered paths. Do not block unknown responses, require projections or add a general allowlist. Preserve direct-daemon behavior apart from configured filtering.

Investigate known secret leaks in errors and free text and protect them where feasible without blocking arbitrary responses. Fixed selectors cannot guarantee protection from unconfigured fields, free text or plugin data. Document this limitation and maintain selectors as APIs change.

Preserve the broker's redacted values and payload, including unrelated fields. A marker changes a number, object or array into a string, so verify client compatibility. `filtered` can also mean header removal and is not a blanket partial-result or failure signal. Surface metadata separately only when useful and compatible.

The former Lode 8192-byte omission is being removed separately. A pipeline check found that Autolith itself truncates a 9000-character tool result at 8000 characters, producing invalid JSON. Track harness incident `37C4D3f` and verify the actual tool pipeline after resolution. Removing the Lode cap alone does not remove this downstream limit.

## 5. Verification and completion

- Unit-test operation conversion, path and query encoding, status handling and broker errors.
- Test the actual broker against a controlled HTTPS upstream with fixtures for known configured secret fields, nested collections, token issuance, errors and headers. Test both JSON and non-JSON pass-through.
- Exercise secret-bearing writes after body injection is available and verify AI-facing arguments and results contain references or sanitized values, never injected secrets.
- Exercise Luna forwarding, redacted payloads, header-only filtering, profile lock and renewal, and interrupted writes. Check mutation count when a write response is interrupted.
- Exercise the integration through actual Autolith Lode pipelines, in addition to library tests. Verify large responses are returned without the former 8192-byte Lode omission.
- Document enrollment, broker definition, secret provisioning and known response-filter limitations.

Completion requires supported operations to work through the broker and known secret inputs and outputs to have exercised protection paths. Configured filtering does not guarantee detection of unknown or unstructured secrets.
