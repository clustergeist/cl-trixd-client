;;;; Controlled real-broker pipeline test. Load in a fresh Autolith worker.
(asdf:load-asd (truename "../clustergeist-broker/clustergeist-broker.asd"))
(asdf:load-system :clustergeist-broker)
(load "../clustergeist-broker/tests/broker-fixture.lisp")
(load "tests/real-broker-fixture.lisp")
(load "tests/lode-pipeline.lisp")
(in-package #:trixd-lode-tests)

(defun run-real-broker-pipeline ()
  (trixd-real-broker-fixture:call-with-real-broker
   (lambda (socket control upstream)
     (let* ((dir (merge-pathnames (format nil "trixd-real-pipeline-~D-~D/" (sb-posix:getpid) (random 1000000000))
                                  (format nil "/run/user/~D/" (sb-posix:geteuid))))
            (trixd-lode:*settings-path* (merge-pathnames "trixd.sexp" dir))
            (trixd-lode:*legacy-mode* nil)
            (trixd-lode:*audit* (lambda (event) (declare (ignore event))))
            (trixd-lode:*broker* (trixd:broker-adapter :socket-path socket)))
       (sb-posix:mkdir (namestring dir) #o700)
       (unwind-protect
            (progn
              (with-open-file (out trixd-lode:*settings-path* :direction :output :if-exists :error)
                (write-string "(:auth (:mode :broker :default-profile \"test\") :mode :write :profiles ((:test :allow (\"luna-forward-post\"))))" out))
              (sb-posix:chmod trixd-lode:*settings-path* #o600)
              (let* ((run (autolith::lode-activate "trixd" :registry *registry*))
                     (configuration (autolith::configuration-create :data-root dir :cache-root dir :durable-p nil :defer-provider-validation-p t))
                     (conversation (autolith::conversation-create configuration :identifier "realpipeline")))
                (unwind-protect
                     (let ((ticket (trixd-lode::selection-ticket conversation configuration)))
                       (multiple-value-bind (provider items)
                           (pipeline-run configuration conversation "luna"
                                         (argo:json-object "profile" "test" "ticket" ticket "operation" "luna-forward-post"
                                                           "args" "{\"rest\":\"secret-echo\",\"body\":{\"bmc\":{\"password\":null}}}"
                                                           "body_secrets" "{\"/bmc/password\":\"bmc\"}"))
                         (assert (= 2 (length (pipeline-requests provider))))
                         (assert (= 1 (length (pipeline-outputs items))))
                         (assert (search "REDACTED" (first (pipeline-outputs items))))
                         (assert (not (search "synthetic-password" (first (pipeline-outputs items)))))
                         (assert (= 1 (length (fixture:history upstream))))
                         (let ((wire (first (fixture:history upstream))))
                           (assert (equal "/api/v1/luna/secret-echo" (fixture:wire-target wire)))
                           (assert (search "synthetic-password" (sb-ext:octets-to-string (fixture:wire-body wire) :external-format :utf-8)))))
                       (let* ((before (length (fixture:history upstream)))
                              (conversation (autolith::conversation-create configuration :identifier "realpipelineheld"))
                              (ticket (trixd-lode::selection-ticket conversation configuration))
                              (outputs nil)
                              (thread nil))
                         (setf thread
                               (sb-thread:make-thread
                                (lambda ()
                                  (multiple-value-bind (provider items)
                                      (pipeline-run configuration conversation "luna"
                                                    (argo:json-object "profile" "test" "ticket" ticket "operation" "luna-forward-post"
                                                                      "args" "{\"rest\":\"hold\",\"body\":{\"x\":1}}"))
                                    (assert (= 2 (length (pipeline-requests provider))))
                                    (setf outputs (pipeline-outputs items))))))
                         (unwind-protect
                              (progn
                                (fixture:wait-for-request upstream)
                                (clustergeist-broker::call-socket control (clustergeist-broker::obj "command" "lock") nil)
                                (fixture:release-request upstream)
                                (sb-thread:join-thread thread)
                                (assert (= 1 (length outputs)))
                                (assert (search "broker-ambiguous-write" (first outputs)))
                                (assert (= (1+ before) (length (fixture:history upstream))))
                                (format t "~&REAL BROKER AGENT PIPELINE PASSED: secret injection/filtering and interrupted single upstream write.~%"))
                           (when (sb-thread:thread-alive-p thread)
                             (fixture:release-request upstream)
                             (sb-thread:join-thread thread)))))
                  (autolith::lode-deactivate run :registry *registry*))))
         (uiop:delete-directory-tree dir :validate t :if-does-not-exist :ignore))))))

(run-real-broker-pipeline)
