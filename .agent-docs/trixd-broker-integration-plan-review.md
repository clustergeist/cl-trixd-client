# Challenger review: trixd broker integration

Updated after clarification of the broker's role. The broker injects credentials and applies client-author-configured filters to known secret-bearing response fields. Otherwise, requests and responses should behave as if sent directly to the daemon. The broker is not an operation-authorization layer.

**Verdict:** Challenges 1 and 2 overstated the required protections. Challenges 3, 4 and 6 identify real integration work, with qualifications below. Challenge 5 needs revision because the broker now replaces values rather than removing fields. The 8192-byte Lode cap is a separate parity issue.

Evidence: [integration plan](trixd-broker-integration-plan.md), client and Lode source, local trixd source, and broker commit [`8dfe186`](https://github.com/clustergeist/clustergeist-broker/commit/8dfe1861666bbbd03bfbfb2f4295e45f195a5111). The broker was inspected statically, not tested live. The local trixd source is `1.0.1793702638`; the client pins `1.0.1795686929`. Verify daemon-specific findings against the matching version.

## 1. Unknown response shapes

**Verdict: reject the proposed unknown-shape withholding policy.** The broker should return responses as the daemon does, apart from configured secret filtering. It should not require reviewed projections, reject unknown plugins or withhold arbitrary responses solely because their format is unfamiliar. That was beyond the requested behavior.

The underlying observation remains important: `requireJson` only establishes JSON parsing for covered paths. It does not detect secrets in fields that the client author did not configure, free-form text or plugin-defined payloads. The local Luna proxy forwards response bodies and non-hop-by-hop headers (`upstream/trixd/trixd/plugins/luna/backend.py:97-102`). A changed upstream schema or a newly installed plugin may introduce a secret the existing selectors do not cover. Configured filtering is not a proof that *all possible* secrets have been removed. Record these limitations and maintain the inventory and filters as APIs change. Do not add unknown-response blocking as a substitute.

**Plan impact:** revise §4's broad sanitization and §5's completion language to reflect the actual contract. Test every known configured secret field, headers where relevant, and ordinary JSON and non-JSON pass-through. Investigate known free-text or error leaks explicitly, but do not impose a general allowlist or response projection.

## 2. Secret reference destination contract

**Verdict: body-secret support is a valid gap; the proposed route-and-field restrictions were not justified.**

For example, a request to create a BMC configuration might need a BMC password in its JSON body. If the AI supplies that password, it has already seen the secret. The broker can currently inject enrolled credentials into headers, but the protocol does not provide a mechanism to inject a separately provisioned BMC password into a JSON body. A reference or equivalent mechanism is needed if such an operation is to work without revealing that password to the AI. This is different from the existing broker-managed trixd login credential.

The previous review demanded that every reference be bound to a profile, method, route and typed field. Those restrictions are not established requirements for direct-daemon-equivalent behavior and could unnecessarily restrict legitimate operations. Withdraw that demand. The broker specification still needs to say how a provisioned secret is selected, where it is inserted, how failures are reported, and how it is kept out of tool arguments, responses and logs. The exact reference and injection design is open. Client `request-parts` validates the Luna forwarding envelope, not every Luna body schema (`src/operations.lisp:123-143`), so test actual injection rather than assuming validation covers it.

At broker commit `8dfe186`, `DEFINITIONS.md:34-68` describes header injection and broker-managed login, while `PROTOCOL.md:20-36` accepts raw body bytes without a body-secret reference protocol. Test a representative secret-bearing write against a controlled upstream and verify the injected value is absent from AI-facing arguments, broker replies and logs. Separately consider whether arbitrary destinations or echoes can expose an injected secret. Any additional restriction requires a threat-model and product decision, not an assumed authorization feature.

## 3. Authentication coverage

**Verdict: valid as an integration question, not a requirement to expose login endpoints to AI.** `src/api.lisp:7-14,160` includes user and node authentication and a node operation. Broker clients exclude `auth-token` and `auth-node`, and reject forwarded `rest=token` (`src/client.lisp:35-43,200-206`). The local trixd source treats personal Luna sign-in specially (`upstream/trixd/trixd/plugins/luna/backend.py:85-96`).

Map the actual identity and credential lifecycle for each supported use case, including whether personal Luna sign-in or node identity is needed, and test on the matching daemon. Broker-managed authentication can replace AI-visible token operations. Do not invent new lifecycle mechanisms or expose tokens simply to reproduce the direct API call sequence.

## 4. Configured forwarding and secret checks

**Verdict: valid, with a narrower recommendation.** Configured profiles reject Luna forwarding for both native and broker modes (`src/profiles.lisp:75-85`). `safe-data` rejects credential-like keys before the broker adapter sees them (`src/native.lisp:67-78`, `src/client.lisp:200-208`). It also removes matching keys from responses, which can discard nonsecret metadata as well as broker-redacted values (`src/core.lisp:87-102`). Those behaviors can prevent full Luna functionality and alter results beyond broker filtering.

Implement broker forwarding and compatible secret input without accidentally changing native-mode behavior. Preserve broker-redacted payloads instead of dropping entire fields or subtrees again. Test configured Lode activation, selection and invocation through the actual broker pipeline. Decide native-mode forwarding separately rather than imposing a new policy on it.

## 5. Redaction and partial-result metadata

**Verdict: the observation is valid, but the proposed blanket partial-result contract is not.** Broker `8dfe186` retains each matched JSON field and replaces its value, of any type, with the string `[REDACTED BY CLUSTERGEIST BROKER]`. It does not delete the field. Unmatched body bytes are preserved. A body rewrite removes stale length, digest, ETag and Last-Modified headers. See broker `DEFINITIONS.md:111-119` and `PROTOCOL.md:46-50`.

The returned marker tells the caller that the field value is not the original. It is an ordinary string, so it can collide with an upstream string and changes the type of a redacted number, object or array. Verify that the client accepts the resulting data and does not silently strip marked fields, convert the whole response into an error, or corrupt unrelated fields. The existing adapter maps filtered responses to failure (`src/broker.lisp:17-27`), and client result checks and `safe-data` require review (`src/client.lisp:162-190`).

The broker's `filtered` flag can also indicate header removal, and a false flag does not prove an unconfigured field is safe. Do not automatically label every filtered result as a partial document, add an envelope to every response or require a positive completeness proof. Preserve the payload shape and surface metadata separately only where useful and compatible with the existing interface. Test JSON value types, nested fields, header-only filtering and normal pass-through.

### The 8192-byte Lode limit

`lode/tools.lisp:117-123` encodes the entire result after the operation, measures its UTF-8 size, and replaces anything over 8192 bytes with an object containing only `omitted_bytes`. This also applies to help and discards the result of an already executed write. `README.md:175` documents the behavior and suggests using Lisp for larger responses. `tests/lode-checks.lisp` tests the omission.

Git history shows it was introduced in the original client/Lode commit `72cb8a5`. The commit and inspected code do not explain why 8192 was chosen. No evidence establishes that Autolith requires this particular limit. It is a Lode presentation limit, not a broker or trixd API limit, and conflicts with the desired direct-request behavior for large responses.

**Plan impact:** check actual Autolith tool and transport limits. Remove the Lode-specific cap if the pipeline permits, or design a way to retrieve the full result if a real transport limit requires one. Preserve write outcome information and test large results through the actual Autolith pipeline. Do not claim the original rationale without evidence.

## 6. Write outcomes after response failures

**Verdict: valid, but not broker-specific.** A write can succeed before a transport, response-processing or audit failure. The client explicitly avoids retrying ambiguous writes (`src/client.lisp:192-193`), but the adapter maps generic errors to transport failure (`src/broker.lisp:17-28`). Do not assume a failure means the daemon did not act.

Where the protocol supplies enough information, preserve a known status and distinguish pre-dispatch failure from ambiguous completion. Do not invent certainty when a reply is lost. Test a controlled write with an interrupted response, broker redaction, and audit failure, and check the upstream mutation count. This preserves useful direct-client semantics rather than adding authorization.

## Verification and plan changes

Complete the request/response inventory against the matched daemon and include known Luna routes and plugins. Test the configured broker filters with synthetic secret values and normal unfiltered outputs, request-secret injection when specified, authentication and write failure behavior. Exercise the full configured Autolith Lode pipeline, not just library tests. Check response data at the broker boundary and at the final tool output.

Update the integration plan before implementation: remove the unknown-response withholding/projection proposal, replace field-deletion assumptions with broker value replacement, treat `filtered` as metadata rather than automatic partial failure, and resolve the Lode cap and body-injection design. Unconfigured or unstructured secret output remains an explicit limitation of configured field filtering, not a reason to silently change general daemon behavior.
