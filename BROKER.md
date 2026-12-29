# trixd sessions and clustergeist-broker

Choose broker mode to keep controller credentials, login, token renewal and TLS trust in Clustergeist Broker. For direct access see [native profiles](README.md#configured-profiles).

## Configured broker

Install the shared `clustergeist-broker/client` ASDF system and the [client library](README.md#install-the-library). Enroll and unlock a broker profile using a version 2 definition reviewed for your controller. Use the actual profile name in both `:default-profile` and `:profiles`. For example, put this in the private `trixd.sexp`:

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

Connect through `/run/clustergeist-broker/broker.sock` by default. Pass `:socket-path` and optionally `:verify-peer` to `trixd:broker-adapter` to configure the socket and verify its peer. Unlock and lock via the separate operator channel. Verify `whoami` and account permissions against the intended identity. A `whoami` check does not bind later requests to the same identity across broker re-enrollment or renewal. Test the adapter with `(asdf:test-system "cl-trixd-client/broker")`.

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
