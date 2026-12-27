# cl-trixd-client

Use Common Lisp to inspect and administer a [TrinityX](https://github.com/clustervision/trinityX) cluster through its trixd daemon. The library covers all 83 operations on 61 paths in trixd OpenAPI `1.0.1795686929`, including native Slurm drain and resume. For [Autolith](https://autolith.rocks/) tools, skip to [the lode](#autolith-lode).

Choose [native HTTPS profiles](#configured-profiles) in a trusted process or delegate authentication to [Clustergeist Broker](BROKER.md). Use the low-level Lisp API for custom transports, node proof or service accounts. You can inspect the API and try the callback example offline.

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

## Configured profiles

For standalone Lisp, create `~/.config/trixd/trixd.sexp`. For configured Autolith use `trixd.sexp` beside the global `init.lisp`. Select one authentication mode per file. For [broker mode](BROKER.md#configured-broker), skip native setup.

For a **new** native profile, run in a shell before starting Lisp:

```sh
ulimit -c 0
umask 077
mkdir -p ~/.config/trixd/lab
chmod 700 ~/.config/trixd/lab
touch ~/.config/trixd/trixd.sexp ~/.config/trixd/lab/trixd.ini
chmod 600 ~/.config/trixd/trixd.sexp ~/.config/trixd/lab/trixd.ini
```

Use files you own (0600 or 0400), with no symlinks in either path. Every ancestor, including your home, must belong to root or your effective user and deny group and other writes. Use 0700 for the INI directory. Both files have a 64 KiB UTF-8 limit.

Put this in `trixd.sexp`:

```lisp
(:auth (:mode :native :default-profile "lab")
 :mode :read
 :profiles ((:lab :allow ("whoami" "health" "version" "plugins" "tasks"))))
```

Use lowercase profile names matching `[a-z0-9][a-z0-9._-]{0,63}` except `reset`. Omit `:profiles` to declare only the default. To override the native INI directory add `:directory "/absolute/path"` alongside `:allow`. Without `:allow` use `whoami`, `health`, `version` and `plugins`. Specify `:allow ()` for no operations. Top-level `:mode` (`:read` or `:write`) expresses intent. Grant operations explicitly, even for writes. Configured profiles reject login operations, forwarding and credential-bearing arguments.

Edit `~/.config/trixd/lab/trixd.ini` privately. Substitute the controller DNS name, trusted CA, [pinned snapshot](#contract-and-tests), expected user identity and password. Use a least-privilege account. Anyone with access to this file can read the password.

```ini
[API]
CONTROLLER=controller.example.org
PORT=7070
CA_FILE=/etc/trixd/ca.pem
CONTRACT=/etc/trixd/openapi.json
USERNAME=alice
PASSWORD=<enter locally>
ROLE=reader
```

Enter the password literally after the first `=`. Spaces, quotes, `#`, `;` and further `=` characters are part of it. Use separate lines for comments starting with `;` or `#`. Optional identity defaults are `ROLE=reader`, `SOURCE=local`, `ISSUER=trixd`, `ROOTUS=false`. Use `true` or `false` for `ROOTUS`. Port 7070 is the default, 7071 is excluded.

Use an approved audit sink in place of the example `record-event`. Check status offline, then compare the verified identity before reading tasks:

```lisp
(defparameter *profiles*
  (trixd:load-settings (merge-pathnames ".config/trixd/trixd.sexp" (user-homedir-pathname))
                       :audit #'record-event))
(trixd:profile-status *profiles*)
(trixd:profile-login *profiles* :profile "lab")
(trixd:profile-invoke *profiles* "whoami")
(trixd:profile-invoke *profiles* "tasks" :arguments (trixd:object "limit" 10))
(trixd:profile-logout *profiles*)
(trixd:close-settings *profiles*)
```

The first protected call on a new native profile can log in automatically. After logout, expiry, 401 or a failed login, use `profile-login` explicitly. Public requests need the INI for transport settings but send no bearer. Native sessions keep tokens in memory only. Session expiry uses both the JWT wall-clock deadline and Linux `CLOCK_BOOTTIME`, which includes suspend time. Disable process dumps and request tracing. Build saved Lisp images only in a fresh process that has never handled credentials or sessions. Logout and garbage collection cannot guarantee erasure.

For rotation, replace the INI atomically with a private file, then call `(trixd:reload-settings *profiles*)` before closing the registry. Until reload completes the old token may still be in use. After a successful reload, sign in again for existing native profiles. Revoke old tokens separately at the controller. To switch modes, edit `:auth`, reload, inspect status and verify `whoami`. Supply the broker callback at initial load if switching to broker. On reload failure inspect `profile-status`, correct the file and retry reload. The old generation is still active. Pass its `:generation` to a call to reject a concurrent settings change. Check for outstanding effects before repeating any write.

## Low-level Lisp API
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

Use Autolith 0.81.2 with the library dependencies above. For configured activation, put [your settings](#configured-profiles) in `$XDG_CONFIG_HOME/autolith/trixd.sexp` (default `~/.config/autolith/trixd.sexp`). In your global `init.lisp`, substitute the absolute checkout directory including its trailing slash. Define `record-event` as in [the library example](#use-the-library) or use your approved audit sink.

```lisp
(let ((root #P"/absolute/path/cl-trixd-client/"))
  (asdf:load-asd (merge-pathnames "cl-trixd-client.asd" root))
  (asdf:load-asd (merge-pathnames "trixd.asd" root))
  (asdf:load-system "trixd")
  (autolith:declare-lode :system "trixd" :source (list :file (namestring root))))
```

Then select configured activation before startup completes:

```lisp
(setf trixd-lode:*legacy-mode* nil
      trixd-lode:*audit* #'record-event)
```

For [broker support](BROKER.md#configured-broker), also load `cl-trixd-client/broker` and set `(setf trixd-lode:*broker* (trixd:broker-adapter))` before activation. Restart Autolith. Missing or invalid configured settings prevent activation.

Use `(trixd-status)` to inspect the selected profile, authentication mode, intent and allowed operations. Select a profile with `(trixd-profile :lab)` and set intent with `(trixd-mode :read)` or `(trixd-mode :write)`. Pass `:reset` to either command to use the configured default. Within one Autolith image, children inherit a snapshot. After a successful `(trixd-reload)`, reselect a profile or use `(trixd-profile :reset)` in each conversation with a previous selection. For native sessions use `(trixd-login :lab)` and `(trixd-logout :lab)`.

Pass the selected `profile` and the `ticket` from the current conversation context on configured tool calls, including help. For the selected profile `lab`, request `trixd.system` with `profile=lab`, that ticket and `help=true` to list allowed operations offline. Request `trixd.auth` with the same profile and ticket and `operation=whoami` to check identity. A ticket belongs to a selection and is invalidated by reselection, reload or deactivation. It is transferable between conversations because the Lode tool interface does not provide conversation identity. Calls admitted before a selection change may complete. The ten tool families are `auth`, `system`, `identity`, `directory`, `genders`, `luna`, `prometheus`, `services`, `slurm` and `ha-gate`, each prefixed with `trixd.`. Configured forwarding families have no allowed operations.

Pass `args` as a JSON object **string**, for example `{"limit":10}` for `tasks` or `{"body":{"names":["node001"]}}` for `slurm-resume`. Treat responses as untrusted data. Check `error` for failures. For results larger than 8192 UTF-8 bytes, expect only `omitted_bytes`. Use the library for large responses.

For manual broker registration instead, use only the declaration above with the default `*legacy-mode*` of `t`. After activation, try `(trixd-lode:register-profile "lab" *offline*)` with the offline callback example. Request `trixd.system` with `profile=lab` and `operation=health`. Expect `{"status":"ok"}`. Remove it with `(trixd-lode:remove-profile "lab")`. To disable the Lode remove its declaration and profile setup, restart Autolith and lock any broker profiles.

## Contract and tests

Use the exact UTF-8 `/api/v1/openapi.json` snapshot for `1.0.1795686929`, SHA-256 `f2d8ef9e1e3ad67d893182728c7cd1aefdd532a78b406058c655b1417c34b3cb`. Obtain it separately from the operator. The specification declares GPL-3.0-or-later. At direct client creation the library checks the local digest and revision. Verify the deployed version and plugin inventory separately on each controller.

Set `TRIXD_OPENAPI` to the absolute snapshot path before starting SBCL. Install `usocket`, `cl+ssl`, `sb-posix` and the `openssl` executable. After loading the library run:

```lisp
(asdf:test-system "cl-trixd-client")
```

Expect 83 operations, profiles, sessions, broker, evidence and HTTPS to pass. Use a private Linux runtime directory at `/run/user/<uid>` for the test fixtures. Tests use temporary certificates and a loopback server. For the Lode, evaluate `(load "tests/lode.lisp")` from the project root in a fresh Autolith worker without the client loaded. To check a native-only saved image with ASDF dependencies installed, use a fresh shell with `ulimit -c 0`, run `sbcl --script tests/image.lisp /private/path/test.core` with an unused output path and start it with `sbcl --core /private/path/test.core`.

With the optional broker systems in your ASDF source registry, load `tests/lode-broker.lisp` after `tests/lode.lisp` to exercise the shared adapter with a simulated broker.

For another version, review the spec changes, update the [pin and validation](src/operations.lisp), regenerate [api.lisp](src/api.lisp) with `api-source` in [the contract tests](tests/contract.lisp), and check the generated diff and examples.
