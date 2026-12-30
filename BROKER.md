# trixd sessions and clustergeist-broker

Choose broker mode to keep controller credentials, login, token renewal and TLS trust in Clustergeist Broker. For direct access see [native profiles](README.md#configured-profiles).

## Enroll a broker profile

Install and start [Clustergeist Broker](https://github.com/clustergeist/clustergeist-broker) at commit `63fd8674` or a compatible later version for the local login that will run the client. [`broker/trixd-v3.json`](broker/trixd-v3.json) is a version 3 password-login definition intended for the client's [target trixd API](README.md#version-support).

Version 2 profiles are incompatible with the version 3 broker. Before upgrading, inventory and lock old profiles with the old CLI, ensure credentials and named secrets can be reprovisioned, and follow the broker's [upgrade guide](https://github.com/clustergeist/clustergeist-broker/blob/master/DEPLOYMENT.org#upgrade-and-rollback) to remove and re-enroll them. Review the new definition and verify the enrolled digest and coverage.

Before enrolling, review the definition against the actual controller and installed plugins, including login behavior, response fields, headers and reachable routes. Filtering applies to every response regardless of path or status. The definition masks root `token` values, principal replication password digests, BMC and Redfish passwords, profile file contents and Luna node, group and cluster secret contents at the listed JSON paths. It drops `Set-Cookie`. Issued root tokens are also compared with other response values in the same reply. Since these selectors are route-independent, an unrelated response with the same shape can also be masked.

The broker compares response values with the profile credential, named body secrets and the token used for the call. This does not cover unknown secrets outside selected fields, other encodings, nested formats or upstream logs. In particular, verify Luna TPM-token and boot-profile response shapes and review plugin outputs and headers before use. Known-value matches in non-JSON responses can cause `filter_failed` when the broker cannot safely edit them. A filtering failure can occur after an upstream write. Filtering is not authorization; use a suitably restricted controller account. A false `filtered` flag does not guarantee that a reply contains no secrets. Do not write a masked document back wholesale.

The login route and fields match the client's pinned OpenAPI snapshot and the OpenAPI served by the public trixd `1.0.1793702638` 16.2 stable build. Luna response shapes were checked against [public Luna 2 source](https://github.com/clustervision/luna2-daemon/tree/6d7271b4c860dc3a6e18fa28d4979c3af4b0b2d8), and secret-read responses were exercised against that version in a disposable VM. The replication shape was checked against the public trixd build, not the pinned trixd version. JWT expiry behavior, installed plugins, headers and the full deployed secret inventory need verification on your controller before use.

From the client checkout on the broker host, copy the reviewed definition into the broker's root-owned configuration directory. Replace `production` with your profile name:

```sh
sudo install -o root -g root -m 0600 broker/trixd-v3.json /etc/clustergeist-broker/production.json
sudo clustergeist-brokerctl add production --definition /etc/clustergeist-broker/production.json
sudo clustergeist-brokerctl unlock production --duration 10m
sudo clustergeist-brokerctl status
```

At enrollment, enter the controller's bare HTTPS origin, account and CA path when prompted. Verify the displayed target and policy before entering the password. Enter secrets at the operator terminal, not in client settings or tool arguments. Keep the enrollment passphrase outside the client session. Confirm the profile is unlocked, then verify `whoami` and account permissions through the client. An unlocked profile is usable by every process with the authorized UID and socket access. Lock it with `sudo clustergeist-brokerctl lock production` when finished.

For custom CA ownership and installation, profile verification, secret provisioning and re-enrollment after definition changes, see the broker's [operator guide](https://github.com/clustergeist/clustergeist-broker/blob/master/README.org) and [deployment guide](https://github.com/clustergeist/clustergeist-broker/blob/master/DEPLOYMENT.org). Changing this JSON file does not change an already enrolled profile.

## Configured broker

Install the [client library](README.md#install-the-library) and make the `clustergeist-broker/client` ASDF system available. For a broker source checkout, load its ASDF file before loading the adapter, replacing the path with the checkout's absolute path:

```lisp
(asdf:load-asd #P"/absolute/path/clustergeist-broker/clustergeist-broker.asd")
(asdf:load-system "cl-trixd-client/broker")
```

Use the actual broker profile name in both `:default-profile` and `:profiles`. For example, put this in the private `trixd.sexp`:

```lisp
(:auth (:mode :broker :default-profile "production")
 :mode :read
 :profiles ((:production :allow ("whoami" "health" "plugins"))))
```

Use a trusted audit callback such as the [example](README.md#use-the-library):

```lisp
(asdf:load-system "cl-trixd-client/broker")
(defparameter *profiles*
  (trixd:load-settings (merge-pathnames ".config/trixd/trixd.sexp" (user-homedir-pathname))
                       :audit #'record-event :broker (trixd:broker-adapter)))
(trixd:profile-status *profiles*)
(trixd:profile-invoke *profiles* "whoami")
(trixd:profile-invoke *profiles* "plugins")
(trixd:close-settings *profiles*)
```

Connect through `/run/clustergeist-broker/broker.sock` by default. Pass `:socket-path` and optionally `:verify-peer` to `trixd:broker-adapter` to configure the socket and verify its peer. Unlock and lock via the separate operator channel. Verify `whoami` and account permissions against the intended identity. A `whoami` check does not bind later requests to the same identity across broker re-enrollment or renewal. See [real-broker tests](tests/REAL-BROKER.md) for definition and adapter checks.

Without a callback, settings loading signals `trixd:broker-authentication-not-implemented`. Check `trixd:error-kind` for broker and transport failures and `trixd:http-status` for a known upstream status. A `:broker-ambiguous-write` means a write might have reached the controller. Reconcile its state before retrying. No broker error triggers a native login or automatic replay.

To migrate from manual registration, replace aliases such as `east` below with the actual name `production`, deactivate the legacy Lode, then activate the configured Lode with the broker callback. Verify status and `whoami` before use. Never mix manual registrations and configured profiles. Native audit events report `profile` and `controller` separately. Configured broker events identify the actual broker profile. Audit callbacks run under the registry gate and must not re-enter the registry.

## Operation callback

Supply a function accepting the broker profile name, operation name and decoded JSON argument object. When body-secret references are present, the callback receives a fourth argument: an alist of JSON pointers to provisioned secret names. Return the decoded result as the first value, optionally the broker's `filtered` flag as the second and the HTTP status as the third. For a refusal, signal `trixd:client-error` with a fixed keyword `:kind` and optionally a numeric `:status`.

After legacy Lode activation, pass your adapter function and audit sink to a registration function like this:

```lisp
(defun register-east (call audit)
  (trixd-lode:register-profile
   "east" (trixd:make-broker-client "production" call :audit audit
                                    :allow '("whoami" "plugins" "health" "tasks"))))
```

Here `east` is the Autolith profile and `production` is the broker profile. For `(trixd:tasks client :limit 10)` the callback receives `"production"`, `"tasks"` and a hash table with `"limit"` set to `10`.

The local allowlist defaults to empty and cannot include `auth-token` or `auth-node`. Configure allowed operations and write intent for your use. The broker authenticates the local peer and keeps its credentials, but its response filters do not authorize operations. Use controller account permissions and protect access to the unlocked broker profile.

## Request body secrets

Provision each named body secret at the broker through its operator channel. For a write, put JSON `null` at each secret destination in the request body and pass the broker's JSON pointer to secret-name mapping separately. For example, a configured `put-user` call can pass `args` as `{"name":"alice","body":{"password":null}}` and `body_secrets` as `{"/password":"alice-password"}`. Both tool arguments are JSON strings. Pointers address the body itself, not the surrounding `args` object. From Lisp, pass `:body-secrets '(("/password" . "alice-password"))` to `trixd:profile-invoke`.

All clients of an unlocked broker profile can reference its named secrets. An upstream operation can store, echo or forward a secret. Do not put credentials in tool arguments, and review destination and access controls before enabling writes or Luna forwarding. Older brokers that lack body-secret injection reject these requests. Never retry a rejected injection without its references.

Configure broker response filters for your deployed controller and plugins. The broker filters only configured paths and headers. Unknown fields, error messages, free text and echoed secrets can pass through. The `filtered` flag can mean header removal or body redaction; filtered values are preserved in the returned payload. Lisp calls return the flag as a second value; Lode tool results contain only the payload. Do not assume an unfiltered result contains no secrets. Luna forwarding depends on the selected trixd identity's Luna access and may require separate upstream sign-in.

## Direct sessions

1. Use an absolute CA file path and an exact DNS subject alternative name. Connect to the controller's HTTPS port (default 7070, excluding 7071). Each request uses a fresh connection with proxies and redirects disabled. Allow 10 seconds for connection and 30 seconds total per HTTP exchange. JSON bodies are limited to 8 MiB.
2. Configure `:principal`, `:kind` (default `"user"`), `:source` (`"local"`), `:issuer` (`"trixd"`), `:role` (`"reader"`) and `:rootus` (`nil`) to match the account. Pass explicit operation names to `:allow`, or `:all` for a trusted caller with separate authorization.
3. Call `trixd:auth-token` with `:username` and `:password`. Inspect the verified identity returned by the call. The client checks `whoami` after login and before protected user requests. Public requests omit the bearer token.
4. For a node, use `:kind "node"`, the node name as principal, and an allowlist including `auth-node`. Call `trixd:auth-node` with `:node` and the required site proof (`:tpm-sha256` or `:username` and `:password`). The node cannot call user `whoami`. Use its own name for `prometheus-import-hw-rules`.
5. Set `:lifetime` in seconds (default 3600, minimum 31). The session deadline is the earlier of the local limit and JWT expiry, minus 30 seconds. Treat JWT expiry only as a time limit. The controller verifies the token. After expiry, sign in explicitly. Reconcile any outstanding write first.
6. On lock or rotation call `trixd:logout` and discard the session. Local logout does not revoke a token at the controller. Protect the process from dumps, heap saves and request tracing.

Both constructors require an `:audit` function of one argument. Record the event's profile, principal (null for broker clients), universal time `at`, operation, route template `target` and outcome. Signal an error if recording fails. Calls are serialized per client, including audit. Avoid re-entering the same client from callbacks. Audit failures can occur after the controller has accepted a request.
