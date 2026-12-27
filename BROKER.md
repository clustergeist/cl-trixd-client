# trixd sessions and clustergeist-broker

Choose broker mode to keep controller credentials, login, token renewal and TLS trust in Clustergeist Broker. For direct access see [native profiles](README.md#configured-profiles).

## Configured broker

Install the shared Clustergeist Broker systems `clustergeist-broker` and `clustergeist-integrations/trixd` in the ASDF source registry. Load the [client library](README.md#install-the-library). Use the actual, unlocked broker profile name in both `:default-profile` and `:profiles`. For example, put this in the private `trixd.sexp`:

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

Connect through `/run/clustergeist-broker/broker.sock` for requests. Unlock and lock via the separate operator channel. The broker handles HTTP, not Lisp operation names. Verify the actual account with `whoami` and use an upstream read-only account for inventory. Check an allowed read, a denied write and a locked profile before deployment. Test the local adapter with `(asdf:test-system "cl-trixd-client/broker")` and the shared bridge with `(asdf:test-system "clustergeist-integrations/trixd-tests")`.

Without a callback, catch `trixd:broker-authentication-not-implemented` during settings load or reload. For a configured adapter check `trixd:error-kind` for `:broker-locked`, `:broker-unavailable`, `:broker-authentication`, `:broker-filtered`, `:broker-transport` or `:broker-error`. For upstream HTTP errors check `trixd:http-status`. Even a socket failure can follow submission. Reconcile writes before retrying. No broker error causes a native login or automatic replay.

To migrate from manual registration, replace aliases such as `east` below with the actual name `production`, deactivate the legacy Lode, then activate the configured Lode with the broker callback. Verify status and `whoami` before use. Never mix manual registrations and configured profiles. Native audit events report `profile` and `controller` separately. Configured broker events identify the actual broker profile. Audit callbacks run under the registry gate and must not re-enter the registry.

## Operation callback

Supply a function of three arguments: the broker profile name, the operation name and a decoded JSON argument object. Call the shared broker client for the trixd backend. Return the decoded, filtered result directly. For a refusal, signal `trixd:client-error` with a fixed keyword `:kind` such as `:denied` and optionally a numeric `:status`. Other errors are reported as `:transport`. See the [offline example](README.md#use-the-library) for a working callback.

After lode activation, pass your adapter function and audit sink to a registration function like this:

```lisp
(defun register-east (call audit)
  (trixd-lode:register-profile
   "east" (trixd:make-broker-client "production" call :audit audit
                                    :allow '("whoami" "plugins" "health" "tasks"))))
```

Here `east` is the Autolith profile and `production` is the broker profile. For `(trixd:tasks client :limit 10)` the callback receives `"production"`, `"tasks"` and a hash table with `"limit"` set to `10`.

The local allowlist defaults to empty. It cannot include `auth-token` or `auth-node`. The library rejects common credential fields and Luna token exchange on broker calls. Never supply credentials through tool arguments. Treat the local checks as input validation, not authorization.

At the broker, authenticate the peer, check the unlocked profile, enforce operation and argument permissions, and explicitly select response fields. Check nested requests in bulk, replication and Luna forwarding before granting those operations. Keep raw upstream errors and secrets out of responses and logs. The library also strips common credential fields, projects `whoami` to identity fields and limits broker plugin inventory to name and state. Free text can still contain sensitive information.

Start with a read-only inventory or monitoring profile. Configure the Unix socket path in the adapter at registration time. Keep the endpoint, CA, credentials and session lifetime in the broker. Use the separate operator channel for unlock and lock. On expiry or lock, discard the direct session and require a fresh unlock before signing in again. Return a sanitized refusal to Autolith. Verify an allowed read, a denied write and rejection after lock before enabling the profile for users.

## Direct sessions

1. Use an absolute CA file path and an exact DNS subject alternative name. Connect to the controller's HTTPS port (default 7070, excluding 7071). Each request uses a fresh connection with proxies and redirects disabled. Allow 10 seconds for connection and 30 seconds total per HTTP exchange. JSON bodies are limited to 8 MiB.
2. Configure `:principal`, `:kind` (default `"user"`), `:source` (`"local"`), `:issuer` (`"trixd"`), `:role` (`"reader"`) and `:rootus` (`nil`) to match the account. Pass explicit operation names to `:allow`, or `:all` for a trusted caller with separate authorization.
3. Call `trixd:auth-token` with `:username` and `:password`. Inspect the verified identity returned by the call. The client checks `whoami` after login and before protected user requests. Public requests omit the bearer token.
4. For a node, use `:kind "node"`, the node name as principal, and an allowlist including `auth-node`. Call `trixd:auth-node` with `:node` and the required site proof (`:tpm-sha256` or `:username` and `:password`). The node cannot call user `whoami`. Use its own name for `prometheus-import-hw-rules`.
5. Set `:lifetime` in seconds (default 3600, minimum 31). The session deadline is the earlier of the local limit and JWT expiry, minus 30 seconds. Treat JWT expiry only as a time limit. The controller verifies the token. After expiry, sign in explicitly. Reconcile any outstanding write first.
6. On lock or rotation call `trixd:logout` and discard the session. Local logout does not revoke a token at the controller. Protect the process from dumps, heap saves and request tracing.

Both constructors require an `:audit` function of one argument. Record the event's profile, principal (null for broker clients), universal time `at`, operation, route template `target` and outcome. Signal an error if recording fails. Calls are serialized per client, including audit. Avoid re-entering the same client from callbacks. Audit failures can occur after the controller has accepted a request.
