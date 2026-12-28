# Lossless tool-result overflow plan

Status: proposed. Implement this as a shared Autolith capability, not a trixd-specific Lode feature. This plan covers textual tool results, including JSON text. API-specific filtering, summaries, binary attachments and broker integration are separate concerns.

## Goal and baseline

A result that exceeds the model-facing budget must have an explicit, machine-readable completeness state and a way to retrieve the entire original text from the same execution. Never substitute a truncated JSON prefix as if it were complete JSON. Small results should retain their existing representation. Reading a saved result must not re-execute the tool, particularly for writes.

In Autolith v0.81.3, normal registry dispatch stores the complete oversized text in a `context:<digest>` object, but delivers an invalid truncated JSON prefix. Fresh synthetic trixd registry tests retained exact 8001, 9013 and 50013-character snapshots. Line-based retrieval spills again and clips a long rendered line, so its second artifact cannot recover the 50013-character tail. Provider, async, live daemon and storage-failure paths remain unverified. See the [challenger review](autolith-tool-result-overflow-plan-review.md), incident `37C4D3f` and agenda `Z2bjLyL`.

## 1. Establish the current path

- Extend the existing normal-registry multiline overflow fixture in `tests/tools/tests.lisp:190-283`. Add a distinctive one-line JSON value longer than 8000 characters and verify the returned preview, spill reference, stored exact content and current `resource.read` behavior. Test success, failure and spill failure separately. The existing fixture is source-inspected but has not been freshly run. Record whether provider-facing and native result paths carry the same information.
- Trace all tool-result constructors, provider adapters, background jobs, replay, and content-block paths. Identify where a result can be bounded before a spill callback is bound, and where metadata or native values are lost. Use that inventory to place one shared overflow policy at the latest safe boundary without losing full text first.

## 2. Define the overflow contract

- Preserve the complete post-policy, model-visible text as one immutable snapshot before bounding it. Inline normal results within the budget. Track `inline`, `stored` and `unavailable` as host-owned typed delivery metadata tied to the call, separate from payload and execution status. Use trusted framing or a typed interface for text-only consumers, so ordinary application data cannot be mistaken for an overflow notice. Provider-facing notices must be compact, machine-readable, explicitly incomplete and fit the limit without truncating serialization. Include the reference, total length and unit where available. Keep any preview explicitly incomplete.
- Use zero-based character offsets with an exclusive end, measured against the exact stored string. Define the supported character model and reject invalid input. Count is a maximum, subject to the request limit and the encoded response budget including escaping and metadata. For every non-final page require `start < end <= total`, `next = end`, and `end - start` equal to decoded slice length. Return no continuation at EOF. If even one character cannot fit, report an explicit error. Reject negative offsets, nonpositive counts, excessive requests, offsets beyond the end, and combinations with line-window options. At the end return an empty final slice. Concatenate actual returned slices without newline normalization, then parse JSON.
- If storage, authorization or quota checks fail, return an explicit `result-unavailable` state with the known host execution status and a reason. Preserve host category, denial and code separately from delivery state. A normal tool return does not establish application success; report an application outcome only if explicitly supplied. Do not retry the original operation. A write may have completed even when its response is unavailable.
- Audit content blocks and native return values. Preserve complete textual blocks in their original order, or provide a clearly identified, retrievable representation with enough metadata to reconstruct them. Keep image and other non-text attachments on their existing path and document their guarantees. Do not silently drop text blocks or present partial native values as complete.

## 3. Store and retrieve

- Reuse the existing immutable context-object store and resource mechanisms where they can satisfy the contract. Add offset/count reads for context objects, or a dedicated range tool backed by that same store. Preserve existing line-window reads for callers that use them. Never require an RLM call to retrieve a range. Keep result size and metadata predictable across the model-facing, API and job paths.
- Check the existing store's publication, integrity verification, concurrency and restart behavior. Publish a reference only after the complete text and its existing access record are available. Detect missing or corrupt objects explicitly. Avoid duplicate copies or an independent cache unless needed. Measure repeated reads and memory on a multi-megabyte fixture before optimizing storage.
- Continue using the existing store's retention and access model. Do not implement overflow-specific cleanup or claim a new lifetime guarantee in this phase. Revisit quotas, retention and deduplicated cleanup with the deferred ownership work.

## 4. Access and data handling

- Apply the same authorization and redaction policy as the result delivered to the caller before any text is stored. The store must never be a bypass around broker filtering or tool-level redaction. Treat results and previews as potentially sensitive, including error messages.
- Defer the ownership, cross-agent isolation, global index filtering and retention redesign identified in review §5. Existing context storage is shared; do not claim stronger isolation than it provides. Do not introduce cleanup that can delete RLM objects or alter existing grants. Record this limitation for the follow-up.

## 5. Verify and integrate

- Extend the normal registry fixture with 7999, 8000 and 8001-character boundaries and a long single-line JSON payload. Reconstruct the exact original through raw public range reads with no secondary spills and one originating call. Cover escape-heavy and Unicode slices, repeated ranges, a last-character jump, EOF and invalid ranges. Check each encoded response fits the actual downstream limit. Benchmark repeated multi-megabyte reads before optimizing.
- Test an ordinary application reply identical to the proposed notice, host-success application errors, failure and denial, unavailable storage after a simulated write, and two successive distinct failures. Verify the original call count, host status and delivery state through provider, procedure, retry, history and async paths. Keep retry diagnostics separate from payload. Ensure contracts inspect the verified original or explicitly skip application observations rather than treating delivery metadata as data.
- Audit text blocks and native values. Reconstruct supported textual blocks in order, or expose explicit incompleteness and document the narrower guarantee. Do not claim losslessness for mixed content without a reconstruction test. Leave non-text attachments on their existing path.
- Document the delivery interface, ranges and existing access and lifetime limitations. Run relevant Autolith checks and a trixd Lode integration test through normal dispatch. Only close incident `37C4D3f` and agenda `Z2bjLyL` after the in-scope full-path verification passes.
