# cl-trixd-client

`cl-trixd-client` is a Common Lisp client for `trixd`, the [TrinityX](https://github.com/clustervision/trinityX) cluster management daemon. Use it to inspect plugins, list tasks or drain and resume Slurm nodes through the daemon. The included [Autolith](https://github.com/lambda-symbolics/autolith) Lode exposes operations as conversation tools.

For Lisp, start with [Install the library](#install-the-library). For Autolith, skip to [Autolith Lode](#autolith-lode). You can try both offline without credentials.

## Version support

The [bindings](src/api.lisp) cover 83 operations on 61 paths in the trixd OpenAPI snapshot `1.0.1795686929` used to generate them. For direct HTTPS access, ask your operator for the exact `/api/v1/openapi.json` snapshot and confirm the controller supports that API and the plugins you need. The client checks the [local snapshot](#contract-and-tests) before connecting. Other revisions require reviewing and regenerating the bindings.

## Install the library

On Linux, install Git, SBCL with ASDF and [Quicklisp](https://www.quicklisp.org/beta/). For native HTTPS, also install `libcurl.so.4` built with OpenSSL 3. From a shell:

```sh
git clone https://github.com/clustergeist/cl-trixd-client.git
cd cl-trixd-client
ulimit -c 0
sbcl
```

In the REPL, load Quicklisp if needed with `(load "~/quicklisp/setup.lisp")` for the default installation. Load the checkout and inspect a Slurm operation without running it:

```lisp
(require :asdf)
(asdf:load-asd (truename "cl-trixd-client.asd"))
(ql:quickload "cl-trixd-client")
(length (trixd:operations)) ; 83
(trixd:operations "slurm")
(trixd:encode (trixd:describe-operation "slurm-drain"))
```

Expect `83`, a list including `"slurm-drain"` and `"slurm-resume"`, then JSON describing a `POST` with `operator` access and required fields `names` and `reason`.

If ASDF can already find Yason with duplicate-key detection, CL-PPCRE, QURI, CFFI, CL-BASE64, Ironclad and SB-POSIX, use `(asdf:load-system "cl-trixd-client")` instead of Quicklisp.

## Use the library

Try a health check with a local callback in place of a broker. The callback receives the profile name, operation name and decoded arguments. Here it returns a sample response. Expect one audit event on the trace stream and `"ok"` as the result.

```lisp
(defun record-event (event)
  (write-line (trixd:encode event) *trace-output*))

(defparameter *offline*
  (trixd:make-broker-client
   "lab" (lambda (profile operation args)
           (declare (ignore args))
           (assert (and (equal profile "lab") (equal operation "health")))
           (trixd:object "status" "ok"))
   :audit #'record-event))

(gethash "status" (trixd:health *offline*)) ; "ok"
```

## Configured profiles

Use a profile to reuse connection settings across calls. Choose one authentication method per `trixd.sexp`: `:native` for a local password file or `:broker` for a [trusted callback](#broker-integration). For a direct connection without a profile, skip to [Direct HTTPS](#direct-https).

For a new native profile, prepare the files in a shell:

```sh
umask 077
mkdir -p ~/.config/trixd/lab
touch ~/.config/trixd/trixd.sexp ~/.config/trixd/lab/trixd.ini
```

Use files you own (0600 or 0400, UTF-8, at most 64 KiB each) and a 0700 INI directory you own. Use paths without symlinks. Every ancestor must belong to root or your effective user, with no special permission bits or group or other write access.

Put this in `~/.config/trixd/trixd.sexp`:

```lisp
(:auth (:mode :native :default-profile "lab")
 :mode :read
 :profiles ((:lab)))
```

**Top-level `:mode` records intent only.** It does not restrict operations. Use controller account permissions to enforce access. The only intents are `:read` and `:write`.

Use a trusted standalone Lisp process for native authentication. Edit `~/.config/trixd/lab/trixd.ini` privately. Replace the example values with the exact DNS name on the controller certificate, absolute paths to the CA and [snapshot](#contract-and-tests), and your account details. The file contains the password in plaintext.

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

Enter the password literally after `PASSWORD=`. Spaces and quotes count as part of it. The default port is 7070. Port 7071 is excluded. Match the account's identity by overriding `ROLE=reader`, `SOURCE=local`, `ISSUER=trixd` and `ROOTUS=false` as needed.

In Lisp, replace `record-event` from [Use the library](#use-the-library) with your site's audit function. Check for profile `lab` and authentication `:native` before connecting:

```lisp
(defparameter *profiles*
  (trixd:load-settings (merge-pathnames ".config/trixd/trixd.sexp" (user-homedir-pathname))
                       :audit #'record-event))
(trixd:profile-status *profiles*)
```

Status is offline. Sign in and check the returned identity before requesting up to ten tasks. Close the registry when finished.

```lisp
(trixd:profile-login *profiles*)
(trixd:profile-invoke *profiles* "tasks" :arguments (trixd:object "limit" 10))
(trixd:close-settings *profiles*)
```

The first protected call can sign in automatically. After logout, expiry or `:re-login-required`, call `profile-login` explicitly. To rotate credentials, replace the INI atomically and call `(trixd:reload-settings *profiles*)` on the open registry. Reload validates `trixd.sexp` only. On success, sign in again to check the new INI. On validation failure the previous settings still apply.

An explicit native authentication call for the configured identity replaces the profile session after identity verification. Calls for another identity or node are sent separately; their tokens are neither returned nor adopted by the profile. Native INI profiles configure a user identity, not a node identity.

## Direct HTTPS

To supply credentials at runtime in a trusted process, use `make-client`. Replace the controller with the exact DNS name on its certificate and supply absolute paths to your CA and [snapshot](#contract-and-tests). This example assumes a local user with role `reader`. Supply the username and password from a trusted source and replace `record-event` from [Use the library](#use-the-library) with your site's audit function.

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

At login and before protected user requests, the client checks `whoami` against the expected identity. Inspect `name` and `state` in each element of the returned plugin vector. For other account types and session lifetimes, see [Direct sessions](BROKER.md#direct-sessions).

## Autolith Lode

Install Autolith on Linux and make the [library dependencies](#install-the-library) available to its ASDF. Choose one source below and add its declaration to your global `$XDG_CONFIG_HOME/autolith/init.lisp` (normally `~/.config/autolith/init.lisp`). Lodes run as trusted code in Autolith.

### Local checkout

Use an existing checkout, or clone the repository:

```sh
git clone https://github.com/clustergeist/cl-trixd-client.git
cd cl-trixd-client
pwd
```

Replace the path below with the absolute directory printed by `pwd`, including the trailing slash:

```lisp
(let ((root #P"/absolute/path/cl-trixd-client/"))
  (asdf:load-asd (merge-pathnames "cl-trixd-client.asd" root))
  (asdf:load-asd (merge-pathnames "trixd.asd" root))
  (asdf:load-system "trixd")
  (autolith:declare-lode :system "trixd" :source (list :file (namestring root))))
```

### GitHub

To let Autolith fetch the Lode from GitHub instead, add this declaration to `init.lisp`:

```lisp
(autolith:declare-lode
 :system "trixd"
 :source '(:git "https://github.com/clustergeist/cl-trixd-client.git"
           :ref (:branch "master")))
```

This option is sufficient for offline operation discovery. For configured profiles, including broker authentication, use the local checkout method above so the Lode can be configured in `init.lisp` before activation.

Restart Autolith and enter `(lode.install :system "trixd")`. Ask Autolith to list Slurm operations with `trixd.slurm` and `help=true`. Expect `slurm-drain` and `slurm-resume` among the names. In this default mode you can inspect operations without a profile.

### Broker integration

Native profiles read passwords and hold bearer tokens in the Lisp process. To keep them outside Autolith, install and start [Clustergeist Broker](https://github.com/clustergeist/clustergeist-broker) for the local login that runs Autolith. Use broker version `63fd8674` or a compatible later version, and start a new login session after installation to pick up socket access.

Review `broker/trixd-v3.json` against your controller and installed plugins before enrolling. The definition filters selected response fields, not every possible secret. From this client checkout, replace `production` with your broker profile name and run the following at a trusted operator terminal:

```sh
sudo install -o root -g root -m 0600 broker/trixd-v3.json /etc/clustergeist-broker/production.json
sudo clustergeist-brokerctl add production --definition /etc/clustergeist-broker/production.json
sudo clustergeist-brokerctl unlock production --duration 10m
sudo clustergeist-brokerctl status
```

At enrollment, enter the controller's bare HTTPS origin, account and optional CA path. Verify the displayed target and policy before entering the password. Keep the enrollment passphrase outside the client session. Confirm the profile is unlocked. Every process with the authorized UID and socket access can use it while unlocked. Run `sudo clustergeist-brokerctl lock production` when finished.

See [broker integration](BROKER.md) for definition coverage, version upgrades, custom CAs, and standalone Lisp use. Use controller account permissions to restrict access.

### Configure the Lode

Create `~/.config/autolith/trixd.sexp` beside `init.lisp` with the following contents. Use the [profile file permissions](#configured-profiles), and replace `production` in both places with the enrolled broker profile name:

```lisp
(:auth (:mode :broker :default-profile "production")
 :mode :read
 :profiles ((:production)))
```

Set the file to mode 0600 or 0400 and ensure its directory and ancestors meet the [profile file requirements](#configured-profiles). `:mode` records intent only. It does not restrict operations.

In `init.lisp`, after the local checkout declaration above and before activating the Lode, load the broker client's ASDF file and the adapter. Replace the path with the absolute path to your broker source checkout. If `clustergeist-broker/client` is already in your ASDF source registry, omit the `asdf:load-asd` form. This example writes audit events to the trace stream. Replace `record-event` with your site's trusted audit callback if appropriate:

```lisp
(asdf:load-asd #P"/absolute/path/clustergeist-broker/clustergeist-broker.asd")
(asdf:load-system "cl-trixd-client/broker")

(defun record-event (event)
  (write-line (trixd:encode event) *trace-output*))

(setf trixd-lode:*legacy-mode* nil
      trixd-lode:*audit* #'record-event
      trixd-lode:*broker* (trixd:broker-adapter))
```

For native authentication, use only an Autolith process you trust with the account password and token. Use the [native settings](#configured-profiles) in the Lode's `trixd.sexp` instead, keep the INI in `~/.config/trixd/lab/` and omit the broker callback.

Restart Autolith. Enter `(trixd-status)` to check the profile and intent offline, then select the enrolled profile with `(trixd-profile :production)`. Set intent with `(trixd-mode :read)` or `(trixd-mode :write)`. After `(trixd-reload)`, reset a previous selection with `(trixd-profile :reset)`. For native sessions, use `(trixd-login :lab)` and `(trixd-logout :lab)`.

For configured tool calls, including help, pass `profile` and the selection `ticket` from the current conversation context. Tickets are transferable between conversations. Ask Autolith to check `whoami` with `trixd.auth` and verify the returned identity and account permissions before listing `tasks` with `trixd.system`. The adapter uses `/run/clustergeist-broker/broker.sock` by default. Supply `args` as a JSON **string**, for example `{"limit":10}`. Check `error` for failures. Autolith limits displayed tool results to 8000 characters and may provide a context URI for the full result.

## Operation and session limits

- Use Lisp keywords for arguments, replacing underscores with hyphens. Use vectors for arrays and `trixd:object` for JSON objects. `(trixd:tasks client :limit 10)` is equivalent to `(trixd:invoke client "tasks" (trixd:object "limit" 10))`. For dynamic calls, nest request body fields under `"body"`.
- Handle `trixd:client-error` with `trixd:error-kind` and `trixd:http-status`. After a timeout, audit failure or lost response, check the actual cluster state before retrying a write.
- Native logout discards the local session. Revoke tokens separately at the controller. Disable dumps and request tracing. Save Lisp images only from a fresh process that has never handled credentials.

## Contract and tests

Check the unmodified snapshot against the [pinned SHA-256](src/operations.lisp): `f2d8ef9e1e3ad67d893182728c7cd1aefdd532a78b406058c655b1417c34b3cb`. Set `TRIXD_OPENAPI` to its absolute path before starting SBCL. For the full library suite, install `usocket`, `cl+ssl`, the OpenSSL executable and the native HTTPS dependencies. Use a private `/run/user/<uid>` directory. After loading the library, run:

```lisp
(asdf:test-system "cl-trixd-client")
```

Expect a pass report for 83 operations, profiles, sessions, broker callbacks, evidence and loopback HTTPS. For offline Lode checks, evaluate `(load "tests/lode.lisp")` from the checkout in a fresh Autolith worker before loading the client.

To target another snapshot, review the API changes, update the revision and digest, and regenerate [src/api.lisp](src/api.lisp) with `api-source` in [tests/contract.lisp](tests/contract.lisp). Review the diff and update the contract tests for the new paths and operations.
