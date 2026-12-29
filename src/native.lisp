(in-package #:cl-trixd-client)

;; The registry gate covers resolution through transport and audit. Client
;; mutexes are acquired only inside INVOKE and LOGOUT, never in reverse order.
(defun admitted-profile (registry name generation)
  (when (and generation (not (eql generation (registry-generation registry))))
    (fail :stale-profile))
  (resolve-profile registry name))

(defun native-profile (registry name generation)
  (unless (eq :native (settings-auth (active-settings registry))) (fail :invalid-profile))
  (admitted-profile registry name generation))

(defun open-native (registry profile)
  (let ((audit (registry-audit registry)) (name (profile-name profile)))
    (read-native-client
     (profile-directory profile) (profile-allow profile)
     (lambda (event)
       (setf (gethash "controller" event) (field event "profile")
             (gethash "profile" event) (copy-seq name))
       (funcall audit event)))))

(defun login-native (registry profile)
  ;; Even a failed replacement login blocks subsequent automatic login.
  (retire-profile profile :re-login-required)
  (multiple-value-bind (client password) (open-native registry profile)
    (unwind-protect
         (prog1 (auth-token client :username (field (client-identity client) "principal")
                                   :password password)
           (setf (profile-client profile) client (profile-state profile) :active))
      (fill password #\Null)
      (unless (eq client (profile-client profile)) (logout client)))))

(defun profile-login (registry &key profile generation)
  "Read the selected native INI, sign in and return the verified identity."
  (sb-thread:with-mutex ((registry-gate registry))
    (login-native registry (native-profile registry profile generation))))

(defun profile-logout (registry &key profile generation)
  "Forget the native session and block automatic login. Does not revoke server tokens."
  (sb-thread:with-mutex ((registry-gate registry))
    (retire-profile (native-profile registry profile generation) :logged-out)
    nil))

(defun public-call (registry profile name arguments)
  ;; Use a tokenless client even on an active profile. In particular a failed
  ;; public request must never discard a protected session's token.
  (let ((active (profile-client profile)))
    (if active
        (invoke (%client :profile (client-profile active) :audit (client-audit active)
                         :identity (client-identity active) :allowed (profile-allow profile)
                         :transport (client-transport active)) name arguments)
        (multiple-value-bind (client password) (open-native registry profile)
          (fill password #\Null)
          (invoke client name arguments)))))

(defun protected-call (registry profile name arguments)
  (expire-profile profile)
  (ecase (profile-state profile)
    (:never-authenticated (login-native registry profile))
    (:active)
    ((:logged-out :re-login-required) (fail :re-login-required)))
  (let ((client (profile-client profile)))
    (unwind-protect (invoke client name arguments)
      (unless (client-token client) (retire-profile profile :re-login-required)))))

(defun profile-invoke (registry operation &key profile generation (arguments (object)) body-secrets)
  "Authorize and execute one configured operation. GENERATION pins a prior status lookup."
  (sb-thread:with-mutex ((registry-gate registry))
    (let* ((selected (admitted-profile registry profile generation))
           (name (or (find operation (profile-allow selected) :test #'equal) (fail :denied)))
           (op (lookup name))
           (broker-p (eq :broker (settings-auth (active-settings registry))))
           (args (if broker-p (decode (encode arguments)) (safe-data arguments t))))
      (when (and body-secrets (not broker-p)) (invalid))
      (request-parts op args body-secrets)
      (cond (broker-p
             (invoke (make-broker-client (profile-name selected) (registry-broker registry)
                                         :audit (registry-audit registry) :allow (profile-allow selected))
                     name args body-secrets))
            ((equal "public" (endpoint-access op)) (public-call registry selected name args))
            (t (let ((result (protected-call registry selected name args)))
                 (if (equal name "plugins") (check-result op result args t) result)))))))
