;;; Controlled local HTTPS upstream and real broker, using the sibling broker fixture.
;;; Load clustergeist-broker and tests/broker-fixture.lisp first.
(defpackage #:trixd-real-broker-fixture
  (:use #:cl)
  (:export #:call-with-real-broker))
(in-package #:trixd-real-broker-fixture)

(defun call-with-real-broker (function)
  "Call FUNCTION with broker socket, control socket and upstream fixture.
Profile is test; body-secret name bmc holds synthetic-password. The upstream
/api/v1/luna/secret-echo echoes JSON; /api/v1/luna/hold waits for release.
Locking the profile after fixture:wait-for-request interrupts a held write."
  (let ((directory (uiop:run-program '("mktemp" "-d" "/tmp/trixd-broker-fixture.XXXXXXXX") :output :line))
        (answer (symbol-function 'fixture::answer)))
    (unwind-protect
         (progn
           (sb-posix:chmod directory #o750)
           (setf (symbol-function 'fixture::answer)
                 (lambda (fixture wire)
                   (cond ((equal (fixture:wire-target wire) "/api/v1/luna/hold")
                          (sb-thread:signal-semaphore (fixture::arrived fixture))
                          (assert (sb-thread:wait-on-semaphore (fixture::release fixture) :timeout 10))
                          (values "200 OK" (fixture::bytes "{}") '("Content-Type: application/json")))
                         ((equal (fixture:wire-target wire) "/api/v1/luna/secret-echo")
                          (values "200 OK" (fixture:wire-body wire) '("Content-Type: application/json")))
                         (t (funcall answer fixture wire)))))
           (fixture:call-with-fixture
            directory
            (lambda (upstream)
              (let* ((control (concatenate 'string directory "/control.sock"))
                     (socket (concatenate 'string directory "/broker.sock"))
                     (uid (sb-posix:getuid)))
                (clustergeist-broker::call-with-server
                 directory uid uid
                 (lambda ()
                   (let* ((definition
                            (clustergeist-broker::parse-definition
                              "{\"version\":2,\"label\":\"fixture\",\"credential\":{\"kind\":\"static\",\"expiry\":\"none\"},\"inject\":[{\"header\":\"X-Grant\",\"value\":\"Key {secret}\"}],\"response\":{\"filter\":{\"requireJson\":true,\"drop\":[[\"bmc\",\"password\"]]}}}"))
                          (metadata (clustergeist-broker::profile-metadata
                                     "test" definition (fixture:origin upstream) "test"
                                     (fixture:certificate upstream)))
                          (record (clustergeist-broker::bind-secret metadata "synthetic-credential"))
                          (prepare (clustergeist-broker::call-socket control
                                     (clustergeist-broker::obj "command" "prepare" "name" "test") nil)))
                     (setf (gethash "version" record) 1
                           (gethash "bodySecrets" record) (clustergeist-broker::obj "bmc" "synthetic-password"))
                     (clustergeist-broker::call-socket control
                      (clustergeist-broker::obj "command" "unlock" "authorization"
                       (clustergeist-broker::getv prepare "authorization") "record" record "seconds" 60) nil)
                     (funcall function socket control upstream))))))))
      (setf (symbol-function 'fixture::answer) answer)
      (uiop:delete-directory-tree (uiop:ensure-directory-pathname directory) :validate t))))
