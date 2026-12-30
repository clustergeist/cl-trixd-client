(in-package #:cl-trixd-client)

(define-condition broker-authentication-not-implemented (client-error) ()
  (:default-initargs :kind :broker-authentication-not-implemented))

(defstruct (profile (:conc-name profile-) (:copier nil))
  name directory client (state :never-authenticated))

(defstruct settings auth mode default profiles)

(defstruct (registry (:copier nil)
                     (:print-object (lambda (r s) (print-unreadable-object (r s :type t)))))
  path audit broker settings (generation 1) (gate (sb-thread:make-mutex)))

(defun bad-settings () (fail :invalid-settings))

(defun settings-form (text)
  ;; Deliberately smaller than READ: no packages, interning arbitrary names,
  ;; dispatch macros, dotted lists, shared structure or unbounded nesting.
  (with-input-from-string (in text)
    (labels ((peek () (peek-char nil in nil))
             (take () (or (read-char in nil) (bad-settings)))
             (next ()
               (loop for c = (peek-char t in nil)
                     while (eql c #\;) do (read-line in)
                     finally (return c)))
             (word ()
               (let ((name (with-output-to-string (out)
                             (loop for c = (peek) while (and c (find c "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"))
                                   do (write-char (take) out)))))
                 (unless (<= 1 (length name) 64) (bad-settings))
                 (or (find name '(:auth :mode :native :broker :default-profile :profiles
                                   :read :write :directory) :test #'string-equal)
                     (make-symbol (string-upcase name)))))
             (quoted ()
               (with-output-to-string (out)
                 (loop for c = (take) until (char= c #\") do
                   (when (char= c #\\) (setf c (take)))
                   (unless (graphic-char-p c) (bad-settings))
                   (write-char c out))))
             (item (depth)
               (when (> depth 6) (bad-settings))
               (next)
               (case (take)
                 (#\( (prog1 (loop until (eql #\) (next)) collect (item (1+ depth))) (take)))
                 (#\: (word))
                 (#\" (quoted))
                 (otherwise (bad-settings)))))
      (prog1 (item 0) (when (next) (bad-settings))))))

(defun check-fields (form keys)
  (unless (and (listp form) (evenp (length form))) (bad-settings))
  (loop for (key) on form by #'cddr do
    (unless (member key keys) (bad-settings))
    (setf keys (remove key keys))))

(defun check-name (name)
  (unless (and (stringp name) (not (equal name "reset"))
               (cl-ppcre:scan "\\A[a-z0-9][a-z0-9._-]{0,63}\\z" name))
    (bad-settings))
  name)

(defun native-directory (name options)
  (let ((path (getf options :directory :absent)))
    (when (eq path :absent)
      (return-from native-directory
        (merge-pathnames (format nil ".config/trixd/~A/" name) (user-homedir-pathname))))
    (unless (and (stringp path) (uiop:string-prefix-p "/" path)
                 (find-if-not (lambda (c) (char= c #\/)) path)
                 (not (some (lambda (c) (find c "*?[]\\")) path))
                 (not (intersection '("." "..") (uiop:split-string path :separator "/") :test #'equal)))
      (bad-settings))
    (uiop:ensure-directory-pathname path)))

(defun parse-profile (name options auth)
  (check-fields options (if (eq auth :native) '(:directory) nil))
  (make-profile :name name
                :directory (when (eq auth :native) (native-directory name options))))

(defun parse-settings (text)
  (let ((form (settings-form text)))
    (check-fields form '(:auth :mode :profiles))
    (let ((auth (getf form :auth)) (mode (getf form :mode :read))
          (entries (getf form :profiles :absent)))
      (check-fields auth '(:mode :default-profile))
      (let ((default (check-name (getf auth :default-profile))) (kind (getf auth :mode))
            (profiles (make-hash-table :test 'equal)))
        (unless (and (member mode '(:read :write)) (member kind '(:native :broker))) (bad-settings))
        (if (eq entries :absent)
            (setf (gethash default profiles) (parse-profile default nil kind))
            (progn
              (unless (listp entries) (bad-settings))
              (dolist (entry entries)
                (unless (and (consp entry) (symbolp (first entry)) (first entry)) (bad-settings))
                (let ((name (check-name (string-downcase (first entry)))))
                  (when (gethash name profiles) (bad-settings))
                  (setf (gethash name profiles) (parse-profile name (rest entry) kind))))))
        (unless (gethash default profiles) (bad-settings))
        (make-settings :auth kind :mode mode :default default :profiles profiles)))))

(defun read-settings (path broker)
  (let ((settings (parse-settings (read-private-text path))))
    (when (and (eq :broker (settings-auth settings)) (null broker))
      (error 'broker-authentication-not-implemented))
    settings))

(defun load-settings (pathname &key audit broker)
  "Validate settings without opening any session. Supply trusted callbacks, never credentials."
  (unless (and (functionp audit) (or (null broker) (functionp broker))) (fail :invalid-profile))
  (let ((path (merge-pathnames pathname)))
    (make-registry :path path :audit audit :broker broker :settings (read-settings path broker))))

(defun active-settings (registry)
  (or (registry-settings registry) (fail :closed)))

(defun resolve-profile (registry name)
  (let ((settings (active-settings registry)))
    (or (gethash (or name (settings-default settings)) (settings-profiles settings))
        (fail :invalid-profile))))

(defun retire-profile (profile state)
  (let ((client (profile-client profile)))
    (when (and client (not (broker-client-p client))) (logout client))
    (setf (profile-client profile) nil (profile-state profile) state)))

(defun retire-settings (settings &optional replacement)
  (loop for profile being the hash-values of (settings-profiles settings)
        for successor = (and replacement (gethash (profile-name profile) (settings-profiles replacement))) do
          (when (and successor (eq :native (settings-auth replacement)))
            (setf (profile-state successor) (if (eq :logged-out (profile-state profile))
                                                :logged-out :re-login-required)))
          (retire-profile profile :logged-out)))

(defun reload-settings (registry)
  "Wait for admitted calls and retire sessions only after validating the replacement."
  (sb-thread:with-mutex ((registry-gate registry))
    (let* ((old (active-settings registry))
           (new (read-settings (registry-path registry) (registry-broker registry))))
      (retire-settings old new)
      (setf (registry-settings registry) new)
      (incf (registry-generation registry)))))

(defun close-settings (registry)
  (sb-thread:with-mutex ((registry-gate registry))
    (when (registry-settings registry)
      (retire-settings (registry-settings registry))
      (setf (registry-settings registry) nil))))

(defun expire-profile (profile)
  (when (eq (profile-state profile) :active)
    (handler-case
        (when (token-expired-p (profile-client profile))
          (retire-profile profile :re-login-required))
      (error (condition)
        (retire-profile profile :re-login-required)
        (error condition)))))

(defun profile-status (registry &key profile)
  "Return a detached configuration and session summary without opening the profile."
  (sb-thread:with-mutex ((registry-gate registry))
    (let ((settings (active-settings registry)) (selected (resolve-profile registry profile)))
      (expire-profile selected)
      (list :profile (copy-seq (profile-name selected))
            :profiles (sort (loop for name being the hash-keys of (settings-profiles settings)
                                  collect (copy-seq name)) #'string<)
            :auth (settings-auth settings) :mode (settings-mode settings)
            :generation (registry-generation registry)
            :state (if (eq :broker (settings-auth settings)) :broker (profile-state selected))))))
