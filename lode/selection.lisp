(in-package #:trixd-lode)

;; Values are immutable snapshots. Never share a caller's mutable profile string.
(defvar *selections* nil)
(defvar *selection-lock* (sb-thread:make-mutex :name "trixd conversation selections"))
(defvar *selection-tickets* nil)

(defun new-selection-ticket ()
  ;; Read fresh OS entropy even after an image restore.
  (let ((bytes (make-array 32 :element-type '(unsigned-byte 8))))
    (with-open-file (stream "/dev/urandom" :element-type '(unsigned-byte 8))
      (unless (= (read-sequence bytes stream) (length bytes))
        (error "Unable to obtain selection ticket entropy.")))
    (format nil "~(~{~2,'0X~}~)" (coerce bytes 'list))))

(defun selection-ticket (conversation configuration)
  "Issue a ticket only for a current conversation selection."
  (let ((state (conversation-status conversation nil configuration)))
    (unless (getf state :error)
      (sb-thread:with-mutex (*selection-lock*)
        (let* ((id (autolith::conversation-identifier conversation))
               (selection (and *selections* (gethash id *selections*)))
               (existing (and *selection-tickets* (gethash id *selection-tickets*))))
          (when (and selection
                     (equal (getf selection :profile) (getf state :profile))
                     (= (getf selection :generation) (getf state :generation))
                     (= (getf selection :generation) (getf (status) :generation)))
            (unless (and existing (eq (getf existing :selection) selection))
              (setf existing (list :ticket (new-selection-ticket) :selection selection)
                    (gethash id *selection-tickets*) existing))
            (getf existing :ticket)))))))

(defun resolve-selection-ticket (ticket profile)
  "Return the current generation for a valid, transferable selection ticket."
  (sb-thread:with-mutex (*selection-lock*)
    (let ((match (and (stringp ticket) *selection-tickets*
                      (loop for id being the hash-keys of *selection-tickets*
                            using (hash-value entry)
                            for selection = (and *selections* (gethash id *selections*))
                            when (and (eq (getf entry :selection) selection)
                                      (equal ticket (getf entry :ticket))
                                      (equal profile (getf selection :profile)))
                              return selection))))
      (unless (and match (= (getf match :generation) (getf (status) :generation)))
        (error 'trixd:client-error :kind :stale-profile))
      (getf match :generation))))

(defun selection-snapshot (status)
  (list :profile (copy-seq (getf status :profile)) :mode (getf status :mode)
        :generation (getf status :generation)))

(defun inherited-selection (conversation configuration default)
  (let ((parent (autolith::conversation-parent-identifier conversation)))
    (or (gethash parent *selections*)
        (when (and parent configuration)
          (loop with world = (autolith::world-load configuration)
                for channel = (autolith::world-channel-find world parent)
                  then (autolith::world-channel-find world ancestor)
                while channel
                for ancestor = (autolith::channel-parent channel)
                while ancestor
                thereis (gethash ancestor *selections*)))
        (selection-snapshot default))))

(defun freeze-children (configuration id snapshot)
  ;; Autolith has no child creation callback. Freeze even children that have
  ;; not assembled their first request before changing their parent's choice.
  (dolist (channel (autolith::world-channel-children (autolith::world-load configuration) id))
    (let ((child (autolith::channel-identifier channel)))
      (unless (gethash child *selections*)
        (setf (gethash child *selections*) snapshot)))))

(defun resolve-selection (conversation configuration &key explicit profile mode)
  (sb-thread:with-mutex (*selection-lock*)
    (unless *selections* (error 'trixd:client-error :kind :closed))
    (let* ((id (autolith::conversation-identifier conversation))
           (default (status))
           (old (or (gethash id *selections*)
                    (setf (gethash id *selections*)
                          (inherited-selection conversation configuration default))))
           (intent (case mode (:reset (getf default :mode))
                              ((:read :write) mode)
                              (otherwise (getf old :mode))))
           (name (or explicit (if (eq profile :reset) (getf default :profile) profile)
                     (getf old :profile))))
      (when (and (not (or explicit profile))
                 (/= (getf old :generation) (getf default :generation)))
        (return-from resolve-selection
          (list :error :stale-profile :auth (getf default :auth) :profile (copy-seq name)
                :mode (getf old :mode) :allow nil :generation (getf default :generation))))
      (let ((result (if (equal name (getf default :profile)) default (status :profile name))))
        (unless (= (getf result :generation) (getf default :generation))
          (error 'trixd:client-error :kind :stale-profile))
        (setf (getf result :mode) intent)
        (when (or profile mode)
          ;; Serialize child registration with freezing and publication in this image.
          (autolith::with-recursive-lock-held (autolith::*world-lock*)
            (freeze-children configuration id old)
            (setf (gethash id *selections*) (selection-snapshot result))))
        result))))

(defun conversation-status (conversation &optional explicit-profile configuration)
  (resolve-selection conversation configuration :explicit explicit-profile))

(defun command-profile (application &optional profile)
  (let ((name (command-profile-name profile)))
    (present-result application
                    (resolve-selection (autolith:application-conversation application)
                                       (autolith:application-configuration application)
                                       :profile (if (member name '("reset" ":reset") :test #'equal)
                                                    :reset name)))))

(defun command-mode (application &optional mode)
  (let* ((name (command-profile-name mode))
         (intent (when name
                   (or (find (if (uiop:string-prefix-p ":" name) (subseq name 1) name)
                             '(:read :write :reset) :test #'string-equal :key #'symbol-name)
                       (error "Expected :read, :write or :reset.")))))
    (present-result application
                    (resolve-selection (autolith:application-conversation application)
                                       (autolith:application-configuration application)
                                       :mode intent))))

(defun selection-context (request)
  (when *registry*
    (let* ((conversation (autolith:request-context-conversation request))
           (configuration (autolith:request-context-configuration request))
           (state (conversation-status conversation nil configuration))
           (ticket (unless (getf state :error) (selection-ticket conversation configuration))))
      (autolith:make-context-contribution
       :identifier "trixd.selection"
       :instruction
       (if (or (getf state :error) (null ticket))
           "Trixd selection is stale. Ask the operator to reselect with trixd-profile before using tools."
           (format nil "Trixd auth: ~(~A~). Pass profile ~S and ticket ~S explicitly on tool calls. Intent: ~(~A~) (not a grant). Allowed operations: ~:[none~;~:*~{~A~^, ~}~]."
                   (getf state :auth) (getf state :profile) ticket (getf state :mode) (getf state :allow)))))))

(defun install-selection-hooks ()
  (sb-thread:with-mutex (*selection-lock*)
    (setf *selections* (make-hash-table :test 'equal)
          *selection-tickets* (make-hash-table :test 'equal)))
  (autolith:register-context-contributor "trixd.selection" 'selection-context))

(defun remove-selection-hooks ()
  (autolith:unregister-context-contributor "trixd.selection")
  (sb-thread:with-mutex (*selection-lock*)
    (setf *selections* nil *selection-tickets* nil)))
