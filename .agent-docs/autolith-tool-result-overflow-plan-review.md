# Challenger review: Autolith tool-result overflow

Reviewed [the plan](autolith-tool-result-overflow-plan.md) at `3e4a5db` against Autolith v0.81.3. Source paths below are relative to Autolith unless linked to this client.

**Verdict: keep the shared snapshot and ranged reads. Revise the delivery contract before implementation.** The original result survived every oversized case I tested. The failure was in presenting and reading it. Start with the existing store and fix that path. Decide how consumers recognize overflow and who can read a snapshot before changing the wire format or retention policy.

## What actually failed

I activated the trixd Lode in an isolated SBCL worker, registered a synthetic broker callback for `health`, and dispatched both `trixd.system` and `resource.read` through `tool-registry-execute-call`. The result was one line of JSON with a distinctive tail. I compared stored text directly with the expected serialization to distinguish storage from what a caller could retrieve. The workspace procedure `trixd.overflow-probe` reproduced the results in a fresh worker.

| Original characters | Inline characters | Inline JSON | Original snapshot | Second snapshot after reading line 1 |
| ---: | ---: | --- | --- | --- |
| 7,999 | 7,999 | exact | none needed | n/a |
| 8,000 | 8,000 | exact | none needed | n/a |
| 8,001 | 7,998 | invalid | exact | 8,024 characters, tail present |
| 9,013 | 8,000 | invalid | exact | 9,036 characters, tail present |
| 50,013 | 8,000 | invalid | exact | 40,042 characters, tail absent |

Every oversized line read produced another reference and omitted the tail from the inline read. Each test invoked the broker callback exactly once. The second snapshot contains the **numbered display**, not the original payload. The line renderer cuts that display at 40,000 characters before the 8,000-character tool limit applies (`src/inference/resource.lisp:86-125,482-492`, `src/core/bounded-text.lisp:8-29`). Following the new reference cannot recover the missing tail of the largest case.

This verifies synchronous registry dispatch and storage with the legacy test profile. It does not verify a live daemon, provider delivery, async jobs, access isolation or storage failures. The [existing client check](../tests/lode-checks.lisp#L28-L31) calls `invoke` directly. The Autolith fixture at `tests/tools/tests.lisp:190-283` reads late lines in a multiline result. Neither covers this failure.

## 1. Blocker: an overflow object can be ordinary application data

Plan §2 preserves small replies verbatim and introduces an in-band JSON envelope. A small upstream reply can have exactly the proposed fields, including a version, `complete: false` and a reference. A caller inspecting only the JSON cannot tell which party supplied it. A valid-looking reference is not authority to fetch another result.

**Change:** track delivery as typed host metadata (`inline`, `stored`, `unavailable`) tied to the call, separate from payload and execution status. Render it explicitly for the provider. For text-only consumers, supply trusted framing or a separate typed interface rather than inferring overflow from JSON keys. Test an ordinary reply identical to the proposed envelope. It must pass through as data without triggering a fetch.

This also affects evidence. `src/knowledge/contracts.lisp:362-390` can decode result text as JSON and use its digest and excerpt as evidence. A valid envelope could satisfy a field selector against transport metadata. Evaluate payload observations against the verified original or skip them with an explicit reason. Never record an envelope field as an application observation.

## 2. Blocker: successful dispatch does not establish a successful operation

A separate registry probe returned `:success` with `{"error":"invalid-profile"}`. The [Lode](../lode/tools.lisp#L117-L134) returns application errors as JSON text. If storage fails, the host may know only that the tool returned normally. Calling this a successful write would be wrong. Calling it a failed write could prompt a duplicate operation.

**Change:** preserve the exact host category, denial and code. Report delivery independently. Only report an upstream outcome when the tool explicitly supplied it. On unavailable output, surface uncertainty without a retry. Test an application error inside a successful tool result, a failed tool, and a simulated write whose snapshot cannot be published. Count upstream calls through recovery, including after a job handoff.

## 3. High: a registry-only fix can break downstream consumers

`src/application/operation.lisp:878-921` returns text to Lisp callers and signals ordinary tool failures using a summary. `src/agent/runtime.lisp:1272-1300,1354-1367` can append a previous failure to the current text, bound it again, and save the transformed output. Even a short valid envelope followed by that annotation is no longer valid JSON.

**Change:** keep retry diagnostics separate from the payload. Specify how procedures obtain full text or a typed delivery condition carrying the reference, including on failure. Test two different failures for the same call, a procedure parsing the result, the final provider message and restored history. Verify the same reference, status and original identity survive each step. Do not rely on a string search for the notice.

## 4. High: specify progress and cost for every range

Plan §2 requires bounded responses but leaves the choice between rejecting and shortening an escaped page unclear. A count that fits for plain text can overflow for quotes or control characters. A caller advancing by the requested count can skip data. Reusing the line renderer would introduce formatting and another spill.

**Change:** add character ranges to `resource.read` over the original verified text, before line formatting. Define count as a maximum within the allowed request size. Fit the encoded reply, including metadata. For every non-final read require `start < end <= total`, `next = end` and `end - start` equal to the decoded slice length. At EOF return no continuation. Reassemble by actual offsets against the same reference, with no newline normalization. Test an escape-heavy page, a repeated range, a jump to the last character and full reconstruction with zero new artifacts.

`src/inference/resource.lisp:461-472` currently obtains the whole verified string. Doing that afresh for every page risks quadratic work across a full read. Measure bytes read and peak memory on a multi-megabyte fixture before adding a cache or a new storage format.

## 5. High: choose the ownership boundary before cleanup

The configuration-wide RLM store supports digest lookup and designators (`src/inference/object.lisp:5-40`). Its index includes excerpts (`src/inference/resource.lisp:371-459`). The spill path interns content before recording an agent grant and catches errors from both steps (`src/tools/registry.lisp:462-480`). A failed grant can therefore leave stored content even when no URI is returned. Checking only the new range reader would leave other lookup paths outside that check. This is a design risk, not a demonstrated cross-agent disclosure.

**Change:** define which principal owns a result and which existing readers are authorized. Gate publication, indexes, excerpts, direct lookup and delegation consistently. Test a failed grant and identical content shared by two owners and an RLM reference. Removing one grant must neither remove another reader's data nor expose an ungranted excerpt. If overflow needs tighter isolation than RLM, reuse the storage implementation with a separate scope. Do not put result-only cleanup over the shared object directory. Decide how pre-existing objects and saved references are treated before changing global policy.

## Recommended implementation order

1. Extend the normal registry fixture with the measured one-line cases. Implement raw ranges first, without changing stored objects. Prove exact reconstruction and JSON decoding from public reads alone, with one original call and no secondary spills.
2. Resolve the typed delivery and ownership decisions. Test provider, procedure, contract, async and failure paths before release. Keep the original incident `37C4D3f` open until those checks pass.
3. Scope the guarantee to the exact text supplied for delivery. A short summary plus oversized text blocks is a separate case: `src/tools/registry.lisp:408-445` clips blocks independently. Require explicit incompleteness for unsupported cases and a separate reconstruction test before claiming losslessness for mixed content. Treat broad RLM retention changes as a separate policy decision.
