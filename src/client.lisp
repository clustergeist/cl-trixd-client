(in-package #:cl-trixd-client)

(defstruct (client (:constructor %client)
                   (:print-object (lambda (c s) (print-unreadable-object (c s :type t)))))
  transport broker profile allowed audit identity lifetime token deadline elapsed-deadline
  (lock (sb-thread:make-mutex)))

(defun check-allowlist (names)
  (unless (and (listp names) (every #'stringp names)) (fail :invalid-profile))
  (mapcar (lambda (name) (endpoint-name (lookup name))) names))

(defun allowed-p (client name)
  "Check local policy, not controller or broker permissions."
  (and (client-p client) (not (null (member name (client-allowed client) :test #'equal)))))

(defun make-client (&key controller (port 7070) ca-file contract (revision *revision*) audit
                         principal (role "reader") (source "local") (issuer "trixd")
                         (kind "user") rootus (lifetime 3600) transport
                         (allow '("auth-token" "whoami" "health" "version" "plugins")))
  "Bind a standalone session to a controller, expected identity and operation names."
  (check-contract contract revision)
  (unless (and (functionp audit) (typep lifetime '(integer 31))
               (every (lambda (s) (and (stringp s) (<= 1 (length s) 255)))
                      (list controller principal role kind source issuer))
               (member kind '("node" "user" "service") :test #'equal)
               (typep rootus 'boolean) (or (null transport) (functionp transport)))
    (fail :invalid-profile))
  (%client :profile (copy-seq controller) :audit audit :lifetime lifetime
           :transport (or transport (make-https-transport controller port ca-file))
           :allowed (check-allowlist (if (eq allow :all) (operations) allow))
           :identity (object "principal" (copy-seq principal) "role" (copy-seq role)
                             "source" (copy-seq source) "issuer" (copy-seq issuer)
                             "kind" (copy-seq kind) "rootus" (if rootus yason:true yason:false))))

(defun make-broker-client (profile call &key allow audit)
  "CALL receives profile, operation, arguments and optionally body-secret references."
  (unless (and (functionp call) (functionp audit) (stringp profile)
               (cl-ppcre:scan "\\A[a-zA-Z0-9_.-]{1,128}\\z" profile)
               (listp allow) (not (intersection allow '("auth-token" "auth-node") :test #'equal)))
    (fail :invalid-profile))
  (%client :broker call :profile (copy-seq profile) :audit audit :allowed (check-allowlist allow)))

(defun broker-client-p (value) (and (client-p value) (functionp (client-broker value))))

(defun forget-token (client)
  (setf (client-token client) nil (client-deadline client) nil
        (client-elapsed-deadline client) nil))

(defun logout (client)
  "Forget a standalone session locally. Lock broker profiles at the broker."
  (when (broker-client-p client) (fail :invalid-profile))
  (sb-thread:with-mutex ((client-lock client)) (forget-token client)))

(defun jwt-deadline (jwt start lifetime)
  ;; Untrusted expiry may shorten the local lifetime, never grant authority.
  (handler-case
      (progn
        (unless (and (stringp jwt) (<= (length jwt) 16384)
                     (cl-ppcre:scan "\\A[\\w-]+[.][\\w-]+[.][\\w-]+\\z" jwt)) (fail :malformed))
        (let* ((payload (second (uiop:split-string jwt :separator ".")))
               (padded (concatenate 'string payload (make-string (mod (- (length payload)) 4)
                                                               :initial-element #\.)))
               (bytes (cl-base64:base64-string-to-usb8-array padded :uri t))
               (exp (field (decode (sb-ext:octets-to-string bytes :external-format :utf-8)) "exp")))
          (unless (integerp exp) (fail :malformed))
          (- (min (+ start lifetime) (+ exp 2208988800)) 30)))
    (error () (fail :malformed))))

;; Linux CLOCK_BOOTTIME is monotonic and includes time spent suspended.
(cffi:defcstruct boot-timespec (seconds :long) (nanoseconds :long))
(cffi:defcfun ("clock_gettime" %clock-gettime) :int
  (clock-id :int) (time :pointer))
(defconstant +elapsed-units-per-second+ 1000000000)

(defun boottime (&optional (clock-id 7))
  (handler-case
      (cffi:with-foreign-object (time '(:struct boot-timespec))
        (unless (zerop (%clock-gettime clock-id time)) (fail :clock-unavailable))
        (+ (* +elapsed-units-per-second+
              (cffi:foreign-slot-value time '(:struct boot-timespec) 'seconds))
           (cffi:foreign-slot-value time '(:struct boot-timespec) 'nanoseconds)))
    (client-error (c) (error c))
    (error () (fail :clock-unavailable))))

;; Keep both the JWT wall deadline and the suspend-inclusive elapsed bound.
(defvar *wall-clock* #'get-universal-time)
(defvar *elapsed-clock* #'boottime)

(defun token-expired-p (client)
  (or (>= (funcall *wall-clock*) (client-deadline client))
      (>= (funcall *elapsed-clock*) (client-elapsed-deadline client))))

(defun current-token (client)
  (unless (client-token client) (fail :authentication))
  (when (token-expired-p client) (fail :expired))
  (client-token client))

(defun send-request (client op path body &optional authenticated)
  (multiple-value-bind (status text)
      (funcall (client-transport client) (endpoint-method op) path
               :token (when authenticated (current-token client)) :body body)
    (unless (typep status '(integer 100 599)) (fail :transport))
    (unless (or (= status (endpoint-status op))
                (and (equal "forward" (endpoint-access op)) (<= 200 status 299)))
      (fail (case status
              (401 :authentication) (403 :denied)
              (404 (if (equal "services-request" (endpoint-name op)) :unknown-completion :missing-route))
              ((408 504) :timeout) (502 :invalid-upstream) (503 :unavailable) (otherwise :http)) status))
    (when authenticated (current-token client))
    (if (= status 204) :null (decode text))))

(defun verify-identity (client)
  (let* ((op (lookup "whoami"))
         (actual (send-request client op (endpoint-path op) nil t))
         (expected (client-identity client)))
    (loop for key being the hash-keys of expected using (hash-value value)
          unless (equal value (field actual key)) do (fail :unexpected-authority))
    (decode (encode expected))))

(defun sign-in (client op path body args)
  (forget-token client)
  (let* ((expected (client-identity client)) (node (equal "node" (field expected "kind")))
         (principal (if node (field args "node") (field args "body" "username")))
         (start (funcall *wall-clock*))
         (elapsed-start (funcall *elapsed-clock*)))
    (unless (and (eq node (equal "auth-node" (endpoint-name op)))
                 (equal principal (field expected "principal"))) (fail :unexpected-authority))
    (let* ((jwt (field (send-request client op path body) "token"))
           (deadline (jwt-deadline jwt start (client-lifetime client))))
      (setf (client-deadline client) deadline
            (client-elapsed-deadline client)
            (+ elapsed-start (* (- deadline start) +elapsed-units-per-second+))
            (client-token client) jwt)
      (current-token client)
      ;; The daemon refuses user endpoints (including whoami) to node tokens.
      (if node (object "node" (copy-seq principal)) (verify-identity client)))))

(defun direct-call (client op args path body)
  (let ((access (endpoint-access op)) (identity (client-identity client)))
    (cond ((member (endpoint-name op) '("auth-token" "auth-node") :test #'equal)
           (sign-in client op path body args))
          ((equal access "public") (send-request client op path body))
          ((equal "node" (field identity "kind"))
           (unless (or (equal access "forward")
                       (and (equal access "node") (equal (field args "node") (field identity "principal"))))
             (fail :denied))
           (send-request client op path body t))
          ((equal access "node") (fail :denied))
          (t (let ((who (verify-identity client)))
               (if (equal "whoami" (endpoint-name op)) who
                   (send-request client op path body t)))))))

(defun audit-event (client op outcome)
  (handler-case
      (funcall (client-audit client)
               (object "profile" (copy-seq (client-profile client)) "at" (get-universal-time)
                       "principal" (or (copy-seq (field (client-identity client) "principal")) :null)
                       "operation" (copy-seq (endpoint-name op)) "target" (copy-seq (endpoint-path op))
                       "outcome" outcome))
    (error () (fail :audit-failure))))

(defun check-result (op result args broker-p)
  (let ((name (endpoint-name op)))
    (when (and (endpoint-response op)
               (not (json-type-p result (endpoint-response op))))
      (fail :malformed))
    (unless (cond ((equal "forward" (endpoint-access op)) t)
                  ((equal name "whoami")
                   (and (every (lambda (key) (stringp (field result key)))
                               '("principal" "kind" "source" "role" "issuer"))
                        (member (field result "rootus") (list yason:true yason:false))))
                  ((equal name "plugins")
                   (and (json-array-p (field result "plugins"))
                        (every (lambda (p) (and (stringp (field p "name"))
                                                (member (field p "state") '("loaded" "refused" "disabled") :test #'equal)))
                               (field result "plugins"))))
                  ((equal name "health") (stringp (field result "status")))
                  ((equal name "version") (and (stringp (field result "version" "trixd"))
                                               (eql 1 (field result "version" "api"))))
                  ((equal name "services-request") (equal (field args "request_id") (field result "request_id")))
                  (t (or (hash-table-p result) (json-array-p result))))
      (fail :malformed))
    (safe-data
     (cond ((equal name "whoami")
            (apply #'object (loop for key in '("principal" "kind" "source" "role" "issuer" "rootus")
                                  append (list key (field result key)))))
           ((and broker-p (equal name "plugins"))
            (object "plugins" (map 'vector (lambda (p) (object "name" (field p "name") "state" (field p "state")))
                                   (field result "plugins"))))
           (t result)))))

(defun invoke (client name &optional (args (object)) body-secrets)
  "Execute one named operation. Never retry after an ambiguous result."
  (unless (client-p client) (fail :invalid-profile))
  (let ((op (lookup name)) (submitted nil) (completed nil) (status nil))
    (sb-thread:with-mutex ((client-lock client))
      (handler-case
          (progn
            (unless (allowed-p client name) (fail :denied))
            (when (and body-secrets (not (broker-client-p client))) (invalid))
            ;; Validate the same unaliased JSON graph that reaches the broker.
            (when (broker-client-p client) (setf args (decode (encode args))))
            (multiple-value-bind (path body args) (request-parts op args body-secrets)
            (multiple-value-bind (result filtered-p response-status)
                (if (broker-client-p client)
                    (let ((arguments args)
                          (references (mapcar (lambda (ref) (cons (copy-seq (car ref))
                                                                 (copy-seq (cdr ref))))
                                              body-secrets)))
                      (setf submitted t)
                      (if references
                          (funcall (client-broker client) (copy-seq (client-profile client))
                                   (copy-seq name) arguments references)
                          (funcall (client-broker client) (copy-seq (client-profile client))
                                   (copy-seq name) arguments)))
                    (direct-call client op args path body))
              (setf completed t status response-status)
                ;; Broker response filters define the result. Do not re-filter by name
                ;; or require redacted fields to match the upstream schema.
                (let* ((safe (if (broker-client-p client) (decode (encode result))
                                 (check-result op result args nil)))
                       (text (encode safe)))
                  (when (> (utf8-size text) +max-bytes+) (fail :oversized))
                  (when (and (client-token client) (search (client-token client) text))
                    (fail :invalid-upstream))
                  (audit-event client op (if (eq (field result "partial") yason:true) "partial" "ok"))
                (values safe filtered-p response-status)))))
      (client-error (c)
        (unless (and (not (member name '("auth-token" "auth-node") :test #'equal))
                     (member (error-kind c) '(:denied :invalid-arguments :missing-route :unknown-completion)))
          (forget-token client))
        ;; An audit error must not replace the original condition and its status.
        (unless (eq (error-kind c) :audit-failure)
          (ignore-errors (audit-event client op (string-downcase (error-kind c)))))
        (if (and completed (broker-client-p client)
                 (not (member (endpoint-method op) '(:get :head))))
            (fail :broker-ambiguous-write (or status (http-status c)))
            (error c)))
      (error ()
        (forget-token client)
        (ignore-errors (audit-event client op "transport"))
        (if (and submitted (not (member (endpoint-method op) '(:get :head))))
            (fail :broker-ambiguous-write status)
            (fail :transport)))))))
