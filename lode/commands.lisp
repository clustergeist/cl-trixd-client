(in-package #:trixd-lode)

;; These commands are installed only for an active settings-backed Lode.
(defun present-result (application value)
  (when application
    (autolith::application-present-document
     application (autolith::document-line (format nil "~S" value))))
  (values :continue value))

(defun command-profile-name (value)
  (typecase value
    (null nil)
    (string value)
    (keyword (string-downcase (symbol-name value)))
    (t (error "Expected a profile name."))))

(defun command-selection (application profile)
  (let ((name (command-profile-name profile))
        (conversation (and application (autolith::application-conversation application))))
    (if conversation
        (conversation-status conversation name (autolith:application-configuration application))
        (status :profile name))))

(defun command-status (application &optional profile)
  (present-result application (command-selection application profile)))

(defun command-reload (application)
  (handler-case
      (progn (reload) (present-result application (command-selection application nil)))
    (trixd:client-error (condition)
      (present-result application
                      (list :error (trixd:error-kind condition)
                            :active (command-selection application nil))))))

(defun command-active-selection (application profile)
  (let ((selection (command-selection application profile)))
    (when (getf selection :error)
      (error 'trixd:client-error :kind (getf selection :error)))
    selection))

(defun command-login (application &optional profile)
  (let* ((*registry* (registry))
         (selection (command-active-selection application profile))
         (name (getf selection :profile)))
    (login :profile name :generation (getf selection :generation))
    (present-result application (command-selection application name))))

(defun command-logout (application &optional profile)
  (let* ((*registry* (registry))
         (selection (command-active-selection application profile))
         (name (getf selection :profile)))
    (logout :profile name :generation (getf selection :generation))
    (present-result application (command-selection application name))))

(defvar *command-source* nil)
(defparameter *operator-commands*
  '((command-status "trixd-status" "Inspect trixd authentication status." "[profile]" (&optional profile) :inspect)
    (command-reload "trixd-reload" "Reload trixd settings." "" () :apply)
    (command-profile "trixd-profile" "Select the conversation profile or :reset." "[profile]" (&optional profile) :apply)
    (command-mode "trixd-mode" "Select conversation intent or :reset." "[read|write|:reset]" (&optional mode) :apply)
    (command-login "trixd-login" "Log in to a native profile." "[profile]" (&optional profile) :apply)
    (command-logout "trixd-logout" "Forget a native profile session." "[profile]" (&optional profile) :apply)))

(defun remove-operator-hooks ()
  (when *command-source*
    (dolist (entry *operator-commands*)
      (autolith::unregister-application-command (first entry) :source *command-source*))
    (setf *command-source* nil)))

(defun install-operator-hooks ()
  (let ((source (autolith::current-registration-source)))
    (setf *command-source* source)
    (handler-case
        (dolist (entry *operator-commands*)
          (destructuring-bind (symbol name description hint lambda-list behavior) entry
            (autolith::register-application-command
             (autolith::application-command-create
              :definition-name symbol :name name :description description
              :tip description :argument (unless (equal hint "") hint)
              :busy-behavior behavior :terminal-behavior :shared
              :lambda-list lambda-list :handler (symbol-function symbol))
             :source source)))
      (error (condition)
        (remove-operator-hooks)
        (error condition)))))
