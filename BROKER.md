# trixd sessions and clustergeist-broker

Use `trixd:make-client` in a trusted standalone application or in the trixd backend of `clustergeist-broker`. Use `trixd:make-broker-client` in Autolith. Keep controller credentials, session tokens, login and rotation inside the trusted process. The shared socket adapter belongs to `clustergeist-broker` and is not included here.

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
