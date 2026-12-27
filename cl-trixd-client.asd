(asdf:defsystem "cl-trixd-client"
  :description "Common Lisp client for the TrinityX daemon API"
  :version "0.2.0"
  :depends-on ("yason" "cl-ppcre" "quri" "cffi" "cl-base64" "ironclad" "sb-posix")
  :serial t
  :components ((:file "src/core") (:file "src/transport") (:file "src/operations")
               (:file "src/client") (:file "src/api") (:file "src/files")
               (:file "src/profiles") (:file "src/native"))
  :in-order-to ((asdf:test-op (asdf:test-op "cl-trixd-client/tests"))))

(asdf:defsystem "cl-trixd-client/broker"
  :depends-on ("cl-trixd-client" "clustergeist-integrations/trixd")
  :components ((:file "src/broker"))
  :in-order-to ((asdf:test-op (asdf:test-op "cl-trixd-client/broker-tests"))))

(asdf:defsystem "cl-trixd-client/broker-tests"
  :depends-on ("cl-trixd-client/broker")
  :components ((:file "tests/broker"))
  :perform (asdf:test-op (op system)
             (declare (ignore op system))
             (uiop:symbol-call :cl-trixd-client :run-broker-tests)))
(asdf:defsystem "cl-trixd-client/evidence"
  :description "Offline task, audit and alert analysis"
  :depends-on ("cl-trixd-client")
  :components ((:file "src/evidence")))
(asdf:defsystem "cl-trixd-client/tests"
  :depends-on ("cl-trixd-client/evidence" "usocket" "cl+ssl" "sb-posix")
  :serial t
  :components ((:file "tests/transport") (:file "tests/evidence")
               (:file "tests/contract") (:file "tests/client") (:file "tests/files")
               (:file "tests/profiles") (:file "tests/sessions"))
  :perform (asdf:test-op (op system)
             (declare (ignore op system))
             (uiop:symbol-call :cl-trixd-client :run-tests)))
