(defpackage #:trixd-lode
  (:use #:cl)
  (:shadow #:identity #:directory)
  (:export #:activate #:*settings-path* #:*audit* #:*broker* #:*legacy-mode*
           #:register-profile #:remove-profile #:status #:reload #:login #:logout))

(in-package #:trixd-lode)

(defparameter *settings-path*
  (merge-pathnames "autolith/trixd.sexp"
                   (uiop:ensure-directory-pathname
                    (or (uiop:getenv "XDG_CONFIG_HOME")
                        (merge-pathnames ".config/" (user-homedir-pathname))))))
(defparameter *audit* nil "Trusted audit callback, required before activation.")
(defparameter *broker* nil "Optional trusted broker callback.")
(defvar *registry* nil)
(defparameter *legacy-mode* t "Use manually registered broker clients unless explicitly disabled.")
(defvar *legacy-active* nil)
(defvar *profiles* (make-hash-table :test 'equal :synchronized t))

(defun register-profile (name client)
  (unless (and *legacy-mode* (null *registry*) (stringp name) (plusp (length name))
               (trixd:broker-client-p client))
    (error "Manual broker registration requires legacy mode."))
  (setf (gethash (copy-seq name) *profiles*) client)
  name)

(defun remove-profile (name)
  (unless *legacy-mode* (error "Legacy mode is not enabled."))
  (remhash name *profiles*))

(defun registry ()
  (or *registry* (error "The trixd Lode is not active.")))

(defun activate (context)
  (declare (ignore context))
  (when (or *registry* *legacy-active*) (error "The trixd Lode is already active."))
  (if *legacy-mode*
      (progn
        (setf *legacy-active* t)
        (lambda () (clrhash *profiles*) (setf *legacy-active* nil)))
      (progn
        (unless (functionp *audit*) (error "Configure trixd-lode:*audit* before activation."))
        (let ((loaded (trixd:load-settings *settings-path* :audit *audit* :broker *broker*)))
          (setf *registry* loaded)
          (handler-case
              (progn (install-operator-hooks) (install-selection-hooks))
            (error (condition)
              (remove-selection-hooks)
              (remove-operator-hooks)
              (setf *registry* nil)
              (trixd:close-settings loaded)
              (error condition)))
          (lambda ()
            (when (eq *registry* loaded)
              (remove-selection-hooks)
              (remove-operator-hooks)
              (setf *registry* nil)
              (trixd:close-settings loaded)))))))

(defun status (&key profile)
  (trixd:profile-status (registry) :profile profile))

(defun reload ()
  (trixd:reload-settings (registry)))

(defun login (&key profile generation)
  (trixd:profile-login (registry) :profile profile :generation generation))

(defun logout (&key profile generation)
  (trixd:profile-logout (registry) :profile profile :generation generation))

(defun valid-arguments-p (arguments)
  (and (hash-table-p arguments)
       (loop for key being the hash-keys of arguments using (hash-value value)
             always (cond ((equal key "help") (or (eq value t) (argo:json-false-p value)))
                          ((member key '("profile" "operation" "args" "ticket" "body_secrets") :test #'equal)
                            (stringp value))))))

(defun body-secret-references (arguments)
  (let ((text (gethash "body_secrets" arguments)))
    (when text
      (let ((value (trixd:decode text)))
        (unless (hash-table-p value) (error 'trixd:client-error :kind :invalid-arguments))
        (loop for key being the hash-keys of value using (hash-value name)
              collect (cons key name))))))
(defun legacy-dispatch (family arguments)
  (let* ((name (gethash "operation" arguments)) (profile (gethash "profile" arguments))
         (client (gethash profile *profiles*))
         (names (remove-if-not (lambda (op) (if client (trixd:allowed-p client op)
                                              (not (member op '("auth-token" "auth-node") :test #'equal))))
                               (trixd:operations family))))
    (cond ((and profile (not client)) (trixd:object "error" "invalid-profile"))
          ((and name (not (member name names :test #'equal))) (trixd:object "error" "unsupported-operation"))
          ((eq t (gethash "help" arguments))
           (if name (trixd:describe-operation name) (coerce names 'vector)))
          ((not (and client name)) (trixd:object "error" "missing-profile-or-operation"))
          (t (trixd:invoke client name (trixd:decode (gethash "args" arguments "{}"))
                           (body-secret-references arguments))))))

(defun dispatch (family arguments)
  (when *legacy-active* (return-from dispatch (legacy-dispatch family arguments)))
  ;; Tool dispatch has no conversation identity. Require the transferable ticket
  ;; issued for a selected profile, and pin its generation through admission.
  (let ((name (gethash "operation" arguments))
        (profile (gethash "profile" arguments))
        (ticket (gethash "ticket" arguments)))
    (unless profile (return-from dispatch (trixd:object "error" "missing-profile")))
    (unless ticket (return-from dispatch (trixd:object "error" "missing-ticket")))
    (let* ((active (registry))
           (generation (resolve-selection-ticket ticket profile))
           (snapshot (trixd:profile-status active :profile profile))
           (allow (getf snapshot :allow))
           (names (intersection (trixd:operations family) allow :test #'equal)))
      (unless (eql generation (getf snapshot :generation))
        (error 'trixd:client-error :kind :stale-profile))
      (cond ((and name (not (member name names :test #'equal)))
             (trixd:object "error" "unsupported-operation"))
            ((eq t (gethash "help" arguments))
             (if name (trixd:describe-operation name) (coerce names 'vector)))
            ((not name) (trixd:object "error" "missing-operation"))
            (t (trixd:profile-invoke active name :profile profile
                                     :generation generation
                                     :arguments (trixd:decode (gethash "args" arguments "{}"))
                                     :body-secrets (body-secret-references arguments)))))))

(defun invoke (family arguments)
  (unless (valid-arguments-p arguments)
    (return-from invoke "{\"error\":\"invalid-arguments\"}"))
  (handler-case
      (trixd:encode (dispatch family arguments))
    (trixd:client-error (c)
      (trixd:encode (trixd:object "error" (string-downcase (trixd:error-kind c))
                                 "status" (or (trixd:http-status c) :null))))))

(defmacro define-family (name description)
  (let ((family (string-downcase name)))
    `(autolith-asdf:defcommand ,name ,description ,(format nil "trixd.~A profile=lab ticket=<selection-ticket> help=true" family)
       :parameters ((operation :string "Operation name. Inspect with help=true before execution.")
                    (help :boolean "List names or inspect one operation offline, filtered by profile.")
                    (profile :string "Declared profile. Required for configured calls.")
                    (ticket :string "Selection ticket from the current conversation context; required for configured calls.")
                    (args :string "JSON object string with parameters and optional body object.")
                    (body_secrets :string "JSON object mapping body JSON pointers to broker secret names."))
       (arguments) (invoke ,family arguments))))

(define-family auth "Check trixd identity.")
(define-family system "Inspect or administer trixd, tasks, audit, plugins and replication.")
(define-family identity "List or administer trixd accounts.")
(define-family directory "Read or change directory users and groups.")
(define-family genders "Read or manage genders files.")
(define-family luna "Forward a Luna operation through trixd. May modify the cluster.")
(define-family prometheus "Read alerts or manage monitoring configuration.")
(define-family services "Inspect services, manage the catalogue or request service actions.")
(define-family slurm "Inspect or change Slurm files and nodes, including drain and resume.")
(define-family ha-gate "Read or change a high-availability service gate.")
