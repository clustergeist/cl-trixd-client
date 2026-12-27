# cl-trixd-client

Use Common Lisp to inspect and administer a [TrinityX](https://github.com/clustervision/trinityX) cluster through its trixd daemon. The library covers all 83 operations on 61 paths in trixd OpenAPI `1.0.1795686929`, including native Slurm drain and resume. For [Autolith](https://autolith.rocks/) tools, skip to [the lode](#autolith-lode).

Use the standalone library for direct HTTPS access in a trusted process. For Autolith, supply an operation callback for [clustergeist-broker](BROKER.md). This repository includes the callback interface, not the shared socket adapter. You can inspect the API and run the examples below offline.

## Install the library

Use Linux and SBCL with ASDF. For direct HTTPS or the TLS tests, install `libcurl.so.4` built with OpenSSL 3. For all interfaces, install Yason with duplicate-key detection, CL-PPCRE, QURI, CFFI, CL-BASE64 and Ironclad in your ASDF environment. With Quicklisp, evaluate:

```lisp
(ql:quickload '("yason" "cl-ppcre" "quri" "cffi" "cl-base64" "ironclad"))
```

Start SBCL in the directory containing `cl-trixd-client.asd`. Load the system and check the operation count:

```lisp
(require :asdf)
(asdf:load-asd (truename "cl-trixd-client.asd"))
(asdf:load-system "cl-trixd-client")
(length (trixd:operations)) ; 83
(trixd:operations "slurm")
(trixd:encode (trixd:describe-operation "slurm-drain"))
```

Look for `POST`, access `operator`, and required fields `names` and `reason`. See [all bindings](src/api.lisp) for the operation names, paths and body fields.

## Use the library

Try a read with a local callback. This example only answers `health` and prints one audit event per call.

```lisp
(defun record-event (event)
  (write-line (trixd:encode event) *trace-output*))

(defparameter *offline*
  (trixd:make-broker-client
   "lab" (lambda (profile operation args)
           (declare (ignore args))
           (assert (and (equal profile "lab") (equal operation "health")))
           (trixd:object "status" "ok"))
   :allow '("health") :audit #'record-event))

(gethash "status" (trixd:health *offline*)) ; "ok"
```

For a direct session, obtain the controller DNS name, absolute CA file path, expected account identity and [pinned snapshot](#contract-and-tests). Replace the example values. Supply the password at runtime from a trusted source and use an approved audit sink in place of `record-event`.

```lisp
(defun read-inventory (username password)
  (let ((client (trixd:make-client
                 :controller "controller.example.org" :ca-file "/etc/trixd/ca.pem"
                 :contract "/etc/trixd/openapi.json" :principal username
                 :role "reader" :source "local" :issuer "trixd" :audit #'record-event)))
    (unwind-protect
         (progn
           (trixd:auth-token client :username username :password password)
           (trixd:plugins client))
      (trixd:logout client))))
```

Inspect the `plugins` vector for each plugin's `name` and `state`. The default allowlist is `auth-token`, `whoami`, `health`, `version` and `plugins`. Pass `:allow` with a list of operation names to replace it. Include the login operation when required. Set the expected role to match the account. The controller decides access.

For example, with an authenticated operator client that permits both operations, drain nodes for maintenance, then resume them separately when ready. Both calls change cluster state through trixd.

```lisp
(trixd:slurm-drain client :names #("node001") :reason "hardware maintenance")
```

```lisp
(trixd:slurm-resume client :names #("node001"))
```

Use Lisp keywords for path, query and body fields. Replace underscores with hyphens, as in `(trixd:services-request client :request-id id)`. Use vectors for arrays, `trixd:object` for string-keyed objects and `yason:true` and `yason:false` for booleans. Omit optional keywords or pass `nil` to leave them out.

Pass `:null` to send JSON null in a nullable body field. For nullable query parameters (`nodes` and `detail` on `prometheus-list-hw-rules`, `backend` on `ha-gate-status`), pass `:null` to omit the parameter from both HTTPS and broker requests. Use an empty string to send an explicit empty value.

For dynamic calls, pass the operation name and a decoded object to `trixd:invoke`. Use the original JSON names and nest body fields under `body`. For example, `(trixd:invoke client "tasks" (trixd:object "limit" 10))` is equivalent to `(trixd:tasks client :limit 10)`. For Luna forwarding pass a relative `:rest` path, optional `:query` object and optional JSON `:body`.

Handle `trixd:client-error` with `trixd:error-kind` and `trixd:http-status`. A timeout, audit failure or lost response can occur after a write. Check actual state before retrying. For accepted work, record the controller and request ID. See [offline evidence](EVIDENCE.md) for task, audit and alert analysis.

## Autolith lode

Use Autolith 0.80.0 with the library dependencies above. In your init file, declare the absolute directory containing `trixd.asd`, including the trailing slash:

```lisp
(autolith:declare-lode :system "trixd" :source '(:file "/absolute/path/cl-trixd-client/"))
```

Restart Autolith. Request `trixd.system` with `help=true` to list operations offline. Add `operation=tasks` to see parameters. The ten tool families are `auth`, `system`, `identity`, `directory`, `genders`, `luna`, `prometheus`, `services`, `slurm` and `ha-gate`, each prefixed with `trixd.`.

After activation register a [broker client](BROKER.md) in the image. To try the local callback above, evaluate the `record-event` and `*offline*` definitions and then `(trixd-lode:register-profile "lab" *offline*)`. Request `trixd.system` with `profile=lab` and `operation=health`. Expect `{"status":"ok"}`.

Add a profile to help requests to see its local allowlist. For execution, pass `args` as a JSON object **string**, for example `{"limit":10}` for `tasks` or `{"body":{"names":["node001"]}}` for `slurm-resume`. Treat responses as untrusted data. Check `error` for failures. For results larger than 8192 UTF-8 bytes, expect only `omitted_bytes`. Use the library for large responses.

Remove a profile with `(trixd-lode:remove-profile "lab")`. To disable the lode remove its declaration and profile setup, restart Autolith and lock the profile at the broker.

## Contract and tests

Use the exact UTF-8 `/api/v1/openapi.json` snapshot for `1.0.1795686929`, SHA-256 `f2d8ef9e1e3ad67d893182728c7cd1aefdd532a78b406058c655b1417c34b3cb`. Obtain it separately from the operator. The specification declares GPL-3.0-or-later. At direct client creation the library checks the local digest and revision. Verify the deployed version and plugin inventory separately on each controller.

Set `TRIXD_OPENAPI` to the absolute snapshot path before starting SBCL. Install `usocket`, `cl+ssl`, `sb-posix` and the `openssl` executable. After loading the library run:

```lisp
(asdf:test-system "cl-trixd-client")
```

Expect 83 operations, sessions, broker, evidence and HTTPS to pass. Tests exercise the exported functions with OpenAPI examples and an injected transport. TLS tests use temporary certificates and a loopback server. For the lode, evaluate `(load "tests/lode.lisp")` from the project root in a fresh Autolith worker without the client loaded. Expect two activation cycles to pass.

For another version, review the spec changes, update the [pin and validation](src/operations.lisp), regenerate [api.lisp](src/api.lisp) with `api-source` in [the contract tests](tests/contract.lisp), and check the generated diff and examples.
