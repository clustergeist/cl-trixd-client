# Challenger review: trixd broker integration

**Verdict: revise before implementation.** Keep full API coverage and controller-side authorization. The main gap is the definition of success: a request can complete while its response is unsafe to disclose, and a valid JSON response can contain secrets even when no filter matches. The plan needs separate contracts for execution and disclosure.

Reviewed [the plan](trixd-broker-integration-plan.md) at `8fdaf63` against the client, Lode and local trixd sources. Broker behavior below refers to the plan's pinned `60b2b7c` review, not a fresh checkout. Local trixd `1.0.1793702638` is evidence for test cases, not proof of behavior on the pinned `1.0.1795686929`. This is a static review, not a live integration test.

## Blockers

### 1. JSON parsing is not a disclosure policy (plan §§1, 4, 5)

A new plugin field or a changed response envelope can contain valid JSON, match none of the seven selectors and produce `filtered=false`. Global `requireJson` does not detect that change. The four Luna operations accept a dynamic `rest` path (`src/api.lisp:125-131`). The local proxy returns upstream content, status and non-hop-by-hop headers (`upstream/trixd/trixd/plugins/luna/backend.py:97-102`). Testing the known fields alone cannot establish coverage for this open set.

**Required decision:** define which response shapes can be disclosed, including errors and headers. For unknown shapes, unreviewed plugins and opaque output, return safe status and an explicit withheld-body indication at the broker boundary. Provide a reviewed projection or upstream sanitization for each route that needs useful data. Count a withheld result as a coverage gap where the operation requires that data. Do not substitute a client-side scrub after delivery.

**Acceptance:** exercise a changed envelope, an unexpected field, a new plugin, plaintext, an error containing a synthetic secret and a sensitive header. Inspect the broker socket reply as well as the final tool output. Verify that known safe fields survive.

### 2. A secret reference needs a destination contract (plan §§2-3)

`request-parts` validates the forwarding envelope and encodes the body, but the four forwarding definitions declare no Luna body schema (`src/operations.lisp:123-143`). A syntactically valid reference therefore says nothing about whether its destination is a credential field. Validation in the adapter cannot establish this for a broker that receives HTTP requests independently.

**Required decision for the broker spec:** bind each provisioned reference to a profile, trusted destination, method, route and typed field location. Derive the match from the actual request. Define handling for nested collections, ambiguous or duplicate fields, conflicting literals, unavailable references and rotation. Resolve before sending, fail before dispatch on mismatch, and keep resolved values out of diagnostics. This governs where secret bytes may go, not which operations a user may perform.

**Acceptance:** verify correct substitution at a controlled upstream and zero upstream calls for wrong-profile, wrong-field, expired and ambiguous references. Check both successful and failed calls for disclosure, including logs. Require explicit support for the new broker contract before sending references. A v2 response-filter definition alone is insufficient.

### 3. Authentication coverage is underspecified (plan §§2-3, 5)

The 83 generated endpoints include `auth-token`, `auth-node` and a node operation (`src/api.lisp:7-14,160`). Broker clients exclude both login operations (`src/client.lisp:35-43`). They also reject forwarded `rest=token` before calling the adapter (`src/client.lisp:200-206`). Local trixd handles a person's Luna sign-in separately from ordinary forwarding (`plugins/luna/backend.py:85-96`, `persons.py:64-65` under `upstream/trixd/trixd/`). A trixd user login does not by itself demonstrate a working node or personal Luna session.

**Required decision:** map each login to a broker or upstream lifecycle action, identify who holds and renews each credential, and document how the node operation and personal Luna calls obtain the right identity. Keep token issuance internal. Verify these flows on the matching daemon, including expiry, lock and profile changes. Count lifecycle coverage separately from AI-callable operations.

## High-priority corrections

### 4. Restrict the forwarding change to broker mode (plan §2)

`parse-profile` rejects forwarding for both authentication modes (`src/profiles.lisp:75-85`). Removing the check outright also enables native forwarding without broker protection. `safe-data` runs in configured dispatch and again before the callback (`src/native.lisp:67-78`, `src/client.lisp:200-208`). A reference under `password` fails before the adapter sees it. On output the same function silently omits the entire `secrets` subtree, including nonsecret metadata (`src/core.lisp:87-102`).

**Correction:** keep the native boundary explicit. Define a broker-only reference representation accepted at both validation points. Test metadata preservation on a filtered Luna secret record and literal rejection in configured and direct broker calls. Include configured Lode activation with the real adapter, selection ticket and generation, not just legacy registration (`lode/tools.lisp:35-45,92-115,143`).

### 5. Partial results need metadata independent of the payload (plan §§4-5)

The callback currently supplies one consumed result. `check-result` validates or projects it, and audit reads an upstream `partial` property (`src/client.lisp:162-214`). A forwarded string or array has no such property. The Lode replaces results over 8192 bytes with only `omitted_bytes` (`lode/tools.lisp:117-126`). The adapter suite maps both filtered responses and unsafe responses to `:broker-filtered` (`tests/broker.lisp:34-35`). These paths cannot reliably communicate the proposed distinction.

**Correction:** carry broker metadata separately through validation, audit and Lode serialization. Distinguish upstream partial data, broker filtering, withheld output and size omission. Do not infer body loss from a flag that can also mean header removal. For consumers requiring complete documents, require positive evidence of completeness. Test header-only filtering, redacted arrays, an upstream `partial` key, oversized results and unsafe responses.

### 6. Preserve write outcomes after response failures (plan §§2, 4, 5)

The no-replay rule is necessary but insufficient. A write may succeed before filtering, decoding or audit fails. The adapter catches generic errors as transport failures (`src/broker.lisp:17-28`), and the client audits after response processing (`src/client.lisp:204-222`). A generic error can lead the caller to repeat a completed operation.

**Correction:** distinguish known pre-dispatch rejection, unknown completion and confirmed status with unavailable output. Preserve a known HTTP status when safe. Verify the upstream mutation count and caller-visible outcome for connection loss, rejected output and audit failure. Include renewal during a write. Never infer non-execution solely from a missing response.

## Coverage and release evidence

Create a versioned matrix from `src/api.lisp` and the matching daemon, with one row per operation plus concrete forwarded route families. Record identity, method, request representation, secret bindings, success and error formats, disclosure rule and fixture. Reconcile the matrix on daemon or plugin changes. Four forwarding rows cannot account for the Luna surface.

Check representational gaps before promising parity. The local proxy explicitly preserves repeated query keys and raw body bytes (`backend.py:79-88`), whereas the client uses a hash table for queries and JSON-encodes bodies (`src/operations.lisp:124-142`). Determine which supported routes actually need other representations. Test those routes or document the narrower client contract. Also test a nonempty text response through the bridge: direct transport decodes non-204 bodies as JSON (`src/client.lisp:98-110`). Share status handling without assuming identical decoding.

Close the review with evidence from the matching daemon, the real broker and configured Autolith Lode. For each fixture, compare what the upstream received, what left the broker, and what appeared in tool results and audit. Use synthetic markers and report only pass/fail and safe metadata. Treat missing coverage as unresolved, not as an authorization restriction.
