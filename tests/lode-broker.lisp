;;;; Load after tests/lode.lisp with the shared broker in ASDF's source registry.
(in-package #:trixd-lode-tests)

(asdf:load-system "cl-trixd-client/broker")

(let* ((dir (merge-pathnames (format nil "trixd-integration-~D/" (sb-posix:getpid))
                             (format nil "/run/user/~D/" (sb-posix:geteuid))))
       (trixd-lode:*settings-path* (merge-pathnames "trixd.sexp" dir))
       (trixd-lode:*legacy-mode* nil)
       (requests nil) (events nil)
       (trixd-lode:*audit* (lambda (event) (push event events)))
       (trixd-lode:*broker*
         (trixd:broker-adapter
           :send (lambda (socket profile method target &key headers body verify-peer)
                   (declare (ignore socket headers body verify-peer))
                  (push (list profile method target) requests)
                  (values 200 nil (sb-ext:string-to-octets "{\"status\":\"ok\"}") nil)))))
  (sb-posix:mkdir (namestring dir) #o700)
  (unwind-protect
       (flet ((configure (mode)
                (with-open-file (out trixd-lode:*settings-path* :direction :output :if-exists :supersede)
                  (format out "(:auth (:mode :~A :default-profile \"lab\"))" mode))
                (sb-posix:chmod trixd-lode:*settings-path* #o600)))
         (dolist (initial '("native" "broker"))
           (configure initial)
            (let* ((run (autolith::lode-activate "trixd" :registry *registry*))
                   (config (autolith::configuration-create :data-root dir :cache-root dir
                                                           :durable-p nil :defer-provider-validation-p t))
                   (conversation (autolith::conversation-create config :identifier "brokerfixture")))
             (unwind-protect
                  (progn
                    (assert (eq :active (autolith-manager:run-status run)))
                    (assert (string-equal initial (getf (trixd-lode:status) :auth)))
                    (configure "broker")
                    (trixd-lode:reload)
                     (let ((ticket (trixd-lode::selection-ticket conversation config)))
                       (assert (equal "ok" (gethash "status" (argo:json-decode
                                                             (call-tool "system" "profile" "lab" "ticket" ticket "operation" "health"))))))
                    (assert (equal '("lab" "GET" "/api/v1/system/health") (pop requests)))
                    (assert (equal "lab" (gethash "profile" (pop events))))
                    (assert (not (or requests events))))
               (autolith::lode-deactivate run :registry *registry*)))))
    (uiop:delete-directory-tree dir :validate t)))
(format t "~&trixd: optional broker Lode activation, reload and reactivation passed.~%")
