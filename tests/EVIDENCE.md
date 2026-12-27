# Offline evidence

The test system loads these offline helpers from `tests/evidence-helpers.lisp`. Pass decoded response objects to the helpers below. Use sanitised evidence and treat returned observations as read-only. These functions perform no I/O.

## Task and audit

```lisp
(in-package #:cl-trixd-client)

(task-evidence (object "tasks" (vector (object "request_id" "q1" "state" "running")))
               "q1" "one.example" "one.example")

(let ((at "2026-08-03T04:03:00Z"))
  (correlate-audit
   (object "audit" (vector (object "at" at "principal" "observer" "action" "GET"
                                   "object" "/api/v1/system/tasks" "outcome" "granted")))
   "observer" "GET" at "granted" :target "/api/v1/system/tasks"))
```

Record the accepting controller's verified FQDN at submission. Pass it before the actual responding controller's verified FQDN. A floating alias cannot distinguish controllers. For a queued service action only, pass its service status object instead of a list response and add `:service-action t`. Pass `:timeout` instead of a response on timeout. Inspect `state` and `reason`. A miss, including after the one-hour finished-task retention window, leaves completion unknown. Reconcile against audit and actual state before retrying.

For audit correlation, pass the exact timestamp or a function of the timestamp string implementing your time window. Use the controller's observed action and outcome vocabulary. Inspect **all** matching rows. A match need not identify a unique request. For failed token verification consult daemon logs rather than inferring a gate decision from missing audit rows.

## AlertX fixture replay

```lisp
(let* ((labels (object "alertname" "Hot" "node" "n1"))
       (start "2026-08-03T04:03:00Z"))
  (flet ((entry (state)
           (object "name" "Hot" "starts_at" start "labels" labels "state" state
                   "annotations" (object "description" "High temperature"))))
    (let ((instance (entry "firing")))
      (list (investigate-alert instance (object "alerts" (vector instance))
                               :alertmanager (object "alerts" (vector (entry "suppressed"))))
            (investigate-alert instance (object "alerts" #())
                               :history (object "events" (vector (entry "resolved"))))))))
```

Match by name, exact start time and complete case-sensitive labels. Inspect each source's `status` and `observations` separately. In the first snapshot Prometheus reports firing and the Alertmanager fixture reports suppression. In the second only the history event supports resolution. Pass `:denied` or `:unavailable` (default for secondary sources) to record a gap. Empty arrays and nonempty responses without matching instances have distinct statuses, `empty` and `no-match`.

Use synthetic fixtures only for Alertmanager and history. Their shapes here are local conventions. Before live use verify installed Alertmanager routes and permissions, and obtain a site-approved history interface.

## Rule evaluation

Call `(compare-rules configured reported :file path)` with the configured rule document, reported rules response and exact Prometheus file path. For hardware rules use a single node's `document` from a detailed response. Omit `:file` to compare across all files. Review duplicate group/type/name keys as ambiguous. Inspect the reported file, last evaluation, health and state independently of the textual query comparison. A query difference may reflect formatting. `not-reported` alone does not establish file rejection. Check the loaded files and Prometheus logs.
